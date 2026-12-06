# frozen_string_literal: true

require "csv"
require "date"
require "digest"
require_relative "report_mapping"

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

    # One CSV report extract plus the ReportMapping that turns rows into FHIR
    # resources, for a SourceDescriptor on the +:report_extract+ channel.
    #
    # The whole file is validated — header, then every data row — before any
    # resource is yielded. Header checks run missing columns, then duplicate
    # names, then extras, so a header-less file reports a declared column and
    # never echoes a data cell. Rows that share the encounter entry's key
    # values become one Encounter (lineage is the first such row); each row
    # still contributes its Conditions, and each Condition references that
    # Encounter. A repeated Condition (same key, system URI, and code) rejects
    # the extract and names the later row.
    #
    # Resource ids are the SHA-256 hex digest of length-prefixed parts: the
    # source id, the mapping name, and the key values, plus the system URI and
    # code for a Condition. The mapping version is not part of the id. The
    # digest is 64 hex characters, so the id never contains raw cell text.
    #
    # A bad column or cell raises ExtractRejectedError naming the extract
    # basename, the column, and "row N" (data rows are 1-based; the header is
    # not a row). A date rejection also names the expected format. Any cell
    # that contains +\p{C}+ (control, format, private use, unassigned,
    # surrogate) is rejected. A column used as a resource code must be
    # visible ASCII (+[\x21-\x7E]+). A cell in an encounter key column may
    # contain U+0020 and no other whitespace, and must be NFC. An extra or
    # duplicated header is echoed only when it is 1..64 characters and has no
    # +\p{C}+; otherwise the message says "an unexpected column" or "a
    # duplicated column" and +column+ is nil. Raw bytes that do not end with
    # a newline are ExtractUnreadableError, checked before parsing. Other
    # unreadable files raise ExtractUnreadableError ("could not read
    # <basename>"), never a silent empty set. Messages never include cell
    # text.
    class TabularFeed
      LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
      ACT_CODE_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
      CONDITION_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/condition-category"
      PATIENT_ID_PATTERN = /\A[A-Za-z0-9\-.]{1,64}\z/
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

      attr_reader :source

      def initialize(path:, mapping:, source:)
        unless source.respond_to?(:report_extract?) && source.report_extract?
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
        seen_conditions = {}
        resources = []

        validated_rows.each do |row_number, values|
          @mapping.resources.each do |spec|
            case spec.kind
            when "encounter"
              key = key_values(spec, values)
              next if seen_encounters[key]

              seen_encounters[key] = row_number
              resources << build_encounter(spec, row_number, values)
            when "encounter_diagnosis"
              identity = condition_identity(spec, values)
              if seen_conditions[identity]
                raise reject(
                  "#{@extract}: row #{row_number} is a duplicate condition",
                  column: spec.code,
                  row: row_number
                )
              end

              seen_conditions[identity] = row_number
              resources << build_diagnosis(spec, row_number, values)
            else
              raise InvalidMappingError, "unknown resource kind #{spec.kind.inspect}"
            end
          end
        end

        resources
      end

      def validated_rows
        table = parse_csv(read_text)
        names = validate_header(table.first)
        data = drop_trailing_empty_rows(table.drop(1))
        if data.empty?
          raise reject("#{@extract}: no data rows")
        end

        data.map.with_index(1) do |cells, row_number|
          if empty_row?(cells)
            raise reject("#{@extract}: row #{row_number} is empty", row: row_number)
          end

          [ row_number, validate_row(names, cells, row_number) ]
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
        names = Array(header).map { |cell| cell.nil? ? "" : cell.to_s }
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
        else normalize_text(column, text, row_number)
        end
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

      def normalize_text(column, text, row_number)
        if @mapping.code_column?(column.name) && !text.match?(CODE_CELL)
          raise reject(
            "#{@extract}: column #{column.name} row #{row_number} is not a code",
            column: column.name, row: row_number
          )
        end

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

      def condition_identity(spec, values)
        [ key_values(encounter_spec, values), system_uri_for(spec, values), values.fetch(spec.code) ]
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
