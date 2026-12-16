# frozen_string_literal: true

module Rook
  module Crs
    module Definitions
      # A numbered heading line ("2.1.2.4   Numerators"): number, depth (count of
      # numbers), title, and the column where the title starts, which is also the
      # column of the body text under it.
      Heading = Struct.new(:number, :depth, :title, :column)

      HEADING_LINE = /\A(?<number>\d+(?:\.\d+)+)(?<space>\s+)(?<title>\S.*)\z/

      # One non-blank body line of a page. `gap` is true when a blank line precedes it
      # on its page; a page break is not a gap, so a paragraph that runs over a page
      # break stays one paragraph.
      #
      # `row` is the line's position on its page, so lines and footnotes sort in the order printed.
      Line = Struct.new(:text, :indent, :page, :gap, :row) do
        def stripped = text.strip

        def pdf_page = page.pdf_page

        def footnote? = false

        # The footnote numbers printed on this line's page.
        def footnote_numbers = page.footnote_numbers

        # The same line with `rest` as its text: an item's first line without its number.
        def with_text(rest) = Line.new(rest, indent, page, gap, row)

        def heading
          return @heading if defined?(@heading)

          match = HEADING_LINE.match(text)
          @heading = match && Heading.new(match[:number], match[:number].count(".") + 1, match[:title].strip,
                                          match[:number].size + match[:space].size)
        end

        # The printed folio as the integer the table of contents cites.
        def folio
          Integer(page.folio, 10)
        rescue ArgumentError, TypeError
          raise ExtractionError, "pdf page #{pdf_page} has folio #{page.folio.inspect}; a clause needs a numeric page"
        end
      end

      # A page footnote: a footnote number alone on a line left of the body margin, then its
      # text, printed at the foot of the page. `lines` are its printed lines, number first.
      # It sits in the stream of lines after the last body line of its page, so the subsection
      # open at the end of the page is the one it belongs to.
      Footnote = Struct.new(:lines, :page) do
        def number = lines.first.stripped

        def stripped = lines.map(&:stripped).join(" ")

        def first = lines.first

        def pdf_page = page.pdf_page

        def folio = first.folio

        def row = first.row

        def footnote? = true

        def heading = nil

        def indent = -1

        def gap = true
      end

      # A page of the rendering. `lines` are its body lines: header and footer
      # block removed, blank lines dropped, footnotes taken out into `footnotes`.
      class Page
        # Text left of this column is a footnote or table caption in the page margin,
        # not part of the body column (headings start at column 0, body text at 10 or more).
        BODY_MIN_INDENT = 5

        attr_reader :pdf_page, :folio, :lines, :footnotes

        def initialize(pdf_page, folio, lines)
          @pdf_page = pdf_page
          @folio = folio
          @lines = lines
          @footnotes = []
        end

        # The body lines followed by the footnotes, in the order printed.
        def items = lines + footnotes

        # The numbers of the footnotes printed on this page, as printed ("7").
        def footnote_numbers = @footnote_numbers ||= footnotes.map(&:number).freeze

        # The column where this page's body text (definition titles, numbered items,
        # bullets) starts. pdftotext places it by the page's widest line, so it moves
        # from page to page: it is the column of a heading on the page when there is
        # one, else the leftmost body-column line.
        def margin
          @margin ||= lines.filter_map { |line| line.heading&.column }.first ||
                      lines.map(&:indent).select { |indent| indent >= BODY_MIN_INDENT }.min || BODY_MIN_INDENT
        end
      end

      # Splits a `pdftotext -layout` rendering of the CRS v26 document into pages
      # on form feeds, reads each page's printed folio from its footer, and strips
      # the running header and the footer block. Only the cover page has neither.
      module PageText
        HEADER = /\AIHS Clinical Reporting System\s+Version 26\.0\z/
        # The footer block at the end of a page: four lines, folio last. A body line that
        # happens to read "National GPRA/GPRAMA Report" is not a footer.
        # A footnote number: only a one or two digit number, left of the body margin. The
        # footnote block starts at the first such line and runs to the footer block.
        FOOTNOTE_NUMBER = /\A {0,#{Page::BODY_MIN_INDENT - 1}}\d{1,2}\z/
        FOOTER = [
          /\ANational GPRA\/GPRAMA Report\z/,
          /\APerformance Measure List and Definitions(?:\s{2,}\S.*)?\z/,
          /\AMarch 2026\z/,
          /\A(?<folio>[0-9]+|[ivxlc]+)\z/
        ].freeze

        module_function

        def pages(text)
          segments = text.split("\f", -1)
          segments.pop if segments.last.to_s.strip.empty?
          pages = segments.each_with_index.map { |segment, index| page(segment, index + 1) }
          check_footnotes(pages)
          pages
        end

        # A word before a bare number that makes it a comparison or a range, not a footnote reference.
        NOT_BEFORE_REFERENCE = %w[than (<) (>) (≥) (≤) to through age ages].freeze

        # Footnotes are accepted only in sequence and only when the body text of their own page
        # refers to them: the footnote numbers of the pages, in order, are 1, 2, 3, ..., and each
        # number appears in its page's body text as a bare token directly after a word or a closing
        # parenthesis (see `references`).
        def check_footnotes(pages)
          expected = 1
          pages.each do |page|
            referenced = references(page)
            page.footnotes.each do |footnote|
              where = "pdf page #{page.pdf_page} (page #{page.folio})"
              unless footnote.number == expected.to_s
                raise ExtractionError,
                      "#{where}: footnote #{footnote.number} is out of sequence (the next footnote of the document is #{expected})"
              end
              unless referenced.include?(footnote.number)
                raise ExtractionError,
                      "#{where}: footnote #{footnote.number} is not referenced in the body text of this page"
              end
              expected += 1
            end
          end
        end

        # The numbers printed in a page's body as bare tokens directly after a word or a closing
        # parenthesis, not after a comparison or range word or sign, and not read as a code of a
        # labelled code run (a footnote numeral the run skips is not read as a code).
        def references(page)
          words = page.lines.flat_map { |line| line.stripped.split(" ") }
          text = words.join(" ")
          codes = Codes.code_words(text, footnotes: [ page.footnote_numbers ] * words.size)
          words.each_index.select do |index|
            index.positive? && words[index].match?(/\A\d{1,2}\z/) && words[index - 1].match?(/[[:alnum:])]\z/) &&
              !NOT_BEFORE_REFERENCE.include?(words[index - 1].downcase) && !codes.include?(index)
          end.map { |index| words[index] }
        end

        def page(segment, pdf_page)
          rows = segment.split("\n", -1).map(&:rstrip)
          header = rows.index { |row| !row.strip.empty? }
          if header && rows[header].strip.match?(HEADER)
            body_rows = rows[(header + 1)..]
            footer_at, folio = footer(body_rows, pdf_page)
            build(pdf_page, folio, body_rows[0...footer_at])
          elsif pdf_page == 1
            build(pdf_page, nil, rows)
          else
            raise ExtractionError, "pdf page #{pdf_page} has no running header \"IHS Clinical Reporting System ... Version 26.0\""
          end
        end

        # [index of the footer's first row, folio]
        def footer(rows, pdf_page)
          filled = rows.each_index.reject { |index| rows[index].strip.empty? }.last(FOOTER.size)
          lines = filled.map { |index| rows[index].strip }
          unless filled.size == FOOTER.size && FOOTER.zip(lines).all? { |pattern, line| pattern.match?(line) }
            raise ExtractionError, "pdf page #{pdf_page} does not end with the National GPRA/GPRAMA Report footer block"
          end

          [ filled.first, FOOTER.last.match(lines.last)[:folio] ]
        end

        def build(pdf_page, folio, rows)
          page = Page.new(pdf_page, folio, [])
          gap = false
          notes = false
          rows.each_with_index do |row, position|
            if row.strip.empty?
              gap = !page.lines.empty? # blank lines at the top of the page are not a gap
              next
            end
            line = Line.new(row, row.size - row.lstrip.size, page, gap, position)
            notes ||= row.match?(FOOTNOTE_NUMBER)
            if notes && line.indent >= Page::BODY_MIN_INDENT
              raise ExtractionError,
                    "pdf page #{pdf_page} (page #{folio}): a footnote block must start after the page's last body line, " \
                    "but body text follows footnote #{page.footnotes.last.number}"
            end
            if notes then footnote_line(page, line)
            else page.lines << line
            end
            gap = false
          end
          bare = page.footnotes.find { |footnote| footnote.lines.size < 2 }
          raise ExtractionError, "pdf page #{pdf_page} footnote #{bare.number} has no text" if bare

          page
        end

        # A line of the page's footnote block: a number starts a footnote, the lines after it are its text.
        def footnote_line(page, line)
          if line.text.match?(FOOTNOTE_NUMBER) then page.footnotes << Footnote.new([ line ], page)
          else page.footnotes.last.lines << line
          end
        end
      end
    end
  end
end
