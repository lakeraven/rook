# frozen_string_literal: true

require "yaml"

module Rook
  module Ingest
    # A mapping file is not a usable report mapping (missing name/version,
    # unknown column type, undeclared column reference, unsupported resource
    # kind, or a system column with no codes map).
    class InvalidMappingError < StandardError; end

    # A declared, versioned YAML mapping from a tabular report extract to FHIR
    # resources. The file names every column the extract must carry and the
    # resources each data row becomes. Column names are not interpreted here;
    # resource entries say which columns they read.
    #
    # Loaded with Psych +YAML.safe_load+ (no permitted classes, aliases off).
    # +version+ is a string — a bare YAML integer is rejected — so a mapping
    # change is a deliberate, quoted revision.
    class ReportMapping
      KINDS = %w[encounter encounter_diagnosis].freeze
      COLUMN_TYPES = %w[text date].freeze

      Column = Data.define(:name, :type, :format, :codes)
      Resource = Data.define(:kind, :patient, :date, :status, :class_code, :code, :system)

      attr_reader :name, :version, :resources

      def self.load(path)
        new(YAML.safe_load(File.read(path), permitted_classes: [], aliases: false))
      end

      def initialize(data)
        raise InvalidMappingError, "mapping must be a hash" unless data.is_a?(Hash)

        @name = require_string(data, "name")
        @version = require_string(data, "version")
        @columns = parse_columns(data["columns"])
        @by_name = @columns.to_h { |column| [ column.name, column ] }
        @names = @columns.map(&:name).freeze
        @resources = parse_resources(data["resources"]).freeze
        @patient_columns = @resources.map(&:patient).freeze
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

      private

      def require_string(data, key)
        value = data[key]
        unless value.is_a?(String) && !value.strip.empty?
          raise InvalidMappingError, "#{key} must be a non-empty string"
        end

        value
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

      def normalize_codes(name, codes)
        valid = codes.is_a?(Hash) && !codes.empty? && codes.all? do |key, value|
          key.is_a?(String) && !key.empty? && value.is_a?(String) && !value.empty?
        end
        unless valid
          raise InvalidMappingError, "column #{name} codes must map non-empty strings to non-empty strings"
        end

        codes.dup.freeze
      end

      def parse_resources(raw)
        unless raw.is_a?(Array) && !raw.empty?
          raise InvalidMappingError, "resources must be a non-empty list"
        end

        seen = {}
        raw.map do |entry|
          resource = parse_resource(entry)
          if seen[resource.kind]
            raise InvalidMappingError, "duplicate resource kind #{resource.kind}"
          end

          seen[resource.kind] = true
          resource
        end
      end

      def parse_resource(entry)
        unless entry.is_a?(Hash)
          raise InvalidMappingError, "resource must be a mapping"
        end

        kind = entry["kind"]
        unless KINDS.include?(kind)
          raise InvalidMappingError, "unknown resource kind #{kind.inspect}"
        end

        case kind
        when "encounter" then parse_encounter(entry)
        when "encounter_diagnosis" then parse_diagnosis(entry)
        end
      end

      def parse_encounter(entry)
        Resource.new(
          kind: "encounter",
          patient: patient_ref(entry),
          date: date_ref(entry),
          status: literal(entry, "status"),
          class_code: literal(entry, "class"),
          code: nil,
          system: nil
        )
      end

      def parse_diagnosis(entry)
        Resource.new(
          kind: "encounter_diagnosis",
          patient: patient_ref(entry),
          date: date_ref(entry),
          status: nil,
          class_code: nil,
          code: text_ref(entry, "code"),
          system: system_ref(entry)
        )
      end

      def patient_ref(entry)
        name = column_name(entry, "patient")
        column = declared_column(name, "patient")
        unless column.type == "text"
          raise InvalidMappingError, "patient column #{name} must be type text"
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
