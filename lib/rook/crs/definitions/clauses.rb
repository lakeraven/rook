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
        NOT_A_TITLE_END = /[.:,;]\z/

        module_function

        def normalize(lines)
          lines.map { |line| (line.respond_to?(:stripped) ? line.stripped : line.strip).gsub(/[ \t]+/, " ") }.join(" ")
        end

        # A clause starting on `line`, whose text is `text` (already normalized).
        def clause(id:, section:, line:, text:, marker: nil)
          {
            "id" => id,
            "section" => section,
            "page" => line.folio,
            "pdf_page" => line.pdf_page,
            "marker" => marker,
            "text" => text,
            "taxonomies" => Codes.taxonomies(text),
            "codes" => Codes.codes(text)
          }
        end

        # One clause from all of `lines` (national reporting, target).
        def whole(lines, id:, section:)
          clause(id: id, section: section, line: lines.first, text: normalize(lines))
        end

        # Numbered items "1. ...", "2. ..." in order. Everything printed after an item's number
        # and before the next number (continuation lines, lettered sub-items, a Note under the
        # item) belongs to that item. Lines printed before item 1 are returned as note
        # paragraphs (split at blank lines). Returns [items, notes], each a list of
        # [line, text-lines] groups for the caller to turn into clauses.
        def numbered(lines)
          items = []
          notes = []
          lines.each do |line|
            match = ITEM.match(line.stripped)
            if match && match[:number].to_i == items.size + 1
              items << { number: match[:number].to_i, line: line, lines: [ match[:rest] ] }
            elsif items.any?
              items.last[:lines] << line.stripped
            elsif line.gap || notes.empty?
              notes << { line: line, lines: [ line.stripped ] }
            else
              notes.last[:lines] << line.stripped
            end
          end
          [ items, notes ]
        end

        # Splits "GPRA: ..." / "GPRAMA: ..." / "+..." / "§..." into [marker, text]; marker is nil otherwise.
        def marked(text)
          match = MARKER.match(text) || SIGN.match(text)
          match ? [ match[:marker], match[:rest] ] : [ nil, text ]
        end

        # Definitions: a title is a line at the page's body margin that is not a bullet or a
        # sentence and has deeper text under it. A definition is its title and everything
        # printed under it until the next title. Returns [lines before the first title,
        # [{ line:, lines: }, ...]]; the caller decides whether the lines before it are allowed.
        def definitions(lines)
          first = lines.each_index.find { |index| title?(lines[index], lines[index + 1]) }
          return [ lines, [] ] unless first

          found = []
          lines.drop(first).each_with_index do |line, offset|
            if title?(line, lines[first + offset + 1])
              found << { line: line, lines: [ line ] }
            else
              found.last[:lines] << line
            end
          end
          [ lines.first(first), found ]
        end

        def title?(line, following)
          return false unless following && line.indent == line.page.margin

          text = line.stripped
          return false if text.match?(TITLE_BULLET) || text.match?(NOT_A_TITLE_END) || line.heading

          # Content is printed deeper than its title, or starts with a bullet at the title's column.
          following.indent > following.page.margin || following.stripped.match?(TITLE_BULLET)
        end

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
        # Returns a list of [first line, text lines], or nil when the list mixes the two.
        def list_entries(lines)
          return nil if lines.empty?

          unless lines.first.stripped.match?(BULLET)
            return lines.any? { |line| line.stripped.match?(BULLET) } ? nil : [ [ lines.first, lines.map(&:stripped) ] ]
          end

          entries = []
          lines.each do |line|
            match = BULLET.match(line.stripped)
            if match
              entries << [ line, [ match[:rest] ] ]
            else
              entries.last[1] << line.stripped
            end
          end
          entries
        end
      end
    end
  end
end
