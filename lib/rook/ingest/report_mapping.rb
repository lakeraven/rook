# frozen_string_literal: true

require "yaml"

module Rook
  module Ingest
    # A mapping file is not a usable report mapping (missing name/version,
    # unknown column type, undeclared column reference, unsupported resource
    # kind, a system column with no codes map, or a visit key that does not
    # cover the encounter's patient and date).
    class InvalidMappingError < StandardError; end

    # A declared, versioned YAML mapping from a tabular report extract to FHIR
    # resources. The file names every column the extract must carry and the
    # resources each data row becomes. Column names are not interpreted here;
    # resource entries say which columns they read.
    #
    # Loaded with Psych +YAML.safe_load+ (no permitted classes, aliases off).
    # +load+ rescues +SystemCallError+ (the +Errno+ family), +Psych::Exception+,
    # and +EncodingError+ into +InvalidMappingError+ naming the file basename.
    # +name+ and +version+ are non-empty strings with no leading or trailing
    # whitespace, and they are frozen. A bare YAML integer version is rejected.
    class ReportMapping
      KINDS = %w[encounter encounter_diagnosis].freeze
      COLUMN_TYPES = %w[text date].freeze
      TOP_LEVEL_KEYS = %w[name version columns resources].freeze
      COLUMN_KEYS = %w[name type format codes].freeze
      ENCOUNTER_KEYS = %w[kind patient date key status class].freeze
      DIAGNOSIS_KEYS = %w[kind patient date code system].freeze
      DATE_DIRECTIVES = %w[%Y %m %d].freeze
      # R4 Encounter.status.
      ENCOUNTER_STATUSES = %w[
        planned arrived triaged in-progress onleave finished
        cancelled entered-in-error unknown
      ].freeze
      # v3-ActCode encounter class values. Case-sensitive.
      ENCOUNTER_CLASSES = %w[AMB EMER FLD HH IMP ACUTE NONAC OBSENC PRENC SS VR].freeze
      CODE_URI_PREFIXES = %w[http:// https:// urn:].freeze
      EDGE_WHITESPACE = /\A[[:space:]]|[[:space:]]\z/

      Column = Data.define(:name, :type, :format, :codes)
      Resource = Data.define(:kind, :patient, :date, :key, :status, :class_code, :code, :system)

      attr_reader :name, :version, :resources

      def self.load(path)
        basename = File.basename(path.to_s)
        text = File.read(path)
        unless text.valid_encoding?
          raise InvalidMappingError, "#{basename}: invalid encoding"
        end

        new(YAML.safe_load(text, permitted_classes: [], aliases: false))
      rescue SystemCallError, Psych::Exception, EncodingError => error
        raise InvalidMappingError, "#{basename}: #{error.message}"
      end

      def initialize(data)
        raise InvalidMappingError, "mapping must be a hash" unless data.is_a?(Hash)

        require_known_keys(data, TOP_LEVEL_KEYS, "mapping")
        @name = require_string(data, "name")
        @version = require_string(data, "version")
        @columns = parse_columns(data["columns"])
        @by_name = @columns.to_h { |column| [ column.name, column ] }
        @names = @columns.map(&:name).freeze
        @resources = parse_resources(data["resources"]).freeze
        @patient_columns = @resources.map(&:patient).freeze
        @code_columns = @resources.filter_map(&:code).freeze
      end

      def columns
        @names
      end

      def column_type(name)
        column(name).type
      end

      def column(name)
        @by_name.fetch(name) { raise ArgumentError, "unknown column #{name.inspect}" }
      end

      def patient_column?(name)
        @patient_columns.include?(name)
      end

      def code_column?(name)
        @code_columns.include?(name)
      end

      private

      def require_known_keys(entry, allowed, what)
        unknown = entry.keys - allowed
        return if unknown.empty?

        raise InvalidMappingError, "unknown #{what} key #{unknown.first.inspect}"
      end

      def require_string(data, key)
        value = data[key]
        unless value.is_a?(String) && !value.empty?
          raise InvalidMappingError, "#{key} must be a non-empty string"
        end
        if value.match?(EDGE_WHITESPACE)
          raise InvalidMappingError, "#{key} must not have leading or trailing whitespace"
        end

        value.dup.freeze
      end

      def parse_columns(raw)
        unless raw.is_a?(Array) && !raw.empty?
          raise InvalidMappingError, "columns must be a non-empty list"
        end

        seen = {}
        raw.map do |entry|
          column = parse_column(entry)
          if seen[column.name]
            raise InvalidMappingError, "duplicate column #{column.name}"
          end

          seen[column.name] = true
          column
        end
      end

      def parse_column(entry)
        unless entry.is_a?(Hash)
          raise InvalidMappingError, "column must be a mapping"
        end

        require_known_keys(entry, COLUMN_KEYS, "column")
        name = entry["name"]
        type = entry["type"]
        unless name.is_a?(String) && !name.empty?
          raise InvalidMappingError, "column name must be a non-empty string"
        end
        unless COLUMN_TYPES.include?(type)
          raise InvalidMappingError, "unknown column type #{type.inspect}"
        end

        format = entry["format"]
        codes = entry["codes"]
        if type == "date"
          unless format.is_a?(String) && !format.empty?
            raise InvalidMappingError, "date column #{name} needs a format"
          end

          validate_date_format(name, format)
          if codes
            raise InvalidMappingError, "date column #{name} cannot declare codes"
          end
        else
          if format
            raise InvalidMappingError, "text column #{name} cannot declare a format"
          end

          codes = normalize_codes(name, codes) unless codes.nil?
        end

        Column.new(name: name, type: type, format: format, codes: codes)
      end

      # Exactly one +%Y+, one +%m+, and one +%d+. Every other character is a
      # literal and is not +%+. Other directives and time parts are rejected.
      def validate_date_format(name, format)
        counts = Hash.new(0)
        format.scan(/%.|[^%]+|%/).each do |token|
          if DATE_DIRECTIVES.include?(token)
            counts[token] += 1
          elsif token.start_with?("%")
            raise InvalidMappingError, "date column #{name} format #{format.inspect} is not a calendar date"
          end
        end
        return if DATE_DIRECTIVES.all? { |directive| counts[directive] == 1 }

        raise InvalidMappingError, "date column #{name} format must contain exactly one %Y, %m, and %d"
      end

      def normalize_codes(name, codes)
        valid = codes.is_a?(Hash) && !codes.empty? && codes.all? do |key, value|
          key.is_a?(String) && !key.empty? && value.is_a?(String) && !value.empty?
        end
        unless valid
          raise InvalidMappingError, "column #{name} codes must map non-empty strings to non-empty strings"
        end

        codes.each_value do |uri|
          next if CODE_URI_PREFIXES.any? { |prefix| uri.start_with?(prefix) }

          raise InvalidMappingError, "column #{name} codes value #{uri.inspect} must be an absolute URI"
        end

        codes.dup.freeze
      end

      def parse_resources(raw)
        unless raw.is_a?(Array) && !raw.empty?
          raise InvalidMappingError, "resources must be a non-empty list"
        end

        seen = {}
        resources = raw.map do |entry|
          resource = parse_resource(entry)
          if seen[resource.kind]
            raise InvalidMappingError, "duplicate resource kind #{resource.kind}"
          end

          seen[resource.kind] = true
          resource
        end

        if seen["encounter_diagnosis"] && !seen["encounter"]
          raise InvalidMappingError, "encounter_diagnosis requires an encounter entry"
        end

        resources
      end

      def parse_resource(entry)
        unless entry.is_a?(Hash)
          raise InvalidMappingError, "resource must be a mapping"
        end

        kind = entry["kind"]
        unless KINDS.include?(kind)
          raise InvalidMappingError, "unknown resource kind #{kind.inspect}"
        end

        allowed = kind == "encounter" ? ENCOUNTER_KEYS : DIAGNOSIS_KEYS
        require_known_keys(entry, allowed, "resource")

        case kind
        when "encounter" then parse_encounter(entry)
        when "encounter_diagnosis" then parse_diagnosis(entry)
        end
      end

      def parse_encounter(entry)
        patient = patient_ref(entry)
        date = date_ref(entry)
        Resource.new(
          kind: "encounter",
          patient: patient,
          date: date,
          key: parse_key(entry, patient, date),
          status: encounter_status(entry),
          class_code: encounter_class(entry),
          code: nil,
          system: nil
        )
      end

      def parse_diagnosis(entry)
        Resource.new(
          kind: "encounter_diagnosis",
          patient: patient_ref(entry),
          date: date_ref(entry),
          key: nil,
          status: nil,
          class_code: nil,
          code: text_ref(entry, "code"),
          system: system_ref(entry)
        )
      end

      def parse_key(entry, patient, date)
        key = entry["key"]
        unless key.is_a?(Array) && !key.empty? && key.all? { |name| name.is_a?(String) && !name.empty? }
          raise InvalidMappingError, "encounter key must be a non-empty list of columns"
        end
        if key.uniq.size != key.size
          raise InvalidMappingError, "encounter key lists a column more than once"
        end

        key.each { |name| declared_column(name, "key") }
        unless key.include?(patient) && key.include?(date)
          raise InvalidMappingError, "encounter key must include the patient and date columns"
        end

        key.freeze
      end

      def encounter_status(entry)
        value = literal(entry, "status")
        unless ENCOUNTER_STATUSES.include?(value)
          raise InvalidMappingError, "encounter status #{value.inspect} is not an Encounter.status code"
        end

        value
      end

      def encounter_class(entry)
        value = literal(entry, "class")
        unless ENCOUNTER_CLASSES.include?(value)
          raise InvalidMappingError, "encounter class #{value.inspect} is not an encounter class code"
        end

        value
      end

      def patient_ref(entry)
        name = column_name(entry, "patient")
        column = declared_column(name, "patient")
        unless column.type == "text"
          raise InvalidMappingError, "patient column #{name} must be type text"
        end
        if column.codes
          raise InvalidMappingError, "patient column #{name} cannot declare codes"
        end

        name
      end

      def date_ref(entry)
        name = column_name(entry, "date")
        column = declared_column(name, "date")
        unless column.type == "date"
          raise InvalidMappingError, "date column #{name} must be type date"
        end

        name
      end

      def text_ref(entry, key)
        name = column_name(entry, key)
        column = declared_column(name, key)
        unless column.type == "text"
          raise InvalidMappingError, "#{key} column #{name} must be type text"
        end

        name
      end

      def system_ref(entry)
        name = column_name(entry, "system")
        column = declared_column(name, "system")
        unless column.type == "text" && column.codes.is_a?(Hash) && !column.codes.empty?
          raise InvalidMappingError, "system column #{name} must be a text column with a codes map"
        end

        name
      end

      def column_name(entry, key)
        value = entry[key]
        unless value.is_a?(String) && !value.empty?
          raise InvalidMappingError, "#{entry["kind"]} #{key} must name a column"
        end

        value
      end

      def declared_column(name, role)
        @by_name.fetch(name) do
          raise InvalidMappingError, "#{role} references undeclared column #{name}"
        end
      end

      def literal(entry, key)
        value = entry[key]
        unless value.is_a?(String) && !value.strip.empty?
          raise InvalidMappingError, "#{entry["kind"]} requires #{key}"
        end

        value
      end
    end
  end
end
