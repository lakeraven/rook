# frozen_string_literal: true

require "bigdecimal"
require "date"
require "nokogiri"
require "zip"

module Rook
  module Ingest
    # Reads one sheet of an .xlsx workbook into the header-plus-rows shape the
    # report-extract loader validates (#194), with per-cell type information so
    # a date, decimal or text column can check that the cell fits.
    #
    # Nothing is evaluated: no formula, macro or external link is followed.
    # The workbook is opened with rubyzip and read with Nokogiri's pull
    # reader, never as a DOM, so a very large sheet is not held as a tree.
    # The checks run in this order, and the first failure wins:
    #
    # 1. the zip opens;
    # 2. no macro part (+vbaProject.bin+ in any directory, an
    #    +xl/macrosheets/+ part) and no macro-enabled content type;
    # 3. the bytes the entries ACTUALLY inflate to stay within +max_bytes+.
    #    Declared sizes are never trusted; inflating stops as soon as the
    #    budget is exceeded and nothing is written to disk;
    # 4. +xl/workbook.xml+ (+date1904+, the sheet list, the chosen sheet);
    # 5. the sheet's row count stays within +max_rows+ data rows;
    # 6. (the caller) a formula anywhere in the sheet read.
    #
    # Rejections raise Rejection and structural failures raise Unreadable;
    # the caller maps them onto ExtractRejectedError and
    # ExtractUnreadableError. Neither carries cell text.
    module XlsxTable
      # The workbook was read and must not be accepted. +column+ and +row+
      # are filled by the caller when they are known.
      class Rejection < StandardError; end

      # The file is not a readable workbook.
      class Unreadable < StandardError; end

      # +kind+ is :string, :number, :boolean, :error, :iso_date or :other.
      # +text+ is the string value or the raw +<v>+ text. +date_style+ is true
      # for a number whose cell style is a date number format.
      Cell = Data.define(:kind, :text, :date_style)

      # +rows+: one Array per sheet row (nil for a row with no cells or an
      # absent row), holding a Cell or nil per column with trailing empty
      # cells removed. +formula+: [sheet_row, zero-based column] of the first
      # formula cell in document order, or nil.
      Table = Data.define(:rows, :date1904, :formula)

      CHUNK = 64 * 1024
      MAX_COLUMNS = 16_384
      BUILTIN_DATE_FORMATS = (14..22).to_a.freeze
      MACRO_PART = %r{(\A|/)vbaproject\.bin\z|\Axl/macrosheets/}
      MACRO_CONTENT_TYPE = /macroenabled|vbaproject|macrosheet/i

      TYPE_ELEMENT = 1
      TYPE_TEXT = 3
      TYPE_CDATA = 4
      TYPE_ENTITY_REFERENCE = 5
      TYPE_DOCUMENT_TYPE = 10
      TYPE_WHITESPACE = 13
      TYPE_SIGNIFICANT_WHITESPACE = 14
      TYPE_END_ELEMENT = 15
      TEXT_TYPES = [ TYPE_TEXT, TYPE_CDATA, TYPE_WHITESPACE, TYPE_SIGNIFICANT_WHITESPACE ].freeze

      module_function

      def read(path, max_bytes:, max_rows:, sheet: nil)
        Zip::File.open(path) do |zip|
          entries = zip.entries.reject(&:directory?).to_h { |entry| [ entry.name, entry ] }
          reject_macro_parts(entries)
          reject_macro_content_type(entries, max_bytes)
          enforce_expanded_bound(entries.values, max_bytes)

          package = Package.new(entries)
          sheet_part = package.sheet_part(sheet)
          styles = package.date_styles
          strings = package.shared_strings
          rows, formula = SheetReader.new(strings, styles, max_rows).read(package.stream(sheet_part))
          Table.new(rows: rows, date1904: package.date1904, formula: formula)
        end
      end

      def reject_macro_parts(entries)
        return unless entries.keys.any? { |name| name.downcase.match?(MACRO_PART) }

        raise Rejection, "the workbook holds macros, which are never read"
      end

      def reject_macro_content_type(entries, max_bytes)
        entry = entries["[Content_Types].xml"]
        raise Unreadable, "no content types" unless entry

        text = +""
        entry.get_input_stream do |io|
          while (chunk = io.read(CHUNK))
            text << chunk
            raise_over_bound(max_bytes) if text.bytesize > max_bytes
          end
        end
        return unless text.match?(MACRO_CONTENT_TYPE)

        raise Rejection, "the workbook is macro-enabled, which is never read"
      end

      # Counts the bytes each entry really inflates to, across all entries.
      def enforce_expanded_bound(entries, max_bytes)
        total = 0
        entries.each do |entry|
          entry.get_input_stream do |io|
            while (chunk = io.read(CHUNK))
              total += chunk.bytesize
              raise_over_bound(max_bytes) if total > max_bytes
            end
          end
        end
      end

      def raise_over_bound(max_bytes)
        raise Rejection, "the workbook expands to more than #{max_bytes} bytes (#{max_bytes / (1024 * 1024)} MiB)"
      end

      # Yields [type, reader] for each XML event. An empty element yields its
      # start then its end. A DOCTYPE or entity reference is refused, so no
      # entity is ever expanded.
      def walk(io)
        reader = Nokogiri::XML::Reader.from_io(io, nil, nil, Nokogiri::XML::ParseOptions::NONET)
        reader.each do |node|
          case node.node_type
          when TYPE_ELEMENT
            empty = node.empty_element?
            yield :start, node
            yield :end, node if empty
          when TYPE_END_ELEMENT then yield :end, node
          when *TEXT_TYPES then yield :text, node
          when TYPE_DOCUMENT_TYPE, TYPE_ENTITY_REFERENCE then raise Unreadable, "DTD or entity"
          end
        end
        raise Unreadable, "malformed XML" if reader.errors.any?
      end

      # Excel serial (a String of the raw cell text) to a Date, or nil when it
      # is not a whole serial the system can name. The 1900 system treats
      # serial 60 (the fictitious 1900-02-29) as invalid.
      def serial_to_date(text, date1904)
        number = parse_number(text)
        return nil if number.nil? || number.exponent > 10 || !number.frac.zero?

        serial = number.to_i
        return Date.new(1904, 1, 1) + serial if date1904 && serial >= 0
        return nil if date1904 || serial < 1 || serial == 60

        serial < 60 ? Date.new(1899, 12, 31) + serial : Date.new(1899, 12, 30) + serial
      end

      # The plain decimal string for a raw number cell (exact, no Float), or
      # nil when its magnitude could not pass the 15-digit decimal rule.
      def canonical_decimal(text)
        number = parse_number(text)
        return nil if number.nil? || number.exponent.abs > 16

        number.frac.zero? ? number.to_i.to_s : number.to_s("F")
      end

      def parse_number(text)
        number = BigDecimal(text.to_s.strip)
        number.finite? ? number : nil
      rescue ArgumentError, TypeError
        nil
      end

      # Whether a number format code shows a calendar date: a d, m or y token
      # outside quoted text, [...] sections, escapes and AM/PM.
      def date_format?(code)
        stripped = code.gsub(/"[^"]*"/, "").gsub(/\[[^\]]*\]/, "").gsub(/[\\_*]./, "")
        stripped = stripped.gsub(%r{AM/PM|A/P}i, "")
        stripped.match?(/[dmy]/i)
      end

      # The parts of the package this reader needs, found through the
      # workbook's relationships.
      class Package
        def initialize(entries)
          @entries = entries
          read_workbook
          @relationships = read_relationships
        end

        attr_reader :date1904

        def stream(name)
          entry = @entries[name] or raise Unreadable, "missing part"
          entry.get_input_stream
        end

        def sheet_part(wanted)
          chosen = wanted ? @sheets.find { |name, _| name == wanted } : @sheets.first
          unless chosen
            raise Unreadable, "no sheets" if @sheets.empty?

            raise Rejection, "sheet #{wanted} is not in the workbook"
          end

          target = @relationships.dig(chosen.last, :target) or raise Unreadable, "sheet has no part"
          raise Unreadable, "missing sheet part" unless @entries.key?(target)

          target
        end

        # One boolean per cellXfs index: does its number format show a date.
        def date_styles
          part = related_part("/styles", "xl/styles.xml")
          return [] unless part

          formats = {}
          styles = []
          in_cell_xfs = false
          XlsxTable.walk(stream(part)) do |type, node|
            case type
            when :start
              case node.local_name
              when "numFmt" then formats[node.attribute("numFmtId")] = node.attribute("formatCode").to_s
              when "cellXfs" then in_cell_xfs = true
              when "xf" then styles << node.attribute("numFmtId") if in_cell_xfs
              end
            when :end
              in_cell_xfs = false if node.local_name == "cellXfs"
            end
          end
          styles.map { |id| date_number_format?(id, formats) }
        end

        def shared_strings
          part = related_part("/sharedStrings", "xl/sharedStrings.xml")
          return [] unless part

          strings = []
          builder = TextCollector.new
          XlsxTable.walk(stream(part)) do |type, node|
            if type == :start && node.local_name == "si"
              builder.reset
            elsif type == :end && node.local_name == "si"
              strings << builder.text
            else
              builder.feed(type, node)
            end
          end
          strings
        end

        private

        def date_number_format?(id, formats)
          number = Integer(id.to_s, 10)
          return true if BUILTIN_DATE_FORMATS.include?(number)

          code = formats[number.to_s]
          !code.nil? && XlsxTable.date_format?(code)
        rescue ArgumentError
          false
        end

        def related_part(suffix, default)
          found = @relationships.values.find { |rel| rel[:type].end_with?(suffix) }
          name = found ? found[:target] : default
          @entries.key?(name) ? name : nil
        end

        def read_workbook
          @sheets = []
          @date1904 = false
          XlsxTable.walk(stream("xl/workbook.xml")) do |type, node|
            next unless type == :start

            case node.local_name
            when "workbookPr" then @date1904 = %w[1 true].include?(node.attribute("date1904").to_s.downcase)
            when "sheet" then @sheets << [ node.attribute("name").to_s, relationship_id(node) ]
            end
          end
        end

        # The reader keys a namespaced attribute by its local name, whatever
        # prefix the writer chose for the relationships namespace.
        def relationship_id(node)
          node.attributes["id"]
        end

        def read_relationships
          part = "xl/_rels/workbook.xml.rels"
          raise Unreadable, "no relationships" unless @entries.key?(part)

          relationships = {}
          XlsxTable.walk(stream(part)) do |type, node|
            next unless type == :start && node.local_name == "Relationship"
            next if node.attribute("TargetMode").to_s.casecmp?("External")

            target = File.expand_path(node.attribute("Target").to_s, "/xl")[1..]
            relationships[node.attribute("Id")] = { type: node.attribute("Type").to_s, target: target }
          end
          relationships
        end
      end

      # Collects the text of a shared string or inline string: every +t+
      # element, rich-text runs included, and not phonetic (+rPh+) runs.
      class TextCollector
        def initialize
          reset
        end

        def reset
          @text = +""
          @in_t = false
          @phonetic = 0
        end

        attr_reader :text

        def feed(type, node)
          case type
          when :start then start(node.local_name)
          when :end then finish(node.local_name)
          when :text then @text << node.value.to_s if @in_t && @phonetic.zero?
          end
        end

        private

        def start(name)
          @phonetic += 1 if name == "rPh"
          @in_t = true if name == "t"
        end

        def finish(name)
          @phonetic -= 1 if name == "rPh"
          @in_t = false if name == "t"
        end
      end

      # Pull-parses one worksheet into rows of Cells.
      class SheetReader
        Pending = Struct.new(:column, :type, :style, :value, :inline, :formula)

        def initialize(strings, date_styles, max_rows)
          @strings = strings
          @date_styles = date_styles
          @max_rows = max_rows
          @rows = []
          @formula = nil
          @row_number = 0
          @cells = nil
          @pending = nil
          @collect_v = false
          @inline = TextCollector.new
          @in_inline = false
        end

        def read(io)
          XlsxTable.walk(io) { |type, node| handle(type, node) }
          [ @rows, @formula ]
        end

        private

        def handle(type, node)
          if @in_inline && !(type == :end && node.local_name == "is")
            @inline.feed(type, node)
          elsif type == :text
            @pending.value << node.value.to_s if @collect_v && @pending
          elsif type == :start
            start(node)
          else
            finish(node.local_name)
          end
        end

        def start(node)
          case node.local_name
          when "row" then start_row(node.attribute("r"))
          when "c" then start_cell(node)
          when "f" then @pending&.formula = true
          when "v" then start_value
          when "is" then start_inline
          end
        end

        def start_value
          return unless @pending

          @pending.value = +""
          @collect_v = true
        end

        def start_inline
          return unless @pending

          @inline.reset
          @in_inline = true
        end

        def finish(name)
          case name
          when "v" then @collect_v = false
          when "is" then finish_inline
          when "c" then finish_cell
          when "row" then finish_row
          end
        end

        def finish_inline
          return unless @in_inline

          @in_inline = false
          @pending.inline = @inline.text
        end

        def start_row(reference)
          number = reference.nil? ? @row_number + 1 : Integer(reference, 10)
          raise Unreadable, "rows out of order" if number <= @row_number

          if number - 1 > @max_rows
            raise Rejection, "the sheet has more than #{@max_rows} data rows"
          end

          @rows.concat(Array.new(number - @row_number - 1)) if number - @row_number > 1
          @row_number = number
          @cells = []
          @next_column = 0
        end

        def start_cell(node)
          return unless @cells

          column = column_index(node.attribute("r")) || @next_column
          raise Unreadable, "too many columns" if column >= MAX_COLUMNS

          @next_column = column + 1
          @pending = Pending.new(column, node.attribute("t"), node.attribute("s"), nil, nil, false)
        end

        def column_index(reference)
          letters = reference.to_s[/\A[A-Za-z]+/]
          return nil unless letters

          letters.upcase.each_char.reduce(0) { |sum, char| (sum * 26) + char.ord - 64 } - 1
        end

        def finish_cell
          pending = @pending
          @pending = nil
          return unless pending

          if pending.formula
            @formula ||= [ @row_number, pending.column ]
            return
          end

          cell = build_cell(pending)
          @cells[pending.column] = cell if cell
        end

        def finish_row
          return unless @cells

          @cells.pop while !@cells.empty? && @cells.last.nil?
          @rows << (@cells.empty? ? nil : @cells)
          @cells = nil
        end

        def build_cell(pending)
          case pending.type
          when "inlineStr"
            pending.inline && Cell.new(kind: :string, text: pending.inline, date_style: false)
          when "s" then shared_cell(pending.value)
          when "b" then typed(pending, :boolean)
          when "e" then typed(pending, :error)
          when "d" then typed(pending, :iso_date)
          when nil, "n" then number_cell(pending)
          else typed(pending, :other)
          end
        end

        def shared_cell(value)
          return nil if value.nil?

          text = @strings.fetch(Integer(value.strip, 10)) { raise Unreadable, "bad shared string index" }
          Cell.new(kind: :string, text: text, date_style: false)
        end

        def typed(pending, kind)
          return nil if pending.value.nil?

          Cell.new(kind: kind, text: pending.value, date_style: false)
        end

        def number_cell(pending)
          value = pending.value&.strip
          return nil if value.nil? || value.empty?

          Cell.new(kind: :number, text: value, date_style: date_style?(pending.style))
        end

        def date_style?(style)
          return false if style.nil?

          @date_styles[Integer(style, 10)] || false
        end
      end
    end
  end
end
