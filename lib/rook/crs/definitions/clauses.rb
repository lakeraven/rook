# frozen_string_literal: true

module Rook
  module Crs
    module Definitions
      # Builds clauses (id, section, page, pdf_page, marker, text, taxonomies, codes)
      # from runs of rendering lines. Text is verbatim: each line stripped, runs of
      # spaces collapsed, lines joined with one space; nothing else changes.
      module Clauses
        MARKER = /\A(?<marker>GPRAMA|GPRA):\s+(?<rest>\S.*)\z/
        SIGN = /\A(?<marker>[+§])\s*(?<rest>\S.*)\z/
        ITEM = /\A(?<number>\d+)\.\s+(?<rest>\S.*)\z/
        BULLET = /\A•\s*(?<rest>\S.*)\z/
        TITLE_BULLET = /\A[•–−-]/
        NOTE = /\ANotes?:/
        TABLE_CAPTION = /\ATable \d/

        module_function

        def normalize(lines)
          lines.map { |line| (line.respond_to?(:stripped) ? line.stripped : line.strip).gsub(/[ \t]+/, " ") }.join(" ")
        end

        # A clause starting on `line`, whose text is `text` (already normalized). `lines` are the
        # printed lines the text was joined from, so a number right after a code that is a footnote
        # number printed on its own page is read as a footnote reference, not a code.
        def clause(id:, section:, line:, text:, marker: nil, lines: [])
          {
            "id" => id,
            "section" => section,
            "page" => line.folio,
            "pdf_page" => line.pdf_page,
            "marker" => marker,
            "text" => text,
            "taxonomies" => Codes.taxonomies(text),
            "codes" => Codes.codes(text, footnotes: footnote_numbers(lines, text))
          }
        end

        # For each word of `text`, the footnote numbers printed on the page of the line it is
        # printed on. `text` ends with the words of `lines` (a marker or item number may have
        # been taken off its front).
        def footnote_numbers(lines, text)
          return nil if lines.empty?

          per_word = lines.flat_map do |line|
            words = line.stripped.gsub(/[ \t]+/, " ").split(" ")
            [ line.footnote_numbers ] * words.size
          end
          per_word.last(text.split(" ").size)
        end

        # One clause from all of `lines` (national reporting, target).
        def whole(lines, id:, section:)
          clause(id: id, section: section, line: lines.first, text: normalize(lines), lines: lines)
        end

        # Numbered items "1. ...", "2. ..." in order. Everything printed after an item's number
        # and before the next number (continuation lines, lettered sub-items, a Note under the
        # item) belongs to that item. Lines printed before item 1 are returned as note
        # paragraphs (split at blank lines) and must each start with "Note". Returns
        # [items, notes]: items are { number:, line:, lines: } (lines are Lines, the first without
        # the item number), notes a list of { line:, lines: } for the caller to turn into clauses.
        #
        # Fails closed, naming `where`, when a line printed at the items' column starts with a
        # number that is not the next item's, or when text before item 1 is not a Note.
        def numbered(lines, where:)
          items = []
          notes = []
          lines.each do |line|
            match = ITEM.match(line.stripped)
            if match && match[:number].to_i == items.size + 1
              items << { number: match[:number].to_i, line: line, lines: [ line.with_text(match[:rest]) ] }
            elsif match
              raise ExtractionError,
                    "#{where}: item #{match[:number]} is printed where item #{items.size + 1} was expected (pdf page #{line.pdf_page})"
            elsif items.any?
              items.last[:lines] << line
            elsif line.gap || notes.empty?
              notes << { line: line, lines: [ line ] }
            else
              notes.last[:lines] << line
            end
          end
          stray = notes.find { |note| !note[:line].stripped.match?(NOTE) }
          if stray
            raise ExtractionError,
                  "#{where}: text before item 1 that is not a Note (pdf page #{stray[:line].pdf_page}): #{stray[:line].stripped[0, 60].inspect}"
          end
          [ items, notes ]
        end

        # Splits "GPRA: ..." / "GPRAMA: ..." / "+..." / "§..." into [marker, text]; marker is nil otherwise.
        def marked(text)
          match = MARKER.match(text) || SIGN.match(text)
          match ? [ match[:marker], match[:rest] ] : [ nil, text ]
        end

        # Definitions: a title is a line at the page's body margin that is not a bullet, a Note or a
        # table caption, does not continue a margin line above it, and has deeper text under it,
        # whatever its last character ("Tdap Immunization:"). A definition is its title and
        # everything printed under it until the next title. A margin line ending in "." with deeper
        # text under it could be a sentence or a title: it fails, naming `where`. Returns [lines
        # before the first title, [{ line:, lines: }, ...]]; the caller decides whether the lines
        # before it are allowed.
        def definitions(lines, where:)
          titles = lines.each_index.select { |index| title?(lines, index, where) }
          return [ lines, [] ] if titles.empty?

          found = titles.each_with_index.map do |start, i|
            stop = titles[i + 1] || lines.size
            { line: lines[start], lines: lines[start...stop] }
          end
          [ lines.first(titles.first), found ]
        end

        def title?(lines, index, where)
          line = lines[index]
          following = lines[index + 1]
          return false unless following && at_margin?(line)

          text = line.stripped
          return false if text.match?(TITLE_BULLET) || text.match?(NOTE) || text.match?(TABLE_CAPTION) || line.heading
          return false if index.positive? && at_margin?(lines[index - 1]) # a margin paragraph continues

          # Content is printed deeper than its title, or starts with a bullet at the title's column.
          return false unless following.indent > following.page.margin || following.stripped.match?(TITLE_BULLET)

          if text.end_with?(".")
            raise ExtractionError,
                  "#{where}: the margin line #{text[0, 60].inspect} ends in a full stop and has text under it; " \
                  "it could be a sentence or a definition title (pdf page #{line.pdf_page})"
          end
          true
        end

        def at_margin?(line) = line.indent == line.page.margin && !line.stripped.match?(TITLE_BULLET)

        # Paragraphs of lines: a blank line printed between two lines starts a new one.
        def paragraphs(lines)
          lines.chunk_while { |_, line| !line.gap }.to_a
        end

        # The paragraphs of `lines` (cut at blank lines) when each starts with "Note" ("Note:",
        # "Notes:"), else nil.
        def note_paragraphs(lines)
          found = paragraphs(lines)
          found if found.all? { |paragraph| paragraph.first.stripped.match?(NOTE) }
        end

        # Patient list entries: bullets, or one paragraph when the list has no bullets.
        # Returns a list of [first line, lines], or nil when the list mixes the two.
        def list_entries(lines)
          return nil if lines.empty?

          unless lines.first.stripped.match?(BULLET)
            return lines.any? { |line| line.stripped.match?(BULLET) } ? nil : [ [ lines.first, lines ] ]
          end

          entries = []
          lines.each do |line|
            match = BULLET.match(line.stripped)
            if match
              entries << [ line, [ line.with_text(match[:rest]) ] ]
            else
              entries.last[1] << line
            end
          end
          entries
        end
      end
    end
  end
end
