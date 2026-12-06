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
    # malformed CSV, or zero bytes). This is not an empty population.
    class ExtractUnreadableError < ExtractFailure; end

    # One CSV report extract plus the ReportMapping that turns each data row
    # into FHIR resources, for a SourceDescriptor on the +:report_extract+
    # channel.
    #
    # The whole file is validated — header, then every data row — before any
    # resource is yielded. A bad column or cell raises ExtractRejectedError
    # naming the extract basename, the column, and "row N" (data rows are
    # 1-based; the header is not a row). An unreadable file raises
    # ExtractUnreadableError ("could not read <basename>"), never a silent
    # empty set. Messages may include the offending cell for a date or code
    # column. They never echo a whole row, and they never include a patient
    # id cell.
    class TabularFeed
      LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
      ACT_CODE_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
      CONDITION_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/condition-category"
      PATIENT_ID_PATTERN = /\A[A-Za-z0-9\-.]{1,64}\z/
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

        validated_rows.each do |row_number, values|
          build_resources(row_number, values).each { |resource| yield resource }
        end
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

      def validated_rows
        table = parse_csv(read_text)
        names = validate_header(table.first)
        data = table.drop(1)
        if data.empty?
          raise reject("#{@extract}: no data rows")
        end

        data.map.with_index(1) do |cells, row_number|
          [ row_number, validate_row(names, cells, row_number) ]
        end
      end

      # SystemCallError is the Errno::* family (missing file, directory, permissions).
      # ArgumentError and EncodingError here are invalid bytes, not bad dates.
      def read_text
        raw = File.binread(@path)
        raise unreadable if raw.empty?

        text = raw.force_encoding(Encoding::UTF_8)
        raise unreadable unless text.valid_encoding?

        text.delete_prefix(BOM)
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

      def validate_header(header)
        names = Array(header).map { |cell| cell.nil? ? "" : cell.to_s }
        duplicates = names.tally.select { |_name, count| count > 1 }.keys
        unless duplicates.empty?
          raise reject("#{@extract}: column #{duplicates.first} is duplicated", column: duplicates.first)
        end

        missing = @mapping.columns - names
        unless missing.empty?
          raise reject("#{@extract}: column #{missing.first} is missing", column: missing.first)
        end

        extra = names - @mapping.columns
        unless extra.empty?
          raise reject("#{@extract}: column #{extra.first} is not in the mapping", column: extra.first)
        end

        names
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
        if text.strip.empty?
          raise reject("#{@extract}: column #{name} row #{row_number} is blank", column: name, row: row_number)
        end

        column = @mapping.column(name)
        case column.type
        when "date" then normalize_date(column, text, row_number)
        else normalize_text(column, text, row_number)
        end
      end

      def normalize_date(column, text, row_number)
        parsed = strict_date(text, column.format)
        if parsed.nil?
          raise reject(
            "#{@extract}: column #{column.name} row #{row_number} is not a #{column.format} date (#{text.inspect})",
            column: column.name, row: row_number
          )
        end

        parsed.strftime("%Y-%m-%d")
      end

      def strict_date(text, format)
        date = Date.strptime(text, format)
        return nil unless date.strftime(format) == text

        date
      rescue Date::Error, ArgumentError
        nil
      end

      def normalize_text(column, text, row_number)
        if @mapping.patient_column?(column.name) && !text.match?(PATIENT_ID_PATTERN)
          raise reject(
            "#{@extract}: column #{column.name} row #{row_number} is not a FHIR id",
            column: column.name, row: row_number
          )
        end

        if column.codes && !column.codes.key?(text)
          raise reject(
            "#{@extract}: column #{column.name} row #{row_number} is not a declared code (#{text.inspect})",
            column: column.name, row: row_number
          )
        end

        text
      end

      def build_resources(row_number, values)
        @mapping.resources.map { |spec| build_resource(spec, row_number, values) }
      end

      def build_resource(spec, row_number, values)
        case spec.kind
        when "encounter" then build_encounter(spec, row_number, values)
        when "encounter_diagnosis" then build_diagnosis(spec, row_number, values)
        else
          raise InvalidMappingError, "unknown resource kind #{spec.kind.inspect}"
        end
      end

      def build_encounter(spec, row_number, values)
        {
          "resourceType" => "Encounter",
          "id" => resource_id(spec.kind, row_number),
          "status" => spec.status,
          "class" => { "system" => ACT_CODE_SYSTEM, "code" => spec.class_code },
          "subject" => { "reference" => "Patient/#{values.fetch(spec.patient)}" },
          "period" => { "start" => values.fetch(spec.date) },
          "meta" => meta(row_number)
        }
      end

      def build_diagnosis(spec, row_number, values)
        system_value = values.fetch(spec.system)
        system_uri = @mapping.column(spec.system).codes.fetch(system_value)
        resource = {
          "resourceType" => "Condition",
          "id" => resource_id(spec.kind, row_number),
          "category" => [
            { "coding" => [ { "system" => CONDITION_CATEGORY_SYSTEM, "code" => "encounter-diagnosis" } ] }
          ],
          "code" => { "coding" => [ { "system" => system_uri, "code" => values.fetch(spec.code) } ] },
          "subject" => { "reference" => "Patient/#{values.fetch(spec.patient)}" },
          "recordedDate" => values.fetch(spec.date),
          "meta" => meta(row_number)
        }
        encounter_id = declared_encounter_id(row_number)
        if encounter_id
          resource["encounter"] = { "reference" => "Encounter/#{encounter_id}" }
        end
        resource
      end

      def declared_encounter_id(row_number)
        return nil unless @mapping.resources.any? { |spec| spec.kind == "encounter" }

        resource_id("encounter", row_number)
      end

      def resource_id(kind, row_number)
        parts = [ @source.id, @mapping.name, @mapping.version, kind, row_number.to_s ]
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
    end
  end
end
