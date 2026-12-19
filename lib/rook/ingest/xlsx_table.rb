# frozen_string_literal: true

require "bigdecimal"
require "date"
require "nokogiri"
require "set"
require "zlib"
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
    # 1. the zip opens, and its central directory lists each entry name once
    #    (the end-of-central-directory entry count must equal the entries
    #    read);
    # 2. no macro part (+vbaProject.bin+ in any directory, an
    #    +xl/macrosheets/+ part), no macro-enabled content type and no
    #    vbaProject relationship type, judged on the parsed (entity-decoded)
    #    +[Content_Types].xml+ and +xl/_rels/workbook.xml.rels+ values;
    # 3. the bytes the entries ACTUALLY inflate to stay within +max_bytes+,
    #    and each entry's CRC-32 matches its central directory record.
    #    Declared sizes are never trusted; inflating stops as soon as the
    #    budget is exceeded and nothing is written to disk;
    # 4. the main workbook part, found as the one officeDocument relationship
    #    of +_rels/.rels+ (+date1904+, the sheet list, the chosen sheet, which
    #    must not be hidden), with its relationships read from its own
    #    +_rels+ part;
    # 5. the sheet's row count stays within +max_rows+ data rows, counted
    #    below sheet row +header_row+ (default 1);
    # 6. (the caller) a formula anywhere in the sheet read.
    #
    # Inside +sheetData+ only an allowlist of main-namespace elements in their
    # proper place is accepted: a +row+ directly under +sheetData+, a +c+
    # directly under a row, and +f+, +v+ or +is+ directly under a +c+ (an
    # +is+ holding only +t+, +r+, +rPr+, +rPh+ and +phoneticPr+ text
    # structure). Any other element there, in any namespace (markup
    # compatibility included), is unreadable; elements outside +sheetData+ are
    # ignored. A sheet is found only through the relationships-namespace +id+
    # of its +sheet+ element. A cell reference must be letters then the row
    # number of its row. The XML elements of every part read share one budget
    # (+max_elements+), checked as the parts are read. A row never stores more
    # than +columns+ + 1 cells: the extra slot only marks a non-empty cell
    # beyond the mapping's width.
    #
    # Structure that two readers could resolve differently is unreadable: zip
    # entry names equal ignoring case, a repeated relationship Id, sheet names
    # equal ignoring case, and +si+ or +t+ outside the main namespace in the
    # shared strings. Excel +_xHHHH_+ escapes in string text are decoded before
    # the text is validated, and shared strings are interned.
    #
    # No string may hold more than +max_cell_chars+ characters (after escape
    # decoding), whether a shared string, referenced or not, or an inline
    # string; collecting stops as soon as a string cannot fit. The text of
    # every stored cell (header, numbers and cells beyond the mapped width
    # included, a shared string once per cell that references it) adds up to
    # at most +max_text_chars+ characters, checked while the sheet is read,
    # so the work after reading is linear in the decompressed size.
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
      REL_NS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
      MACRO_RELATIONSHIP = /vbaproject/i
      CELL_REFERENCE = /\A([A-Za-z]+)(\d+)\z/
      EOCD_SIGNATURE = [ 0x06054b50 ].pack("V")
      ZIP64_LOCATOR_SIGNATURE = [ 0x07064b50 ].pack("V")
      ZIP64_EOCD_SIGNATURE = [ 0x06064b50 ].pack("V")
      EOCD_SIZE = 22
      EOCD_SEARCH = EOCD_SIZE + 65_535
      BUILTIN_DATE_FORMATS = [ 14, 15, 16, 17, 22 ].freeze
      MACRO_PART = %r{(\A|/)vbaproject\.bin\z|\Axl/macrosheets/}
      MACRO_CONTENT_TYPE = /macroenabled|vbaproject|macrosheet/i
      NUMBER_TEXT = /\A-?\d+(\.\d+)?([eE][+-]?\d+)?\z/
      ESCAPE = /_x([0-9A-Fa-f]{4})_/
      ESCAPE_WIDTH = 7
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

      def read(path, max_bytes:, max_rows:, columns:, sheet: nil, max_elements: 4_000_000,
                 max_cell_chars: 32_767, max_text_chars: 64 * 1024 * 1024, header_row: 1)
        Zip::File.open(path) do |zip|
          reject_duplicate_entries(path, zip.entries.size)
          entries = zip.entries.reject(&:directory?).to_h { |entry| [ entry.name, entry ] }
          reject_folded_duplicates(entries.keys)
          budget = ElementBudget.new(max_elements)
          reject_macro_parts(entries)
          reject_macro_content_type(entries["[Content_Types].xml"], max_bytes, budget)
          enforce_expanded_bound(entries.values, max_bytes)

          package = Package.new(entries, budget, sheet, max_cell_chars)
          sheet_part = package.sheet_part(sheet)
          styles = package.date_styles
          strings = package.shared_strings
          reader = SheetReader.new(strings, styles, max_rows, columns, header_row: header_row,
                                   max_cell_chars: max_cell_chars, max_text_chars: max_text_chars)
          rows, formula = reader.read(package.stream(sheet_part), budget)
          Table.new(rows: rows, date1904: package.date1904, formula: formula)
        end
      end

      # The end-of-central-directory record's entry total must equal the
      # entries the zip library returned: a repeated entry name collapses in
      # the library and would hide one of the parts. Any problem reading the
      # record is unreadable.
      def reject_duplicate_entries(path, seen)
        total = central_directory_total(path)
        raise Unreadable, "duplicate or missing zip entries" unless total == seen
      end

      def central_directory_total(path)
        File.open(path, "rb") do |file|
          size = file.size
          tail_start = [ size - EOCD_SEARCH, 0 ].max
          file.seek(tail_start)
          tail = file.read
          at = tail.rindex(EOCD_SIGNATURE) or raise Unreadable, "no end of central directory"
          record = tail.byteslice(at, EOCD_SIZE)
          raise Unreadable, "short end of central directory" unless record && record.bytesize == EOCD_SIZE

          total = record.byteslice(10, 2).unpack1("v")
          total == 0xFFFF ? zip64_total(file, tail_start + at) : total
        end
      end

      def zip64_total(file, eocd_offset)
        raise Unreadable, "no zip64 locator" if eocd_offset < 20

        file.seek(eocd_offset - 20)
        locator = file.read(20)
        raise Unreadable, "no zip64 locator" unless locator&.bytesize == 20 && locator.start_with?(ZIP64_LOCATOR_SIGNATURE)

        file.seek(locator.byteslice(8, 8).unpack1("Q<"))
        record = file.read(56)
        raise Unreadable, "no zip64 record" unless record&.bytesize == 56 && record.start_with?(ZIP64_EOCD_SIGNATURE)

        record.byteslice(32, 8).unpack1("Q<")
      end

      # Two entry names that differ only in case would read as one part on a
      # case-insensitive file system and as two on another.
      def reject_folded_duplicates(names)
        return if names.uniq { |name| name.downcase(:fold) }.size == names.size

        raise Unreadable, "zip entry names that differ only in case"
      end

      def reject_macro_parts(entries)
        return unless entries.keys.any? { |name| name.downcase.match?(MACRO_PART) }

        raise Rejection, "the workbook holds macros, which are never read"
      end

      def reject_macro_content_type(entry, max_bytes, budget)
        raise Unreadable, "no content types" unless entry

        macro = false
        entry.get_input_stream do |io|
          walk(BoundedIO.new(io, max_bytes), budget) do |type, node|
            next unless type == :start && %w[Override Default].include?(node.local_name)

            macro ||= %w[ContentType PartName Extension].any? { |name| node.attribute(name).to_s.match?(MACRO_CONTENT_TYPE) }
          end
        end
        raise Rejection, "the workbook is macro-enabled, which is never read" if macro
      end

      # Counts the bytes each entry really inflates to, across all entries,
      # and checks each entry's CRC-32 over those bytes against the one the
      # central directory records.
      def enforce_expanded_bound(entries, max_bytes)
        total = 0
        entries.each do |entry|
          crc = 0
          entry.get_input_stream do |io|
            while (chunk = io.read(CHUNK))
              total += chunk.bytesize
              raise_over_bound(max_bytes) if total > max_bytes
              crc = Zlib.crc32(chunk, crc)
            end
          end
          raise Unreadable, "an entry does not match its checksum" unless crc == entry.crc
        end
      end

      def raise_over_bound(max_bytes)
        raise Rejection, "the workbook expands to more than #{max_bytes} bytes (#{max_bytes / (1024 * 1024)} MiB)"
      end

      # Yields [type, reader] for each XML event. An empty element yields its
      # start then its end. A DOCTYPE or entity reference is refused, so no
      # entity is ever expanded. Each element start is counted against the
      # shared +budget+ as it is read.
      def walk(io, budget)
        reader = Nokogiri::XML::Reader.from_io(io, nil, nil, Nokogiri::XML::ParseOptions::NONET)
        reader.each do |node|
          case node.node_type
          when TYPE_ELEMENT
            budget.count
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
      def walk_scoped(io, budget)
        path = []
        walk(io, budget) do |type, node|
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

      # Decodes Excel's +_xHHHH_+ escapes (four hex digits, either case) in one
      # left-to-right pass, so +_x005F_+ yields a literal underscore and the
      # output is never decoded again. A surrogate code unit alone has no
      # character and is unreadable.
      def decode_escapes(text)
        return text unless text.include?("_x")

        text.gsub(ESCAPE) do
          code = Regexp.last_match(1).to_i(16)
          raise Unreadable, "bad character escape" if (0xD800..0xDFFF).cover?(code)

          [ code ].pack("U")
        end
      end

      # An xsd:boolean attribute value: 1 or true, surrounding whitespace ignored.
      def xml_true?(value)
        %w[1 true].include?(value.to_s.strip)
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

      # One count of XML element starts, shared by every part the reader
      # parses. Going over the limit refuses the workbook.
      class ElementBudget
        def initialize(limit)
          @limit = limit
          @used = 0
        end

        def count
          @used += 1
          return if @used <= @limit

          raise Rejection, "the workbook holds more than #{@limit} XML elements"
        end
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

      # The parts of the package this reader needs. The main workbook part is
      # the target of the one officeDocument relationship in +_rels/.rels+; its
      # relationships live in +<dir>/_rels/<name>.rels+ and the sheet, styles
      # and shared-strings targets are resolved against its directory.
      class Package
        OFFICE_DOCUMENT = %r{/officeDocument\z}
        ROOT_RELATIONSHIPS = "_rels/.rels"

        def initialize(entries, budget, wanted, max_cell_chars)
          @entries = entries
          @max_cell_chars = max_cell_chars
          @budget = budget
          @wanted = wanted
          @main = main_part
          @directory = File.dirname(@main)
          @relationships = read_relationships(rels_part(@main), @directory)
          read_workbook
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

          target = chosen[1] && @relationships.dig(chosen[1], :target) or raise Unreadable, "sheet has no part"
          raise Unreadable, "missing sheet part" unless @entries.key?(target)

          target
        end

        # One boolean per cellXfs index: does its number format show a date.
        def date_styles
          part = related_part("/styles", "xl/styles.xml")
          return [] unless part

          formats = {}
          styles = []
          XlsxTable.walk_scoped(stream(part), @budget) do |type, node, path|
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
          builder = TextCollector.new(@max_cell_chars)
          XlsxTable.walk(stream(part), @budget) do |type, node|
            reject_foreign_text(type, node)
            if type == :start && node.local_name == "si"
              builder.reset
            elsif type == :end && node.local_name == "si"
              strings << -builder.text
            else
              builder.feed(type, node)
            end
          end
          strings
        end

        private

        # +si+ and +t+ count only in the main namespace, so a foreign element
        # of that name must not be read as text by one reader and skipped by
        # another.
        def reject_foreign_text(type, node)
          return unless type == :start && %w[si t].include?(node.local_name) && node.namespace_uri != MAIN_NS

          raise Unreadable, "foreign-namespace #{node.local_name} in shared strings"
        end

        def main_part
          raise Unreadable, "no package relationships" unless @entries.key?(ROOT_RELATIONSHIPS)

          found = read_relationships(ROOT_RELATIONSHIPS, ".").values.select { |rel| rel[:type].match?(OFFICE_DOCUMENT) }
          raise Unreadable, "not exactly one main part" unless found.size == 1

          found.first[:target]
        end

        def rels_part(part)
          directory = File.dirname(part)
          [ (directory == "." ? nil : directory), "_rels", "#{File.basename(part)}.rels" ].compact.join("/")
        end

        def date_number_format?(id, formats)
          number = Integer(id.to_s, 10)
          code = formats[number.to_s]
          return XlsxTable.date_format?(code) if code

          BUILTIN_DATE_FORMATS.include?(number)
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
          scope = RelationshipPrefixes.new
          names = Set.new
          XlsxTable.walk_scoped(stream(@main), @budget) do |type, node, path|
            if type == :end
              scope.leave
              next
            end
            next unless type == :start

            scope.enter(node)
            case path
            when %w[workbook workbookPr] then @date1904 = XlsxTable.xml_true?(node.attribute("date1904"))
            when %w[workbook sheets sheet] then add_sheet(node, scope, names)
            end
          end
        end

        # The relationship id is resolved only for the sheet that will be
        # read (the one asked for, else the first), so its cost does not grow
        # with the number of sheets.
        def add_sheet(node, scope, names)
          name = node.attribute("name").to_s
          raise Unreadable, "two sheets with one name" unless names.add?(name.downcase(:fold))

          chosen = @wanted ? name == @wanted : @sheets.empty?
          @sheets << [ name, chosen ? scope.relationship_id(node) : nil, node.attribute("state").to_s ]
        end

        # Relationships of +part+ by Id, targets resolved against +base+. A
        # repeated Id is unreadable: two readers could pick different ones.
        def read_relationships(part, base)
          raise Unreadable, "no relationships" unless @entries.key?(part)

          relationships = {}
          XlsxTable.walk(stream(part), @budget) do |type, node|
            next unless type == :start && node.local_name == "Relationship"

            id = node.attribute("Id")
            raise Unreadable, "repeated relationship Id" if relationships.key?(id)

            relationships[id] = relationship(node, base)
          end
          relationships.reject { |_id, rel| rel[:external] }
        end

        def relationship(node, base)
          type = node.attribute("Type").to_s
          raise Rejection, "the workbook holds a macro relationship, which is never read" if type.match?(MACRO_RELATIONSHIP)

          target = File.expand_path(node.attribute("Target").to_s, "/#{base == '.' ? '' : base}")[1..]
          { type: type, target: target, external: node.attribute("TargetMode").to_s.casecmp?("External") }
        end
      end

      # The prefixes bound to the relationships namespace at the current
      # element. Each element pushes only the declarations it makes and its
      # end pops them, so the work per element is its own declarations, not
      # the scope it inherits.
      class RelationshipPrefixes
        def initialize
          @bindings = Hash.new { |hash, prefix| hash[prefix] = [] }
          @declared = []
          @active = {}
        end

        def enter(node)
          @declared.push(node.attribute_count.positive? ? declare(node) : [])
        end

        def leave
          @declared.pop.each do |prefix|
            @bindings[prefix].pop
            refresh(prefix)
          end
        end

        # Only an +id+ attribute in the relationships namespace counts,
        # whatever prefix the writer chose; a plain or foreign +id+ is ignored.
        def relationship_id(node)
          @active.each_key { |prefix| (id = node.attribute("#{prefix}:id")) && (return id) }
          nil
        end

        private

        def declare(node)
          node.attributes.filter_map do |name, uri|
            next unless name.start_with?("xmlns:")

            prefix = name.delete_prefix("xmlns:")
            @bindings[prefix].push(uri)
            refresh(prefix)
            prefix
          end
        end

        def refresh(prefix)
          if @bindings[prefix].last == REL_NS
            @active[prefix] = true
          else
            @active.delete(prefix)
          end
        end
      end

      # Collects the text of a shared string or inline string: every +t+
      # element, rich-text runs included, and not phonetic (+rPh+) runs.
      class TextCollector
        # +limit+ is the most characters a string may hold. Decoding turns each
        # seven-character escape into one character at best, so raw text past
        # seven times the limit is over it whatever it decodes to.
        def initialize(limit)
          @limit = limit
          reset
        end

        def reset
          @text = +""
          @raw_chars = 0
          @in_t = false
          @phonetic = 0
        end

        # The collected text with its +_xHHHH_+ escapes decoded.
        def text
          decoded = XlsxTable.decode_escapes(@text)
          raise_over_limit if decoded.length > @limit
          decoded
        end

        def feed(type, node)
          case type
          when :start then start(node.local_name)
          when :end then finish(node.local_name)
          when :text then add(node.value.to_s) if @in_t && @phonetic.zero?
          end
        end

        private

        def add(value)
          @text << value
          @raw_chars += value.length
          raise_over_limit if @raw_chars > @limit * ESCAPE_WIDTH
        end

        def raise_over_limit
          raise Rejection, "a cell holds more than #{@limit} characters"
        end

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
      # under such a row; +v+, +f+ and +is+ only inside such a +c+. Any other
      # element inside +sheetData+ makes the sheet unreadable. A row is never
      # stored wider than +columns+ + 1 cells.
      class SheetReader
        Pending = Struct.new(:column, :type, :style, :value, :inline, :formula)
        ClosingNode = Struct.new(:local_name)

        SHEET_DATA = %w[worksheet sheetData].freeze
        ROW = %w[worksheet sheetData row].freeze
        CELL = %w[worksheet sheetData row c].freeze
        CELL_PART_DEPTH = CELL.size + 1
        CELL_PARTS = %w[f v is].freeze
        # Allowed children of each element inside an inline string +is+; +rPr+
        # takes any main-namespace property element.
        INLINE_CHILDREN = {
          "is" => %w[t r rPh phoneticPr], "r" => %w[rPr t], "rPh" => %w[t]
        }.freeze

        def initialize(strings, date_styles, max_rows, columns, max_cell_chars:, max_text_chars:, header_row: 1)
          @header_row = header_row
          @max_text_chars = max_text_chars
          @text_chars = 0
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
          @inline = TextCollector.new(max_cell_chars)
          @in_inline = false
        end

        def read(io, budget)
          XlsxTable.walk_scoped(io, budget) { |type, node, path| handle(type, node, path) }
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
          reject_misplaced(path)
          return @inline.feed(:start, node) if @in_inline

          if path == ROW then start_row(node.attribute("r"))
          elsif path == CELL then start_cell(node)
          elsif path.size == CELL_PART_DEPTH && path[0, CELL.size] == CELL then start_part(path.last)
          end
        end

        # Inside sheetData only the expected structure is allowed; anything
        # else, in any namespace, is not read around: the sheet is refused.
        def reject_misplaced(path)
          return unless path[0, SHEET_DATA.size] == SHEET_DATA && path.size > SHEET_DATA.size
          return if expected_element?(path)

          raise Unreadable, "unexpected #{path.last.delete_prefix('?')} element in sheetData"
        end

        def expected_element?(path)
          case path.size
          when ROW.size then path == ROW
          when CELL.size then path == CELL
          when CELL_PART_DEPTH then path[0, CELL.size] == CELL && CELL_PARTS.include?(path.last)
          else path[0, CELL_PART_DEPTH] == CELL + [ "is" ] && inline_child?(path[-2], path.last)
          end
        end

        def inline_child?(parent, name)
          return !name.start_with?("?") if parent == "rPr" && path_main?(parent)

          INLINE_CHILDREN.fetch(parent, []).include?(name)
        end

        def path_main?(name)
          !name.start_with?("?")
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
          ClosingNode.new(path.last.delete_prefix("?"))
        end

        def start_row(reference)
          number = reference.nil? ? @row_number + 1 : row_number(reference)
          raise Unreadable, "rows out of order" if number <= @row_number

          if number - @header_row > @max_rows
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
        # has none. A reference is 1-3 ASCII letters up to XFD then the digits
        # of its row's number; the letters are never folded into a number
        # before that check.
        def column_index(reference)
          return nil if reference.nil?

          match = CELL_REFERENCE.match(reference) or raise Unreadable, "bad cell reference"
          letters = match[1]
          raise Unreadable, "bad column letters" if letters.size > MAX_COLUMN_LETTERS
          raise Unreadable, "cell reference names another row" unless match[2].match?(INDEX_TEXT) && Integer(match[2], 10) == @row_number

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
          return unless cell

          count_text(cell.text)
          store(pending.column, cell)
        end

        def count_text(text)
          @text_chars += text.length
          return if @text_chars <= @max_text_chars

          raise Rejection, "the sheet holds more than #{@max_text_chars} characters of cell text"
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
