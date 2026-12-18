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
    #    +xl/macrosheets/+ part) and no macro-enabled content type, judged on
    #    the parsed (entity-decoded) +[Content_Types].xml+ values;
    # 3. the bytes the entries ACTUALLY inflate to stay within +max_bytes+.
    #    Declared sizes are never trusted; inflating stops as soon as the
    #    budget is exceeded and nothing is written to disk;
    # 4. +xl/workbook.xml+ (+date1904+, the sheet list, the chosen sheet,
    #    which must not be hidden);
    # 5. the sheet's row count stays within +max_rows+ data rows;
    # 6. (the caller) a formula anywhere in the sheet read.
    #
    # Only SpreadsheetML main-namespace elements in their proper place are
    # read: a +row+ directly under +sheetData+, a +c+ directly under such a
    # row. A +row+ or +c+ in another namespace inside +sheetData+, or a nested
    # row, is unreadable; rows outside +sheetData+ are ignored. A row never
    # stores more than +columns+ + 1 cells: the extra slot only marks a
    # non-empty cell beyond the mapping's width.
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
      MAX_COLUMN_LETTERS = 3
      MAIN_NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
      BUILTIN_DATE_FORMATS = [ 14, 15, 16, 17, 22 ].freeze
      MACRO_PART = %r{(\A|/)vbaproject\.bin\z|\Axl/macrosheets/}
      MACRO_CONTENT_TYPE = /macroenabled|vbaproject|macrosheet/i
      NUMBER_TEXT = /\A-?\d+(\.\d+)?([eE][+-]?\d+)?\z/
      INDEX_TEXT = /\A\d{1,9}\z/
      HIDDEN_STATES = %w[hidden veryHidden].freeze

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

      def read(path, max_bytes:, max_rows:, columns:, sheet: nil)
        Zip::File.open(path) do |zip|
          entries = zip.entries.reject(&:directory?).to_h { |entry| [ entry.name, entry ] }
          reject_macro_parts(entries)
          reject_macro_content_type(entries["[Content_Types].xml"], max_bytes)
          enforce_expanded_bound(entries.values, max_bytes)

          package = Package.new(entries)
          sheet_part = package.sheet_part(sheet)
          styles = package.date_styles
          strings = package.shared_strings
          rows, formula = SheetReader.new(strings, styles, max_rows, columns).read(package.stream(sheet_part))
          Table.new(rows: rows, date1904: package.date1904, formula: formula)
        end
      end

      def reject_macro_parts(entries)
        return unless entries.keys.any? { |name| name.downcase.match?(MACRO_PART) }

        raise Rejection, "the workbook holds macros, which are never read"
      end

      def reject_macro_content_type(entry, max_bytes)
        raise Unreadable, "no content types" unless entry

        macro = false
        entry.get_input_stream do |io|
          walk(BoundedIO.new(io, max_bytes)) do |type, node|
            next unless type == :start && %w[Override Default].include?(node.local_name)

            macro ||= %w[ContentType PartName Extension].any? { |name| node.attribute(name).to_s.match?(MACRO_CONTENT_TYPE) }
          end
        end
        raise Rejection, "the workbook is macro-enabled, which is never read" if macro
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

      # Like +walk+, and also yields the open-element path: an Array holding
      # the local name of each ancestor-or-self element in the SpreadsheetML
      # main namespace, or "?" plus the local name for any other namespace.
      # The path is the live stack, so a caller must not keep it.
      def walk_scoped(io)
        path = []
        walk(io) do |type, node|
          case type
          when :start
            path.push(node.namespace_uri == MAIN_NS ? node.local_name : "?#{node.local_name}")
            yield type, node, path
          when :end
            yield type, node, path
            path.pop
          else yield type, node, path
          end
        end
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

      # Whether a number format code shows a calendar date: a d or y token
      # outside quoted text, [...] sections and escapes. Elapsed-time and
      # clock formats ([h]:mm, h:mm:ss, mm:ss) are not dates.
      def date_format?(code)
        stripped = code.gsub(/"[^"]*"/, "").gsub(/\[[^\]]*\]/, "").gsub(/[\\_*]./, "")
        stripped.match?(/[dy]/i)
      end

      # Reads at most +limit+ bytes of +io+, then refuses the workbook.
      class BoundedIO
        def initialize(io, limit)
          @io = io
          @left = limit
        end

        def read(length = nil, buffer = nil)
          chunk = @io.read(length, buffer)
          @left -= chunk.bytesize if chunk
          if @left.negative?
            raise Rejection, "the workbook expands to more than the allowed size"
          end

          chunk
        end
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
          chosen = wanted ? @sheets.find { |sheet| sheet.first == wanted } : @sheets.first
          unless chosen
            raise Unreadable, "no sheets" if @sheets.empty?

            raise Rejection, "sheet #{wanted} is not in the workbook"
          end
          raise Rejection, "the sheet to read is hidden, which is never read" if HIDDEN_STATES.include?(chosen[2])

          target = @relationships.dig(chosen[1], :target) or raise Unreadable, "sheet has no part"
          raise Unreadable, "missing sheet part" unless @entries.key?(target)

          target
        end

        # One boolean per cellXfs index: does its number format show a date.
        def date_styles
          part = related_part("/styles", "xl/styles.xml")
          return [] unless part

          formats = {}
          styles = []
          XlsxTable.walk_scoped(stream(part)) do |type, node, path|
            next unless type == :start && path.first == "styleSheet"

            case path
            when %w[styleSheet numFmts numFmt]
              formats[node.attribute("numFmtId")] = node.attribute("formatCode").to_s
            when %w[styleSheet cellXfs xf] then styles << node.attribute("numFmtId")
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
          XlsxTable.walk_scoped(stream("xl/workbook.xml")) do |type, node, path|
            next unless type == :start

            case path
            when %w[workbook workbookPr] then @date1904 = %w[1 true].include?(node.attribute("date1904").to_s.downcase)
            when %w[workbook sheets sheet]
              @sheets << [ node.attribute("name").to_s, relationship_id(node), node.attribute("state").to_s ]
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


      # Pull-parses one worksheet into rows of Cells. A row is data only as a
      # direct child of +sheetData+ in the main namespace; a +c+ only directly
      # under such a row; +v+, +f+ and +is+ only inside such a +c+. A row is
      # never stored wider than +columns+ + 1 cells.
      class SheetReader
        Pending = Struct.new(:column, :type, :style, :value, :inline, :formula)

        SHEET_DATA = %w[worksheet sheetData].freeze
        ROW = %w[worksheet sheetData row].freeze
        CELL = %w[worksheet sheetData row c].freeze
        CELL_PART_DEPTH = CELL.size + 1

        def initialize(strings, date_styles, max_rows, columns)
          @strings = strings
          @date_styles = date_styles
          @max_rows = max_rows
          @width = columns
          @rows = []
          @formula = nil
          @row_number = 0
          @cells = nil
          @seen = nil
          @pending = nil
          @collect_v = false
          @inline = TextCollector.new
          @in_inline = false
        end

        def read(io)
          XlsxTable.walk_scoped(io) { |type, node, path| handle(type, node, path) }
          [ @rows, @formula ]
        end

        private

        def handle(type, node, path)
          case type
          when :start then start(node, path)
          when :text then text(node, path)
          else finish(path)
          end
        end

        def text(node, path)
          if @in_inline
            @inline.feed(:text, node)
          elsif @collect_v && path == CELL + [ "v" ]
            @pending.value << node.value.to_s
          end
        end

        def start(node, path)
          return @inline.feed(:start, node) if @in_inline

          reject_misplaced(path)
          if path == ROW then start_row(node.attribute("r"))
          elsif path == CELL then start_cell(node)
          elsif path.size == CELL_PART_DEPTH && path[0, CELL.size] == CELL then start_part(path.last)
          end
        end

        # A row or cell in another namespace inside sheetData, a nested row
        # and a cell outside a row are not read around: the sheet is refused.
        def reject_misplaced(path)
          return unless path[0, SHEET_DATA.size] == SHEET_DATA && path.size > SHEET_DATA.size

          name = path.last.delete_prefix("?")
          return unless %w[row c].include?(name)
          return if path == ROW || path == CELL
          return if path.size > CELL.size

          raise Unreadable, "misplaced #{name} element"
        end

        def start_part(name)
          case name
          when "f" then @pending.formula = true
          when "v" then start_value
          when "is" then start_inline
          end
        end

        def start_value
          @pending.value = +""
          @collect_v = true
        end

        def start_inline
          @inline.reset
          @in_inline = true
        end

        def finish(path)
          if @in_inline
            return @inline.feed(:end, nil_node(path)) unless path == CELL + [ "is" ]

            @in_inline = false
            @pending.inline = @inline.text
          elsif path == CELL + [ "v" ] then @collect_v = false
          elsif path == CELL then finish_cell
          elsif path == ROW then finish_row
          end
        end

        # The collector only needs the local name of the element that closes.
        def nil_node(path)
          Struct.new(:local_name).new(path.last.delete_prefix("?"))
        end

        def start_row(reference)
          number = reference.nil? ? @row_number + 1 : row_number(reference)
          raise Unreadable, "rows out of order" if number <= @row_number

          if number - 1 > @max_rows
            raise Rejection, "the sheet has more than #{@max_rows} data rows"
          end

          @rows.concat(Array.new(number - @row_number - 1)) if number - @row_number > 1
          @row_number = number
          @cells = []
          @seen = {}
          @next_column = 0
        end

        def row_number(reference)
          raise Unreadable, "bad row reference" unless reference.match?(INDEX_TEXT)

          Integer(reference, 10)
        end

        def start_cell(node)
          column = column_index(node.attribute("r")) || @next_column
          raise Unreadable, "too many columns" if column >= MAX_COLUMNS
          raise Unreadable, "repeated cell reference" if @seen.key?(column)

          @seen[column] = true
          @next_column = column + 1
          @pending = Pending.new(column, node.attribute("t"), style_index(node.attribute("s")), nil, nil, false)
        end

        # Zero-based column of a reference such as "B7", or nil when the cell
        # has none. Only 1-3 ASCII letters up to XFD are read; the letters are
        # never folded into a number before that check.
        def column_index(reference)
          return nil if reference.nil?

          letters = reference[/\A[A-Za-z]+/]
          return nil unless letters
          raise Unreadable, "bad column letters" if letters.size > MAX_COLUMN_LETTERS

          index = letters.upcase.each_char.reduce(0) { |sum, char| (sum * 26) + char.ord - 64 } - 1
          raise Unreadable, "column beyond XFD" if index >= MAX_COLUMNS

          index
        end

        def style_index(text)
          return nil if text.nil?

          index = non_negative_index(text, "bad style index")
          raise Unreadable, "bad style index" if index >= @date_styles.size

          index
        end

        def non_negative_index(text, message)
          raise Unreadable, message unless text.match?(INDEX_TEXT)

          Integer(text, 10)
        end

        def finish_cell
          pending = @pending
          @pending = nil
          @collect_v = false
          if pending.formula
            @formula ||= [ @row_number, pending.column ]
            return
          end

          cell = build_cell(pending)
          store(pending.column, cell) if cell
        end

        # Slot +width+ stands for every column from there on: it only marks
        # that a non-empty cell lies beyond the mapping's columns.
        def store(column, cell)
          @cells[[ column, @width ].min] = cell
        end

        def finish_row
          @cells.pop while !@cells.empty? && @cells.last.nil?
          @rows << (@cells.empty? ? nil : @cells)
          @cells = nil
          @seen = nil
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

          index = non_negative_index(value.strip, "bad shared string index")
          text = @strings.fetch(index) { raise Unreadable, "bad shared string index" }
          Cell.new(kind: :string, text: text, date_style: false)
        end

        def typed(pending, kind)
          return nil if pending.value.nil?

          Cell.new(kind: kind, text: pending.value, date_style: false)
        end

        # Text that is not a plain decimal or exponent number becomes an
        # :other cell, which no column type accepts.
        def number_cell(pending)
          value = pending.value&.strip
          return nil if value.nil? || value.empty?
          return Cell.new(kind: :other, text: value, date_style: false) unless value.match?(NUMBER_TEXT)

          Cell.new(kind: :number, text: value, date_style: date_style?(pending.style))
        end

        def date_style?(style)
          !style.nil? && @date_styles[style]
        end
      end
    end
  end
end
