# frozen_string_literal: true

require "csv"
require "date"
require "digest"
require_relative "report_mapping"
require_relative "supplemental_vocabulary"
require_relative "xlsx_table"

module Rook
  module Ingest
    # Shared location for an extract that could not be accepted. Rescue the
    # subclasses; both name the extract basename and, when known, the column
    # and data-row number.
    class ExtractFailure < StandardError
      attr_reader :extract, :column, :row

      def initialize(message, extract:, column: nil, row: nil)
        @extract = extract
        @column = column
        @row = row
        super(message)
      end
    end

    # The extract was read, and its header or a data row violated the mapping.
    # The whole file is rejected; nothing is yielded.
    class ExtractRejectedError < ExtractFailure; end

    # The extract could not be read (missing, a directory, invalid UTF-8,
    # malformed CSV, zero bytes, whitespace only, or raw bytes that do not
    # end with a newline). This is not an empty population. A missing final
    # newline says "could not read <basename>: the file does not end with a
    # line break (possibly truncated)". The other cases say
    # "could not read <basename>".
    class ExtractUnreadableError < ExtractFailure; end

    # One CSV or Excel (.xlsx) report extract plus the ReportMapping that turns rows into FHIR
    # resources, for a SourceDescriptor on the +:report_extract+ channel. A
    # +registration+ mapping (the supplemental registration layout, rook#157)
    # instead requires a source on the +:supplemental+ channel; either
    # mismatch is an ArgumentError at construction.
    #
    # The whole file is validated — header, then every data row — before any
    # resource is yielded. Header checks run missing columns, then duplicate
    # names, then extras, so a header-less file reports a declared column and
    # never echoes a data cell. Rows that share the encounter entry's key
    # values become one Encounter (lineage is the first such row); each row
    # still contributes its Conditions, and each Condition references that
    # Encounter. A repeated Condition (same key, system URI, and code) rejects
    # the extract and names the later row (except in a mapping with a
    # +blood_pressure+ entry, see below).
    #
    # A +lab+ row becomes an Observation: status +final+, category
    # +laboratory+, +effectiveDateTime+, and +valueQuantity+ (value and unit
    # only). A +procedure+ row becomes a Procedure: status +completed+ and
    # +performedDateTime+. Neither resource carries +issued+ or an encounter
    # reference. A repeated lab or procedure (same patient, date, system URI,
    # and code within that kind) rejects the extract, names the later row, and
    # sets +column+ to the code column. The message contains +duplicate+.
    #
    # A +blood_pressure+ row becomes a vital-signs Observation (LOINC 85354-9,
    # systolic and diastolic components in mm[Hg]) that references its
    # visit's Encounter. Its unit cell must be exactly mm[Hg], both readings
    # must be positive, and the systolic must be numerically above the
    # diastolic. Such extracts are denormalised (a visit with two diagnoses and
    # one reading repeats the reading), so in a mapping with a +blood_pressure+
    # entry a later row whose blood pressure (same key values, numerically
    # equal systolic and diastolic), encounter_diagnosis or procedure has the
    # same identity as an earlier one adds nothing; the first row's resource
    # and lineage stand. A repeated lab collapses only when its value
    # (numerically) and unit are equal; otherwise it rejects as +duplicate+
    # (later row, +column+ the lab code), even if the same row also repeats a
    # reading. A different reading on one visit is kept. Mappings without
    # +blood_pressure+ keep every duplicate rejection. The whole file is still
    # validated before the first yield.
    #
    # Resource ids are the SHA-256 hex digest of length-prefixed parts: the
    # source id and the mapping name, then the key values for an Encounter,
    # plus the system URI and code for a Condition. A lab id continues with
    # +lab+, patient, date, system URI, and code. A procedure id continues
    # with +procedure+ and those same four values. A blood pressure id
    # continues with +blood_pressure+, the key values, and the canonical
    # systolic and diastolic. Value and unit are not part of a lab id. The
    # mapping version is not part of any id. The digest is 64 hex characters,
    # so an id never contains raw cell text. Because the source id is part of
    # an Encounter id, two extracts describing one visit mint two Encounters;
    # Rook::Ingest.load refuses that (DuplicateVisitError).
    #
    # A bad column or cell raises ExtractRejectedError naming the extract
    # basename, the column, and "row N" (data rows are 1-based; the header is
    # not a row). A date rejection also names the expected format. A decimal
    # cell that is not a canonical decimal of at most 15 digits is rejected
    # ("is not a decimal") and the message never includes the cell text. A
    # lab value column, after that normalization, must be greater than zero
    # ("is not a positive result"). Zero is a common placeholder for an
    # unresulted test, so it is not a result. The check is that column only
    # and runs before any resource is built. A lab code in +NON_LAB_LOINC+
    # is rejected during row validation ("is not a lab code"). +column+ is
    # the code column and the message does not include the cell text. That
    # check also runs before any resource is built. A cell that contains +\p{C}+
    # (control, format, private use, unassigned, surrogate) is rejected. A
    # column used as a resource code, and a lab or blood pressure unit column, must be visible
    # ASCII (+[\x21-\x7E]+). A cell in an
    # encounter key column may contain U+0020 and no other whitespace, and
    # must be NFC. An extra or
    # duplicated header is echoed only when it is 1..64 characters and has no
    # +\p{C}+; otherwise the message says "an unexpected column" or "a
    # duplicated column" and +column+ is nil. Raw bytes that do not end with
    # a newline are ExtractUnreadableError, checked before parsing. Other
    # unreadable files raise ExtractUnreadableError ("could not read
    # <basename>"), never a silent empty set. Messages never include cell
    # text, except that a repeated registration patient names its identifier
    # value (already held to visible ASCII, at most 64 characters).
    #
    # With a +registration+ mapping every header and cell rule above still
    # applies, and: the identifier system cell is an absolute URI (+http://+,
    # +https://+ or +urn:+ and at least one more character), visible ASCII, at
    # most 256 characters; the identifier cell is 1..64 visible ASCII
    # characters; the beneficiary class cell is exactly two ASCII digits; the
    # eligibility cell is a declared code. Two rows with one identifier system
    # and value reject the file whether or not they agree (+row+ the later
    # row, +column+ the identifier column; the message names both rows and
    # says "disagree" when any value differs). Each row yields two social-history
    # Observations, the beneficiary class then the eligibility status, coded
    # with SupplementalJoin::FACT_SYSTEM. Their subject is the row's
    # identifier only: no Patient reference is guessed here
    # (SupplementalJoin resolves it). An id continues with +registration+,
    # the fact code, the identifier system and the identifier value.
    #
    # A path whose basename ends in +.xlsx+ (any case) is read as a workbook
    # (XlsxTable) through the same mapping, validation and data-row numbering:
    # sheet row N+1 is data row N, and the sheet is the first one in workbook
    # order, or the one the mapping's +sheet+ key names (a workbook without it
    # is rejected; a CSV load ignores the key). Any other path stays on the CSV
    # path. A +.xlsm+, +.xltm+, +.xlam+, +.xlsb+ or +.xls+ path is rejected
    # unopened, and so is an +.xlsx+ that holds a macro part or declares a
    # macro-enabled content type. No formula or macro is evaluated: any cell
    # with a formula (shared and array formulas included, cached value or not)
    # rejects the extract, naming the row and, when the header cell above it
    # is one of the mapping's declared columns, that column (+column+ is the
    # declared name or nil, +row+ nil for a formula in the header or a
    # preamble row). Inflated size is capped at
    # +XLSX_MAX_EXPANDED_BYTES+ across all entries, counted on the bytes
    # actually produced and not on declared sizes, and the sheet at
    # +XLSX_MAX_ROWS+ data rows, and XML parse work at
    # +XLSX_MAX_XML_ELEMENTS+ elements across every part read, no string
    # (shared, referenced or not, or inline) at more than +XLSX_MAX_CELL_CHARS+
    # characters, and the cell text of the sheet at +XLSX_MAX_TEXT_CHARS+
    # characters in all, a shared string counted once per cell that references
    # it. The row and text caps are checked while the sheet is read, before
    # any header or cell is validated. Cell types must fit the column. A date column takes a text cell
    # (validated like CSV against the mapping +format+) or a whole number cell
    # whose style is a date format, read as an Excel serial (1900 system with
    # serial 60 rejected, or 1904 when the workbook declares it) and stored as
    # YYYY-MM-DD whatever the +format+. A decimal column takes a text cell or
    # a plain number cell (its raw text, exactly, then the decimal rules). A
    # text column takes string cells only, so a numeric patient id must be
    # stored as text. A boolean, error, +t="d"+ or mistyped cell rejects.
    # Styled cells with no value to the right of the header are ignored, a
    # missing cell inside the header width is blank, and a non-empty cell
    # beyond it is "wrong number of cells". A file that is not a readable
    # zip or workbook raises ExtractUnreadableError ("could not read
    # <basename>").
    #
    # The mapping's +preamble_rows+ raw rows (CSV records or sheet rows) are
    # dropped unvalidated before the header row, after every readability
    # check above has passed on the whole file. Data-row numbering still
    # starts at 1 on the first row after the header, and the xlsx data-row
    # cap counts data rows only. A formula in a preamble row still rejects
    # the extract. A file with no rows after the preamble is rejected (its
    # first declared column is missing), never an empty population.
    class TabularFeed
      LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
      ACT_CODE_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
      CONDITION_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/condition-category"
      OBSERVATION_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
      # LOINC codes the engine reads in a non-lab role. lib/rook/crs/population.rb
      # matches each by code and does not check category: 85354-9 BP panel,
      # 8480-6 systolic, 8462-4 diastolic, 44261-6 PHQ-9 total, 82810-3
      # pregnancy status. The blood_pressure kind builds the BP codes; the
      # PHQ-9 and pregnancy kinds are follow-ups on #193.
      NON_LAB_LOINC = %w[85354-9 8480-6 8462-4 44261-6 82810-3].freeze
      LOINC_SYSTEM = "http://loinc.org"
      UCUM_SYSTEM = "http://unitsofmeasure.org"
      BP_PANEL_CODE = "85354-9"
      BP_UNIT = "mm[Hg]"
      PATIENT_ID_PATTERN = /\A[A-Za-z0-9\-.]{1,64}\z/
      # Sign optional, no leading zero, optional fractional digits. Digit
      # count (ignoring the sign and the decimal point) is capped separately.
      DECIMAL_CELL = /\A-?(0|[1-9][0-9]*)(\.[0-9]+)?\z/
      DECIMAL_MAX_DIGITS = 15
      BLANK_CELL = /\A[[:space:]]*\z/
      EDGE_WHITESPACE = /\A[[:space:]]|[[:space:]]\z/
      # Unicode Other: control, format, surrogate, private use, unassigned.
      OTHER_CHAR = /\p{C}/
      CODE_CELL = /\A[\x21-\x7E]+\z/
      # Whitespace other than U+0020. Key cells may keep an ordinary space.
      KEY_OTHER_SPACE = /[[:space:]&&[^ ]]/
      HEADER_ECHO_MAX = 64
      YEAR_MIN = 1800
      YEAR_MAX = 2199
      BOM = "\uFEFF"
      IDENTIFIER_SYSTEM_CELL = %r{\A(?:https?://|urn:)[\x21-\x7E]+\z}
      IDENTIFIER_SYSTEM_MAX = 256
      IDENTIFIER_CELL = /\A[\x21-\x7E]{1,64}\z/
      BENEFICIARY_CLASS_CELL = /\A[0-9]{2}\z/
      # Total bytes all workbook entries may inflate to, and data rows a sheet
      # may hold (#194).
      XLSX_MAX_EXPANDED_BYTES = 64 * 1024 * 1024
      XLSX_MAX_ROWS = 100_000
      XLSX_MAX_XML_ELEMENTS = 4_000_000
      # Excel's own cell limit, and the characters of cell text a sheet may
      # carry in all (a shared string counted once per referencing cell).
      XLSX_MAX_CELL_CHARS = 32_767
      XLSX_MAX_TEXT_CHARS = 64 * 1024 * 1024
      XLSX_EXTENSION = ".xlsx"
      XLSX_MACRO_EXTENSIONS = %w[.xlsm .xltm .xlam].freeze
      XLSX_OTHER_EXTENSIONS = %w[.xlsb .xls].freeze

      attr_reader :source

      def initialize(path:, mapping:, source:)
        if mapping.respond_to?(:registration?) && mapping.registration?
          unless source.respond_to?(:supplemental?) && source.supplemental?
            raise ArgumentError, "source channel must be supplemental for a registration mapping"
          end
        elsif !(source.respond_to?(:report_extract?) && source.report_extract?)
          raise ArgumentError, "source channel must be report_extract"
        end

        @path = path.to_s
        @extract = File.basename(@path)
        @mapping = mapping
        @source = source
      end

      # Yields each FHIR resource after the extract has been accepted in full.
      # Returns an Enumerator when no block is given.
      def each_resource
        return enum_for(:each_resource) unless block_given?

        assemble_resources.each { |resource| yield resource }
      end

      # The report-extract lineage stamped on +resource+, or nil when the
      # resource does not carry the report-extract-row extension.
      def self.lineage(resource)
        nested = lineage_nodes(resource)
        return nil unless nested

        {
          extract: nested_value(nested, "extract", "valueString"),
          row: nested_value(nested, "row", "valueInteger"),
          mapping: nested_value(nested, "mapping", "valueString"),
          mapping_version: nested_value(nested, "mappingVersion", "valueString")
        }
      end

      def self.lineage_nodes(resource)
        return nil unless resource.is_a?(Hash)

        extensions = resource.dig("meta", "extension")
        return nil unless extensions.is_a?(Array)

        row_ext = extensions.find { |ext| ext.is_a?(Hash) && ext["url"] == LINEAGE_URL }
        nested = row_ext && row_ext["extension"]
        nested.is_a?(Array) ? nested : nil
      end
      private_class_method :lineage_nodes

      def self.nested_value(nested, url, key)
        ext = nested.find { |entry| entry.is_a?(Hash) && entry["url"] == url }
        ext && ext[key]
      end
      private_class_method :nested_value

      private

      def assemble_resources
        seen_encounters = {}
        seen_coded = {}
        resources = []

        validated_rows.each do |row_number, values|
          @mapping.resources.each do |spec|
            append_kind(resources, seen_encounters, seen_coded, spec, row_number, values)
          end
        end

        resources
      end

      def append_kind(resources, seen_encounters, seen_coded, spec, row_number, values)
        case spec.kind
        when "encounter"
          append_encounter(resources, seen_encounters, spec, row_number, values)
        when "encounter_diagnosis"
          append_coded(resources, seen_coded, spec, row_number, values, "condition") do
            build_diagnosis(spec, row_number, values)
          end
        when "lab"
          append_coded(resources, seen_coded, spec, row_number, values, "lab") do
            build_lab(spec, row_number, values)
          end
        when "procedure"
          append_coded(resources, seen_coded, spec, row_number, values, "procedure") do
            build_procedure(spec, row_number, values)
          end
        when "blood_pressure"
          append_blood_pressure(resources, seen_coded, spec, row_number, values)
        when "registration"
          append_registration(resources, seen_coded, spec, row_number, values)
        else
          raise InvalidMappingError, "unknown resource kind #{spec.kind.inspect}"
        end
      end

      def append_encounter(resources, seen, spec, row_number, values)
        key = key_values(spec, values)
        return if seen[key]

        seen[key] = row_number
        resources << build_encounter(spec, row_number, values)
      end

      # One duplicate rule for every coded kind. +noun+ keeps the existing
      # condition message ("duplicate condition") and names lab and procedure
      # the same way. Identity is per kind, so kinds do not collide.
      #
      # When the mapping has a blood_pressure entry the rows are denormalised,
      # so a repeated diagnosis, procedure or lab (equal value and unit) adds
      # nothing and the first row's resource stands. A repeated lab whose
      # value or unit differs still rejects.
      def append_coded(resources, seen, spec, row_number, values, noun)
        identity = coded_identity(spec, values)
        bucket = (seen[spec.kind] ||= {})
        if bucket.key?(identity)
          return if collapsible_repeat?(spec, values, bucket[identity])

          raise reject(
            "#{@extract}: row #{row_number} is a duplicate #{noun}",
            column: spec.code,
            row: row_number
          )
        end

        bucket[identity] = [ row_number, lab_result(spec, values) ]
        resources << yield
      end

      def collapsible_repeat?(spec, values, first)
        return false unless blood_pressure_mapping?

        spec.kind != "lab" || first.last == lab_result(spec, values)
      end

      # Numeric equality, so 7 and 7.0 are one value.
      def lab_result(spec, values)
        return nil unless spec.kind == "lab"

        [ values.fetch(spec.value), values.fetch(spec.unit) ]
      end

      def blood_pressure_mapping?
        return @blood_pressure_mapping if defined?(@blood_pressure_mapping)

        @blood_pressure_mapping = @mapping.resources.any? { |spec| spec.kind == "blood_pressure" }
      end

      # A reading repeated on one visit (same key values, numerically equal
      # systolic and diastolic) adds nothing; the first row's Observation and
      # lineage stand. Different readings on one visit are all kept.
      def append_blood_pressure(resources, seen, spec, row_number, values)
        identity = blood_pressure_identity(spec, values)
        bucket = (seen[spec.kind] ||= {})
        return if bucket[identity]

        bucket[identity] = row_number
        resources << build_blood_pressure(spec, row_number, values)
      end

      # One row per patient (identifier system and value). A repeat rejects the
      # file whether or not the rows agree.
      def append_registration(resources, seen, spec, row_number, values)
        patient = [ values.fetch(spec.identifier_system), values.fetch(spec.identifier) ].freeze
        bucket = (seen[spec.kind] ||= {})
        if (first = bucket[patient])
          first_row, first_values = first
          detail = first_values == values ? "repeat" : "disagree for"
          raise reject(
            "#{@extract}: rows #{first_row} and #{row_number} #{detail} patient #{patient.last}",
            column: spec.identifier,
            row: row_number
          )
        end

        bucket[patient] = [ row_number, values ]
        resources << build_registration_fact(spec, row_number, values, :beneficiary_class)
        resources << build_registration_fact(spec, row_number, values, :eligibility)
      end

      def blood_pressure_identity(spec, values)
        [
          *key_values(encounter_spec, values),
          canonical_number(values.fetch(spec.systolic)),
          canonical_number(values.fetch(spec.diastolic))
        ].freeze
      end

      # 128 and 128.0 are one number.
      def canonical_number(number)
        number == number.to_i ? number.to_i.to_s : number.to_s
      end

      def coded_identity(spec, values)
        system_uri = system_uri_for(spec, values)
        code = values.fetch(spec.code)
        case spec.kind
        when "encounter_diagnosis"
          [ key_values(encounter_spec, values), system_uri, code ].freeze
        when "lab", "procedure"
          [ values.fetch(spec.patient), values.fetch(spec.date), system_uri, code ].freeze
        else
          raise InvalidMappingError, "unknown resource kind #{spec.kind.inspect}"
        end
      end

      def validated_rows
        reject_unsupported_workbook_extension
        table = xlsx? ? read_xlsx : parse_csv(read_text)
        table = table.drop(@mapping.preamble_rows)
        names = validate_header(table.first)
        data = drop_trailing_empty_rows(table.drop(1))
        data = pad_to_header(data, names.size) if xlsx?
        if data.empty?
          raise reject("#{@extract}: no data rows")
        end

        data.map.with_index(1) do |cells, row_number|
          if empty_row?(cells)
            raise reject("#{@extract}: row #{row_number} is empty", row: row_number)
          end

          values = validate_row(names, cells, row_number)
          reject_non_lab_loinc(values, row_number)
          reject_non_positive_lab_values(values, row_number)
          reject_invalid_blood_pressure(values, row_number)
          [ row_number, values ]
        end
      end

      def xlsx?
        @extract.downcase.end_with?(XLSX_EXTENSION)
      end

      # Extension first, so a macro-enabled or legacy workbook is never opened.
      def reject_unsupported_workbook_extension
        extension = File.extname(@extract).downcase
        if XLSX_MACRO_EXTENSIONS.include?(extension)
          raise reject("#{@extract}: macro-enabled workbooks are not read")
        end
        return unless XLSX_OTHER_EXTENSIONS.include?(extension)

        raise reject("#{@extract}: not an xlsx workbook")
      end

      def read_xlsx
        table = XlsxTable.read(
          @path, max_bytes: XLSX_MAX_EXPANDED_BYTES, max_rows: XLSX_MAX_ROWS, header_row: @mapping.preamble_rows + 1,
          max_elements: XLSX_MAX_XML_ELEMENTS, columns: @mapping.columns.size, sheet: @mapping.sheet,
          max_cell_chars: XLSX_MAX_CELL_CHARS, max_text_chars: XLSX_MAX_TEXT_CHARS
        )
        @xlsx_date1904 = table.date1904
        reject_xlsx_formula(table)
        table.rows
      rescue XlsxTable::Rejection => error
        raise reject("#{@extract}: #{error.message}")
      rescue XlsxTable::Unreadable, Zip::Error, Nokogiri::XML::SyntaxError, Zlib::Error, SystemCallError,
             IOError, EncodingError, ArgumentError, RangeError, TypeError
        raise unreadable
      end

      def reject_xlsx_formula(table)
        return unless table.formula

        sheet_row, column_index = table.formula
        header_row = @mapping.preamble_rows + 1
        if sheet_row < header_row
          raise reject("#{@extract}: a preamble row holds a formula")
        end
        if sheet_row == header_row
          raise reject("#{@extract}: the header row holds a formula")
        end

        row_number = sheet_row - header_row
        name = header_text(table.rows[header_row - 1]&.at(column_index))
        name = nil unless @mapping.columns.include?(name)
        where = name ? "column #{name} row #{row_number}" : "row #{row_number}"
        raise reject("#{@extract}: #{where} holds a formula", column: name, row: row_number)
      end

      # A missing cell inside the header width is blank. Cells beyond it stay,
      # so a non-empty one is "wrong number of cells".
      def pad_to_header(rows, width)
        rows.map do |cells|
          cells.nil? || cells.empty? || cells.size >= width ? cells : cells + Array.new(width - cells.size)
        end
      end

      def header_text(cell)
        case cell
        when nil then ""
        when XlsxTable::Cell then %i[string number].include?(cell.kind) ? cell.text : ""
        else cell.to_s
        end
      end

      # population.rb matches these codes by code and ignores category, so the
      # row is rejected before a laboratory Observation is built.
      def reject_non_lab_loinc(values, row_number)
        @mapping.resources.each do |spec|
          next unless spec.kind == "lab"

          name = spec.code
          next unless NON_LAB_LOINC.include?(values.fetch(name))

          raise reject(
            "#{@extract}: column #{name} row #{row_number} is not a lab code",
            column: name,
            row: row_number
          )
        end
      end

      # The cell is already a decimal. Only the lab entry's value column is
      # held to this rule, so another decimal column may still be zero.
      def reject_non_positive_lab_values(values, row_number)
        @mapping.resources.each do |spec|
          next unless spec.kind == "lab"

          name = spec.value
          next unless values.fetch(name) <= 0

          raise reject(
            "#{@extract}: column #{name} row #{row_number} is not a positive result",
            column: name,
            row: row_number
          )
        end
      end

      # The unit cell must be exactly mm[Hg], both readings positive, and the
      # systolic above the diastolic. The message never echoes the cell.
      def reject_invalid_blood_pressure(values, row_number)
        @mapping.resources.each do |spec|
          next unless spec.kind == "blood_pressure"

          unless values.fetch(spec.unit) == BP_UNIT
            raise reject(
              "#{@extract}: column #{spec.unit} row #{row_number} is not #{BP_UNIT}",
              column: spec.unit,
              row: row_number
            )
          end
          [ spec.systolic, spec.diastolic ].each do |name|
            next unless values.fetch(name) <= 0

            raise reject(
              "#{@extract}: column #{name} row #{row_number} is not a positive result",
              column: name,
              row: row_number
            )
          end
          next if values.fetch(spec.systolic) > values.fetch(spec.diastolic)

          raise reject(
            "#{@extract}: column #{spec.systolic} row #{row_number} is not above column #{spec.diastolic}",
            column: spec.systolic,
            row: row_number
          )
        end
      end

      # SystemCallError is the Errno::* family (missing file, directory, permissions).
      # ArgumentError and EncodingError here are invalid bytes, not bad dates.
      # A missing final newline is decided on the raw bytes, before parsing,
      # so a cut-off last row is never loaded.
      def read_text
        raw = File.binread(@path)
        raise unreadable if raw.empty?
        raise truncated unless raw.getbyte(-1) == "\n".ord

        text = raw.force_encoding(Encoding::UTF_8)
        raise unreadable unless text.valid_encoding?

        text = text.delete_prefix(BOM)
        raise unreadable if text.match?(BLANK_CELL)

        text
      rescue SystemCallError, IOError, EncodingError, ArgumentError
        raise unreadable
      end

      def parse_csv(text)
        rows = CSV.parse(text, headers: false)
        raise unreadable if rows.empty?

        rows
      rescue CSV::MalformedCSVError, EncodingError, ArgumentError
        raise unreadable
      end

      def drop_trailing_empty_rows(rows)
        rows = rows.dup
        rows.pop while !rows.empty? && empty_row?(rows.last)
        rows
      end

      def empty_row?(cells)
        cells.nil? || cells == []
      end

      def validate_header(header)
        names = Array(header).map { |cell| header_text(cell) }
        missing = @mapping.columns - names
        unless missing.empty?
          raise reject("#{@extract}: column #{missing.first} is missing", column: missing.first)
        end

        duplicate = names.tally.find { |_name, count| count > 1 }
        raise header_name_rejection(duplicate.first, duplicated: true) if duplicate

        extra = (names - @mapping.columns).first
        raise header_name_rejection(extra, duplicated: false) if extra

        names
      end

      # Echo a header only when it is short and has no +\p{C}+. Anything else
      # would put an unbounded or unprintable value on the error.
      def header_name_rejection(name, duplicated:)
        if echoable_header?(name)
          detail = duplicated ? "is duplicated" : "is not in the mapping"
          reject("#{@extract}: column #{name} #{detail}", column: name)
        else
          detail = duplicated ? "a duplicated column" : "an unexpected column"
          reject("#{@extract}: #{detail}")
        end
      end

      def echoable_header?(name)
        name.length.between?(1, HEADER_ECHO_MAX) && !name.match?(OTHER_CHAR)
      end

      def validate_row(names, cells, row_number)
        unless cells.is_a?(Array) && cells.size == names.size
          raise reject("#{@extract}: row #{row_number} has the wrong number of cells", row: row_number)
        end

        names.zip(cells).to_h do |name, raw|
          [ name, validate_cell(name, raw, row_number) ]
        end
      end

      def validate_cell(name, raw, row_number)
        raw = typed_cell(@mapping.column(name), raw, row_number) if raw.is_a?(XlsxTable::Cell)
        return raw.strftime("%Y-%m-%d") if raw.is_a?(Date)

        text = raw.nil? ? "" : raw.to_s
        if text.match?(BLANK_CELL)
          raise reject("#{@extract}: column #{name} row #{row_number} is blank", column: name, row: row_number)
        end
        if text.match?(EDGE_WHITESPACE) || text.match?(OTHER_CHAR)
          raise reject(
            "#{@extract}: column #{name} row #{row_number} has surrounding whitespace or an invisible character",
            column: name,
            row: row_number
          )
        end
        reject_denormalized_key_cell(name, text, row_number)

        column = @mapping.column(name)
        case column.type
        when "date" then normalize_date(column, text, row_number)
        when "decimal" then normalize_decimal(column, text, row_number)
        when "text" then normalize_text(column, text, row_number)
        else raise InvalidMappingError, "unknown column type #{column.type.inspect}"
        end
      end

      # An xlsx cell becomes the text the CSV rules take, or a Date for an
      # Excel serial. A cell whose type does not fit the column is rejected.
      def typed_cell(column, cell, row_number)
        return cell.text if cell.kind == :string

        fits = cell.kind == :number &&
               ((column.type == "date") == cell.date_style) &&
               %w[date decimal].include?(column.type)
        raise reject_cell_type(column.name, row_number) unless fits

        column.type == "date" ? serial_date(column, cell, row_number) : decimal_text(column, cell, row_number)
      end

      def serial_date(column, cell, row_number)
        date = XlsxTable.serial_to_date(cell.text, @xlsx_date1904)
        return date if date && acceptable_year?(date)

        raise reject(
          "#{@extract}: column #{column.name} row #{row_number} is not a valid Excel date",
          column: column.name, row: row_number
        )
      end

      def decimal_text(column, cell, row_number)
        XlsxTable.canonical_decimal(cell.text) || raise(reject_not_decimal(column.name, row_number))
      end

      def reject_cell_type(name, row_number)
        reject(
          "#{@extract}: column #{name} row #{row_number} has a cell type that does not fit the column",
          column: name, row: row_number
        )
      end

      def reject_denormalized_key_cell(name, text, row_number)
        return unless key_column?(name)
        return if key_cell_normalized?(text)

        raise reject(
          "#{@extract}: column #{name} row #{row_number} is not a normalized key value",
          column: name,
          row: row_number
        )
      end

      def key_cell_normalized?(text)
        !text.match?(KEY_OTHER_SPACE) && text.unicode_normalized?(:nfc)
      end

      def key_column?(name)
        encounter_spec&.key&.include?(name)
      end

      def normalize_date(column, text, row_number)
        parsed = strict_date(text, column.format)
        if parsed.nil? || !acceptable_year?(parsed)
          raise reject(
            "#{@extract}: column #{column.name} row #{row_number} is not a #{column.format} date",
            column: column.name, row: row_number
          )
        end

        parsed.strftime("%Y-%m-%d")
      end

      def acceptable_year?(date)
        date.strftime("%Y").match?(/\A\d{4}\z/) && date.year.between?(YEAR_MIN, YEAR_MAX)
      end

      def strict_date(text, format)
        date = Date.strptime(text, format)
        return nil unless date.strftime(format) == text

        date
      rescue Date::Error, ArgumentError
        nil
      end

      def normalize_decimal(column, text, row_number)
        digits = text.count("0-9")
        unless text.match?(DECIMAL_CELL) && digits <= DECIMAL_MAX_DIGITS
          raise reject_not_decimal(column.name, row_number)
        end

        text.include?(".") ? Float(text) : Integer(text, 10)
      end

      def reject_not_decimal(name, row_number)
        reject(
          "#{@extract}: column #{name} row #{row_number} is not a decimal",
          column: name, row: row_number
        )
      end

      def normalize_text(column, text, row_number)
        enforce_visible_ascii(column, text, row_number)
        enforce_registration_cell(column, text, row_number)

        if @mapping.patient_column?(column.name) && !text.match?(PATIENT_ID_PATTERN)
          raise reject(
            "#{@extract}: column #{column.name} row #{row_number} is not a FHIR id",
            column: column.name, row: row_number
          )
        end

        if column.codes && !column.codes.key?(text)
          raise reject(
            "#{@extract}: column #{column.name} row #{row_number} is not a declared code",
            column: column.name, row: row_number
          )
        end

        text
      end

      # Code columns keep the existing "is not a code" message. Unit columns
      # use the same visible-ASCII pattern and say "is not a unit".
      def enforce_visible_ascii(column, text, row_number)
        return if text.match?(CODE_CELL)

        if @mapping.code_column?(column.name)
          raise reject(
            "#{@extract}: column #{column.name} row #{row_number} is not a code",
            column: column.name, row: row_number
          )
        end
        return unless @mapping.unit_column?(column.name)

        raise reject(
          "#{@extract}: column #{column.name} row #{row_number} is not a unit",
          column: column.name, row: row_number
        )
      end

      # The registration cell rules. Messages never echo the cell.
      def enforce_registration_cell(column, text, row_number)
        spec = @mapping.registration
        return unless spec

        detail =
          case column.name
          when spec.identifier_system then "is not an identifier system URI" unless identifier_system_cell?(text)
          when spec.identifier then "is not an identifier" unless text.match?(IDENTIFIER_CELL)
          when spec.beneficiary_class then "is not a two-digit beneficiary class" unless text.match?(BENEFICIARY_CLASS_CELL)
          end
        return unless detail

        raise reject(
          "#{@extract}: column #{column.name} row #{row_number} #{detail}",
          column: column.name, row: row_number
        )
      end

      def identifier_system_cell?(text)
        text.length <= IDENTIFIER_SYSTEM_MAX && text.match?(IDENTIFIER_SYSTEM_CELL)
      end

      def build_encounter(spec, row_number, values)
        {
          "resourceType" => "Encounter",
          "id" => content_id(key_values(spec, values)),
          "status" => spec.status,
          "class" => { "system" => ACT_CODE_SYSTEM, "code" => spec.class_code },
          "subject" => { "reference" => "Patient/#{values.fetch(spec.patient)}" },
          "period" => { "start" => values.fetch(spec.date) },
          "meta" => meta(row_number)
        }
      end

      def build_diagnosis(spec, row_number, values)
        system_uri = system_uri_for(spec, values)
        code = values.fetch(spec.code)
        resource = {
          "resourceType" => "Condition",
          "id" => content_id(key_values(encounter_spec, values) + [ system_uri, code ]),
          "category" => [
            { "coding" => [ { "system" => CONDITION_CATEGORY_SYSTEM, "code" => "encounter-diagnosis" } ] }
          ],
          "code" => { "coding" => [ { "system" => system_uri, "code" => code } ] },
          "subject" => { "reference" => "Patient/#{values.fetch(spec.patient)}" },
          "recordedDate" => values.fetch(spec.date),
          "meta" => meta(row_number)
        }
        if encounter_spec
          resource["encounter"] = { "reference" => "Encounter/#{content_id(key_values(encounter_spec, values))}" }
        end
        resource
      end

      def build_lab(spec, row_number, values)
        patient = values.fetch(spec.patient)
        date = values.fetch(spec.date)
        system_uri = system_uri_for(spec, values)
        code = values.fetch(spec.code)
        {
          "resourceType" => "Observation",
          "id" => content_id([ "lab", patient, date, system_uri, code ]),
          "status" => "final",
          "category" => [
            { "coding" => [ { "system" => OBSERVATION_CATEGORY_SYSTEM, "code" => "laboratory" } ] }
          ],
          "code" => { "coding" => [ { "system" => system_uri, "code" => code } ] },
          "subject" => { "reference" => "Patient/#{patient}" },
          "effectiveDateTime" => date,
          "valueQuantity" => { "value" => values.fetch(spec.value), "unit" => values.fetch(spec.unit) },
          "meta" => meta(row_number)
        }
      end

      def build_procedure(spec, row_number, values)
        patient = values.fetch(spec.patient)
        date = values.fetch(spec.date)
        system_uri = system_uri_for(spec, values)
        code = values.fetch(spec.code)
        {
          "resourceType" => "Procedure",
          "id" => content_id([ "procedure", patient, date, system_uri, code ]),
          "status" => "completed",
          "code" => { "coding" => [ { "system" => system_uri, "code" => code } ] },
          "subject" => { "reference" => "Patient/#{patient}" },
          "performedDateTime" => date,
          "meta" => meta(row_number)
        }
      end

      def build_blood_pressure(spec, row_number, values)
        patient = values.fetch(spec.patient)
        date = values.fetch(spec.date)
        {
          "resourceType" => "Observation",
          "id" => content_id([ "blood_pressure", *blood_pressure_identity(spec, values) ]),
          "status" => "final",
          "category" => [
            { "coding" => [ { "system" => OBSERVATION_CATEGORY_SYSTEM, "code" => "vital-signs" } ] }
          ],
          "code" => { "coding" => [ { "system" => LOINC_SYSTEM, "code" => BP_PANEL_CODE } ] },
          "subject" => { "reference" => "Patient/#{patient}" },
          "effectiveDateTime" => date,
          "encounter" => { "reference" => "Encounter/#{content_id(key_values(encounter_spec, values))}" },
          "component" => [
            bp_component("8480-6", values.fetch(spec.systolic)),
            bp_component("8462-4", values.fetch(spec.diastolic))
          ],
          "meta" => meta(row_number)
        }
      end

      # One supplemental fact: +attribute+ is a SupplementalJoin::ATTRIBUTES
      # key. The value system is the fact's; for eligibility it is also the
      # column's declared codes value.
      def build_registration_fact(spec, row_number, values, attribute)
        fact_code = SupplementalJoin::ATTRIBUTES.fetch(attribute)
        system = values.fetch(spec.identifier_system)
        identifier = values.fetch(spec.identifier)
        {
          "resourceType" => "Observation",
          "id" => content_id([ "registration", fact_code, system, identifier ]),
          "status" => "final",
          "category" => [
            { "coding" => [ { "system" => OBSERVATION_CATEGORY_SYSTEM, "code" => "social-history" } ] }
          ],
          "code" => { "coding" => [ { "system" => SupplementalJoin::FACT_SYSTEM, "code" => fact_code } ] },
          "valueCodeableConcept" => {
            "coding" => [
              { "system" => SupplementalJoin::VALUE_SYSTEMS.fetch(fact_code), "code" => values.fetch(spec.public_send(attribute)) }
            ]
          },
          "subject" => { "identifier" => { "system" => system, "value" => identifier } },
          "meta" => meta(row_number)
        }
      end

      def bp_component(loinc, value)
        {
          "code" => { "coding" => [ { "system" => LOINC_SYSTEM, "code" => loinc } ] },
          "valueQuantity" => { "value" => value, "unit" => BP_UNIT, "system" => UCUM_SYSTEM, "code" => BP_UNIT }
        }
      end

      def system_uri_for(spec, values)
        @mapping.column(spec.system).codes.fetch(values.fetch(spec.system))
      end

      def key_values(spec, values)
        spec.key.map { |column| values.fetch(column) }.freeze
      end

      def encounter_spec
        @encounter_spec ||= @mapping.resources.find { |spec| spec.kind == "encounter" }
      end

      # Byte-length prefixes make the preimage unambiguous. The digest is hex,
      # so cell text stays in the input and out of the id.
      def content_id(tail)
        parts = [ @source.id, @mapping.name, *tail ]
        material = parts.map { |part| "#{part.bytesize}:#{part}" }.join
        Digest::SHA256.hexdigest(material)
      end

      def meta(row_number)
        {
          "source" => @source.uri,
          "extension" => [
            {
              "url" => LINEAGE_URL,
              "extension" => [
                { "url" => "extract", "valueString" => @extract },
                { "url" => "row", "valueInteger" => row_number },
                { "url" => "mapping", "valueString" => @mapping.name },
                { "url" => "mappingVersion", "valueString" => @mapping.version }
              ]
            }
          ]
        }
      end

      def reject(message, column: nil, row: nil)
        ExtractRejectedError.new(message, extract: @extract, column: column, row: row)
      end

      def unreadable
        ExtractUnreadableError.new("could not read #{@extract}", extract: @extract)
      end

      def truncated
        ExtractUnreadableError.new(
          "could not read #{@extract}: the file does not end with a line break (possibly truncated)",
          extract: @extract
        )
      end
    end
  end
end
