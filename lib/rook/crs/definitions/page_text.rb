# frozen_string_literal: true

module Rook
  module Crs
    module Definitions
      # A numbered heading line ("2.1.2.4   Numerators"): number, depth (count of
      # numbers), title, and the column where the title starts, which is also the
      # column of the body text under it.
      Heading = Struct.new(:number, :depth, :title, :column)

      HEADING_LINE = /\A(?<number>\d+(?:\.\d+)+)(?<space>\s{2,})(?<title>\S.*)\z/

      # One non-blank body line of a page. `gap` is true when a blank line precedes it
      # on its page; a page break is not a gap, so a paragraph that runs over a page
      # break stays one paragraph.
      Line = Struct.new(:text, :indent, :page, :gap) do
        def stripped = text.strip

        def pdf_page = page.pdf_page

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

      # A page of the rendering. `lines` are its body lines: header and footer
      # block removed, blank lines dropped.
      class Page
        # Text left of this column is a footnote or table caption in the page margin,
        # not part of the body column (headings start at column 0, body text at 10 or more).
        BODY_MIN_INDENT = 5

        attr_reader :pdf_page, :folio, :lines

        def initialize(pdf_page, folio, lines)
          @pdf_page = pdf_page
          @folio = folio
          @lines = lines
        end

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
          segments.each_with_index.map { |segment, index| page(segment, index + 1) }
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
          rows.each do |row|
            if row.strip.empty?
              gap = !page.lines.empty? # blank lines at the top of the page are not a gap
              next
            end
            page.lines << Line.new(row, row.size - row.lstrip.size, page, gap)
            gap = false
          end
          page
        end
      end
    end
  end
end
