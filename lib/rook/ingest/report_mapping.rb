# frozen_string_literal: true

require "date"
require "yaml"
require_relative "supplemental_vocabulary"
require "rook/source_coverage"

module Rook
  module Ingest
    # A mapping file is not a usable report mapping (missing name/version,
    # unknown column type, undeclared column reference, unsupported resource
    # kind, a system column with no codes map, a visit key that does not
    # cover the encounter's patient and date, an encounter status other than
    # finished or in-progress, an encounter_diagnosis that does not share
    # that encounter's patient and date columns, a decimal column that
    # declares format or codes (a present key is enough, even when false),
    # a lab or procedure system whose codes are not all that kind's required
    # URI, a lab value column that is not decimal, a lab unit column that is
    # not plain text or that names the patient, date, code, system, or value
    # column, or an encounter key column that is not text or date; with a
    # blood_pressure entry, a missing encounter, an encounter class other than
    # AMB, VR, IMP, SS or OBSENC, or a systolic, diastolic or unit column that
    # another entry also names; with a registration entry, any other entry, two
    # of its keys naming one column, a column that is not text, codes on its
    # identifier system, identifier or beneficiary class column, or an
    # eligibility column without codes or with a codes value other than
    # SupplementalJoin::ELIGIBILITY_SYSTEM).
    class InvalidMappingError < StandardError; end

    # A declared, versioned YAML mapping from a tabular report extract to FHIR
    # resources. The file names every column the extract must carry and the
    # resources each data row becomes. Column names are not interpreted here;
    # resource entries say which columns they read. Column types are +text+,
    # +date+, and +decimal+. A decimal column has neither a +format+ key nor
    # a +codes+ key; a present key is rejected even when the value is false.
    # An encounter key names only +text+ and +date+ columns. Kinds are
    # +encounter+, +encounter_diagnosis+, +lab+,
    # +procedure+, and +blood_pressure+. A lab reads +value+ and +unit+; other kinds leave those
    # nil. A blood_pressure reads +systolic+, +diastolic+ and +unit+ and
    # shares the encounter entry's patient and date columns. A mapping may mix kinds and still has one entry per kind.
    # +supplied_elements+ is the data elements its kinds declare in
    # SUPPLIED_ELEMENTS (rook#158); a kind with no entry supplies nothing.
    #
    # +registration+ (rook#157) is the supplemental registration layout. It
    # reads +identifier_system+, +identifier+, +beneficiary_class+ and
    # +eligibility+, four distinct +text+ columns; only the eligibility column
    # declares codes, and every one maps to SupplementalJoin::ELIGIBILITY_SYSTEM.
    # A registration entry is the mapping's only entry, so +registration?+
    # tells a supplemental layout from a report-extract mapping. It names no
    # patient column: its rows join to Patients by identifier, not by id.
    #
    # +load+ reads bytes (+File.binread+), forces UTF-8, and rejects invalid
    # UTF-8 regardless of +Encoding.default_external+. Psych loads that text
    # with +YAML.safe_load+ (no permitted classes, aliases off). +load+
    # rescues +SystemCallError+ (the +Errno+ family), +Psych::Exception+,
    # +EncodingError+, and +InvalidMappingError+ raised while building into
    # +InvalidMappingError+ naming the file basename.
    # An optional top-level +sheet+ names the workbook sheet an .xlsx extract
    # is read from (default: the first sheet); it follows the +name+ rules and
    # is at most 31 characters. A CSV load ignores it.
    # +name+ and +version+ are non-empty strings with no leading or trailing
    # whitespace, and they are frozen. +name+, +version+, column names, and
    # codes keys also reject +\p{C}+, and +name+ also rejects U+2028 and
    # U+2029. A bare YAML integer version is rejected.
    # Resource-entry strings and arrays are dup'd and frozen. The caller's
    # objects are not frozen and are not aliased.
    #
    # Three optional top-level keys serve a FolderSource (rook#288).
    # +load_mode+ is +append+ or +replace+ (+reference+ is rejected as not
    # supported) and +file_pattern+ is the basename its files carry; the two
    # come together or not at all. A pattern holds exactly one +{period}+ and
    # no other brace, ends in +.csv+ or +.xlsx+ (any case), and has no path
    # separator, no +..+, no leading dot, no glob character (+*?[]+), no edge
    # whitespace, no +\p{C}+ and no U+2028 or U+2029. +period_for+ matches a
    # basename against it exactly and case-sensitively by literal prefix and
    # suffix, with +{period}+ standing for a valid ISO +YYYY-MM-DD+ date, and
    # returns that Date or nil (always nil without a pattern, and for a
    # basename that is invalid or in an encoding incompatible with the
    # pattern's; it never raises). +preamble_rows+ (an Integer
    # 0..100, default 0) is how many raw rows before the header row an
    # extract's reader skips; it needs no other key.
    class ReportMapping
      KINDS = %w[encounter encounter_diagnosis lab procedure blood_pressure registration].freeze
      COLUMN_TYPES = %w[text date decimal].freeze
      TOP_LEVEL_KEYS = %w[name version columns resources sheet load_mode file_pattern preamble_rows].freeze
      LOAD_MODES = %w[append replace].freeze
      UNSUPPORTED_LOAD_MODES = %w[reference].freeze
      PERIOD_PLACEHOLDER = "{period}"
      FILE_PATTERN_EXTENSIONS = %w[.csv .xlsx].freeze
      FILE_PATTERN_FORBIDDEN = %w[/ \\ * ? [ ] { }].freeze
      PREAMBLE_ROWS_MAX = 100
      ISO_DATE = /\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/
      # Excel caps a sheet name at 31 characters.
      SHEET_NAME_MAX = 31
      COLUMN_KEYS = %w[name type format codes].freeze
      ENCOUNTER_KEYS = %w[kind patient date key status class].freeze
      DIAGNOSIS_KEYS = %w[kind patient date code system].freeze
      LAB_KEYS = %w[kind patient date code system value unit].freeze
      PROCEDURE_KEYS = %w[kind patient date code system].freeze
      BLOOD_PRESSURE_KEYS = %w[kind patient date systolic diastolic unit].freeze
      REGISTRATION_KEYS = %w[kind identifier_system identifier beneficiary_class eligibility].freeze
      RESOURCE_KEYS = {
        "encounter" => ENCOUNTER_KEYS,
        "encounter_diagnosis" => DIAGNOSIS_KEYS,
        "lab" => LAB_KEYS,
        "procedure" => PROCEDURE_KEYS,
        "blood_pressure" => BLOOD_PRESSURE_KEYS,
        "registration" => REGISTRATION_KEYS
      }.freeze
      # The canonical data elements (Rook::SourceCoverage::ELEMENTS) each
      # resource kind supplies (rook#158). A kind with no entry supplies
      # nothing. A report extract never supplies registration elements.
      SUPPLIED_ELEMENTS = {
        "encounter" => [ "encounters" ].freeze,
        "encounter_diagnosis" => [ "diagnoses" ].freeze,
        "lab" => [ "lab-results" ].freeze,
        "procedure" => [ "procedures" ].freeze,
        "blood_pressure" => [ "vital-signs" ].freeze
      }.freeze
      # Every codes value on a lab or procedure system column must be this URI.
      LAB_SYSTEM_URI = "http://loinc.org"
      PROCEDURE_SYSTEM_URI = "http://www.ama-assn.org/go/cpt"
      DATE_DIRECTIVES = %w[%Y %m %d].freeze
      # Status literals a report mapping may assert for an encounter.
      ENCOUNTER_STATUSES = %w[finished in-progress].freeze
      # v3-ActCode encounter class values. Case-sensitive.
      ENCOUNTER_CLASSES = %w[AMB EMER FLD HH IMP ACUTE NONAC OBSENC PRENC SS VR].freeze
      # Encounter classes a blood_pressure mapping may carry: the engine judges
      # a reading by its visit's class for IMP, SS and OBSENC, and the
      # ambulatory classes are the visits it counts.
      BLOOD_PRESSURE_ENCOUNTER_CLASSES = %w[AMB VR IMP SS OBSENC].freeze
      CODE_URI_PREFIXES = %w[http:// https:// urn:].freeze
      EDGE_WHITESPACE = /\A[[:space:]]|[[:space:]]\z/
      # Unicode Other: control, format, surrogate, private use, unassigned.
      OTHER_CHAR = /\p{C}/
      LINE_SEPARATOR = /[\u2028\u2029]/

      Column = Data.define(:name, :type, :format, :codes)
      # The registration columns default to nil, so the other kinds need not
      # name them.
      Resource = Data.define(
        :kind, :patient, :date, :key, :status, :class_code, :code, :system, :value, :unit,
        :systolic, :diastolic, :identifier_system, :identifier, :beneficiary_class, :eligibility
      ) do
        def initialize(identifier_system: nil, identifier: nil, beneficiary_class: nil, eligibility: nil, **rest)
          super
        end
      end

      attr_reader :name, :version, :resources, :sheet, :load_mode, :file_pattern, :preamble_rows

      def self.load(path)
        basename = File.basename(path.to_s)
        text = File.binread(path).force_encoding(Encoding::UTF_8)
        unless text.valid_encoding?
          raise InvalidMappingError, "#{basename}: invalid encoding"
        end

        begin
          new(YAML.safe_load(text, permitted_classes: [], aliases: false))
        rescue InvalidMappingError => error
          raise InvalidMappingError, "#{basename}: #{error.message}"
        end
      rescue SystemCallError, Psych::Exception, EncodingError => error
        raise InvalidMappingError, "#{basename}: #{error.message}"
      end

      def initialize(data)
        raise InvalidMappingError, "mapping must be a hash" unless data.is_a?(Hash)

        require_known_keys(data, TOP_LEVEL_KEYS, "mapping")
        @name = reject_separators(require_string(data, "name"), "name")
        @version = require_string(data, "version")
        @sheet = parse_sheet(data)
        @load_mode, @file_pattern = parse_folder_keys(data)
        @preamble_rows = parse_preamble_rows(data)
        @columns = parse_columns(data["columns"]).freeze
        @by_name = @columns.to_h { |column| [ column.name, column ] }
        @names = @columns.map(&:name).freeze
        @resources = parse_resources(data["resources"]).freeze
        @patient_columns = @resources.filter_map(&:patient).freeze
        @code_columns = @resources.filter_map(&:code).freeze
        @unit_columns = @resources.filter_map(&:unit).freeze
      end

      def columns
        @names
      end

      # The data elements this mapping's resource kinds supply, per
      # SUPPLIED_ELEMENTS, in Rook::SourceCoverage::ELEMENTS order.
      def supplied_elements
        Rook::SourceCoverage.ordered(@resources.flat_map { |resource| SUPPLIED_ELEMENTS.fetch(resource.kind, []) })
      end

      def column_type(name)
        column(name).type
      end

      def column(name)
        @by_name.fetch(name) { raise ArgumentError, "unknown column #{name.inspect}" }
      end

      # True when the mapping is the supplemental registration layout.
      def registration?
        @resources.any? { |resource| resource.kind == "registration" }
      end

      # The registration entry, or nil.
      def registration
        @resources.find { |resource| resource.kind == "registration" }
      end

      def patient_column?(name)
        @patient_columns.include?(name)
      end

      def code_column?(name)
        @code_columns.include?(name)
      end

      # A lab or blood_pressure +unit+ column. Its cells follow the same
      # visible-ASCII rule as a code column.
      def unit_column?(name)
        @unit_columns.include?(name)
      end

      # The period date +basename+ carries under +file_pattern+, or nil when
      # there is no pattern or the basename does not match it exactly. A
      # basename in an encoding incompatible with the pattern's matches
      # nothing.
      def period_for(basename)
        return nil unless @file_pattern && basename.is_a?(String) && basename.valid_encoding?
        return nil unless Encoding.compatible?(basename, @file_pattern)

        prefix, suffix = @file_pattern.split(PERIOD_PLACEHOLDER, -1)
        return nil unless basename.length == prefix.length + 10 + suffix.length
        return nil unless basename.start_with?(prefix) && basename.end_with?(suffix)

        iso_date(basename[prefix.length, 10])
      end

      private

      def iso_date(text)
        return nil unless text.match?(ISO_DATE)

        year, month, day = text.split("-").map { |part| Integer(part, 10) }
        Date.valid_date?(year, month, day) ? Date.new(year, month, day) : nil
      end

      # Optional, but +load_mode+ and +file_pattern+ come as a pair.
      def parse_folder_keys(data)
        has_mode = data.key?("load_mode")
        has_pattern = data.key?("file_pattern")
        return [ nil, nil ] unless has_mode || has_pattern
        raise InvalidMappingError, "load_mode requires file_pattern" unless has_pattern
        raise InvalidMappingError, "file_pattern requires load_mode" unless has_mode

        [ parse_load_mode(data["load_mode"]), parse_file_pattern(data["file_pattern"]) ]
      end

      def parse_load_mode(mode)
        if UNSUPPORTED_LOAD_MODES.include?(mode)
          raise InvalidMappingError, "load_mode #{mode} is not supported"
        end
        unless LOAD_MODES.include?(mode)
          raise InvalidMappingError, "load_mode must be one of #{LOAD_MODES.join(' ')}"
        end

        mode.dup.freeze
      end

      def parse_file_pattern(pattern)
        pattern = reject_separators(freeze_token(pattern, "file_pattern", invisible: true), "file_pattern")
        unless pattern.scan(PERIOD_PLACEHOLDER).size == 1
          raise InvalidMappingError, "file_pattern must contain #{PERIOD_PLACEHOLDER} exactly once"
        end
        literal = pattern.sub(PERIOD_PLACEHOLDER, "")
        if FILE_PATTERN_FORBIDDEN.any? { |char| literal.include?(char) }
          raise InvalidMappingError, "file_pattern must be a basename with no glob character or other brace"
        end
        if pattern.include?("..") || pattern.start_with?(".")
          raise InvalidMappingError, "file_pattern must not start with a dot or contain .."
        end
        unless FILE_PATTERN_EXTENSIONS.any? { |extension| pattern.downcase.end_with?(extension) }
          raise InvalidMappingError, "file_pattern must end in #{FILE_PATTERN_EXTENSIONS.join(' or ')}"
        end

        pattern
      end

      def parse_preamble_rows(data)
        return 0 unless data.key?("preamble_rows")

        count = data["preamble_rows"]
        unless count.is_a?(Integer) && count.between?(0, PREAMBLE_ROWS_MAX)
          raise InvalidMappingError, "preamble_rows must be an integer from 0 to #{PREAMBLE_ROWS_MAX}"
        end

        count
      end

      def require_known_keys(entry, allowed, what)
        unknown = entry.keys - allowed
        return if unknown.empty?

        raise InvalidMappingError, "unknown #{what} key #{unknown.first.inspect}"
      end

      # Optional. The workbook sheet an .xlsx extract is read from; a present
      # key must be valid, so a null is rejected.
      def parse_sheet(data)
        return nil unless data.key?("sheet")

        name = freeze_token(data["sheet"], "sheet", invisible: true)
        raise InvalidMappingError, "sheet must be at most #{SHEET_NAME_MAX} characters" if name.length > SHEET_NAME_MAX

        name
      end

      def require_string(data, key)
        freeze_token(data[key], key, invisible: true)
      end

      # +invisible+ rejects +\p{C}+ (control, format, private use, unassigned,
      # surrogate). Used for the mapping name and version, column names, and
      # codes keys.
      def freeze_token(value, what, invisible: false)
        unless value.is_a?(String) && !value.empty?
          raise InvalidMappingError, "#{what} must be a non-empty string"
        end
        if value.match?(EDGE_WHITESPACE)
          raise InvalidMappingError, "#{what} must not have leading or trailing whitespace"
        end
        if invisible && value.match?(OTHER_CHAR)
          raise InvalidMappingError, "#{what} must not contain an invisible character"
        end

        value.dup.freeze
      end

      # U+2028 and U+2029 are not +\p{C}+ but still break a line; the mapping
      # name and file_pattern reject them.
      def reject_separators(value, what)
        if value.match?(LINE_SEPARATOR)
          raise InvalidMappingError, "#{what} must not contain a line or paragraph separator"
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

        require_known_keys(entry, COLUMN_KEYS, "column")
        name = freeze_token(entry["name"], "column name", invisible: true)
        type = entry["type"]
        unless COLUMN_TYPES.include?(type)
          raise InvalidMappingError, "unknown column type #{type.inspect}"
        end

        format = entry["format"]
        codes = entry["codes"]
        case type
        when "date"
          unless format.is_a?(String) && !format.empty?
            raise InvalidMappingError, "date column #{name} needs a format"
          end

          validate_date_format(name, format)
          if codes
            raise InvalidMappingError, "date column #{name} cannot declare codes"
          end
        when "decimal"
          reject_decimal_extras(name, entry)
          format = nil
          codes = nil
        else
          if format
            raise InvalidMappingError, "text column #{name} cannot declare a format"
          end

          codes = normalize_codes(name, codes) unless codes.nil?
        end

        Column.new(name: name, type: type.dup.freeze, format: format&.dup&.freeze, codes: codes)
      end

      # Presence is the declaration. +false+ and +nil+ still count: a decimal
      # column must not carry the key at all.
      def reject_decimal_extras(name, entry)
        if entry.key?("format")
          raise InvalidMappingError, "decimal column #{name} cannot declare a format"
        end
        return unless entry.key?("codes")

        raise InvalidMappingError, "decimal column #{name} cannot declare codes"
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
          nonempty_string?(key) && nonempty_string?(value)
        end
        unless valid
          raise InvalidMappingError, "column #{name} codes must map non-empty strings to non-empty strings"
        end

        codes.to_h do |key, uri|
          frozen_key = freeze_token(key, "column #{name} codes key", invisible: true)
          unless absolute_code_uri?(uri)
            raise InvalidMappingError, "column #{name} codes value must be an absolute URI"
          end

          [ frozen_key, uri.dup.freeze ]
        end.freeze
      end

      def nonempty_string?(value)
        value.is_a?(String) && !value.empty?
      end

      # +http://+, +https://+, or +urn:+, then at least one character, with no
      # whitespace and no +\p{C}+ anywhere in the value.
      def absolute_code_uri?(uri)
        prefix = CODE_URI_PREFIXES.find { |candidate| uri.start_with?(candidate) }
        return false unless prefix
        return false if uri.delete_prefix(prefix).empty?

        !uri.match?(/[[:space:]]/) && !uri.match?(OTHER_CHAR)
      end

      def parse_resources(raw)
        unless raw.is_a?(Array) && !raw.empty?
          raise InvalidMappingError, "resources must be a non-empty list"
        end

        @blood_pressure_columns = raw_blood_pressure_columns(raw)
        seen = {}
        resources = raw.map do |entry|
          resource = parse_resource(entry)
          if seen[resource.kind]
            raise InvalidMappingError, "duplicate resource kind #{resource.kind}"
          end

          seen[resource.kind] = true
          resource
        end

        if seen["registration"] && resources.size > 1
          raise InvalidMappingError, "registration must be the mapping's only resource entry"
        end
        if seen["encounter_diagnosis"] && !seen["encounter"]
          raise InvalidMappingError, "encounter_diagnosis requires an encounter entry"
        end
        bind_diagnosis_to_encounter(resources) if seen["encounter_diagnosis"]
        if seen["blood_pressure"]
          raise InvalidMappingError, "blood_pressure requires an encounter entry" unless seen["encounter"]

          bind_blood_pressure_to_encounter(resources)
        end

        resources
      end

      # The raw systolic, diastolic and unit names of a blood_pressure entry,
      # read before any entry is parsed so another entry's patient reference
      # can be checked against them whatever the entry order.
      def raw_blood_pressure_columns(raw)
        reading = raw.find { |entry| entry.is_a?(Hash) && entry["kind"] == "blood_pressure" }
        return [] unless reading

        # A reading whose own columns collide reports that first.
        own = %w[patient date systolic diastolic unit].map { |key| reading[key] }
        return [] unless own.uniq.size == own.size

        %w[systolic diastolic unit].filter_map { |key| reading[key] if reading[key].is_a?(String) }
      end

      def bind_diagnosis_to_encounter(resources)
        encounter = resources.find { |resource| resource.kind == "encounter" }
        diagnosis = resources.find { |resource| resource.kind == "encounter_diagnosis" }
        unless diagnosis.patient == encounter.patient
          raise InvalidMappingError, "encounter_diagnosis patient must match the encounter patient column"
        end
        unless diagnosis.date == encounter.date
          raise InvalidMappingError, "encounter_diagnosis date must match the encounter date column"
        end
        return unless [ diagnosis.patient, diagnosis.date, diagnosis.system ].include?(diagnosis.code)

        raise InvalidMappingError, "encounter_diagnosis code must differ from its patient, date, and system columns"
      end

      def bind_blood_pressure_to_encounter(resources)
        encounter = resources.find { |resource| resource.kind == "encounter" }
        reading = resources.find { |resource| resource.kind == "blood_pressure" }
        unless reading.patient == encounter.patient
          raise InvalidMappingError, "blood_pressure patient must match the encounter patient column"
        end
        unless reading.date == encounter.date
          raise InvalidMappingError, "blood_pressure date must match the encounter date column"
        end

        require_judgeable_encounter_class(encounter)
        require_exclusive_blood_pressure_columns(resources, reading)
      end

      # The engine excludes a reading by its visit's class for these classes
      # only, so any other class would let a reading through unjudged.
      def require_judgeable_encounter_class(encounter)
        return if BLOOD_PRESSURE_ENCOUNTER_CLASSES.include?(encounter.class_code)

        raise InvalidMappingError,
          "encounter class #{encounter.class_code} cannot carry blood_pressure; " \
          "the class must be one of #{BLOOD_PRESSURE_ENCOUNTER_CLASSES.join(' ')}"
      end

      # The systolic, diastolic and unit columns belong to the blood_pressure
      # entry. Patient and date stay shared with the encounter.
      def require_exclusive_blood_pressure_columns(resources, reading)
        owned = [ reading.systolic, reading.diastolic, reading.unit ]
        resources.each do |resource|
          next if resource.equal?(reading)

          named = [ resource.code, resource.system, resource.value, resource.unit, *resource.key ].compact
          clash = (named & owned).first
          next unless clash

          raise InvalidMappingError,
            "#{resource.kind} cannot name column #{clash}: it belongs to the blood_pressure entry"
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

        require_known_keys(entry, RESOURCE_KEYS.fetch(kind), "resource")

        case kind
        when "encounter" then parse_encounter(entry)
        when "encounter_diagnosis" then parse_diagnosis(entry)
        when "lab" then parse_lab(entry)
        when "procedure" then parse_procedure(entry)
        when "blood_pressure" then parse_blood_pressure(entry)
        when "registration" then parse_registration(entry)
        else raise InvalidMappingError, "unknown resource kind #{kind.inspect}"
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
          system: nil,
          value: nil,
          unit: nil,
          systolic: nil,
          diastolic: nil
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
          system: system_ref(entry),
          value: nil,
          unit: nil,
          systolic: nil,
          diastolic: nil
        )
      end

      def parse_lab(entry)
        names = column_names(entry, %w[patient date code system value unit])
        # Distinctness before type checks: a code that names the decimal
        # column must say the code column differs, not that it must be text.
        require_distinct_code(
          "lab",
          names.fetch("code"),
          names.values_at("patient", "date", "system", "value", "unit"),
          "patient, date, system, value, and unit"
        )
        # Still before the type checks, and after the code check above. A
        # unit that names the value column must say the columns differ.
        require_distinct_unit(
          names.fetch("unit"),
          names.values_at("patient", "date", "code", "system", "value")
        )
        Resource.new(
          kind: "lab",
          patient: patient_ref(entry),
          date: date_ref(entry),
          key: nil,
          status: nil,
          class_code: nil,
          code: text_ref(entry, "code"),
          system: system_uri_ref(entry, LAB_SYSTEM_URI),
          value: decimal_ref(entry, "value"),
          unit: plain_text_ref(entry, "unit"),
          systolic: nil,
          diastolic: nil
        )
      end

      def parse_procedure(entry)
        names = column_names(entry, %w[patient date code system])
        require_distinct_code(
          "procedure",
          names.fetch("code"),
          names.values_at("patient", "date", "system"),
          "patient, date, and system"
        )
        Resource.new(
          kind: "procedure",
          patient: patient_ref(entry),
          date: date_ref(entry),
          key: nil,
          status: nil,
          class_code: nil,
          code: text_ref(entry, "code"),
          system: system_uri_ref(entry, PROCEDURE_SYSTEM_URI),
          value: nil,
          unit: nil,
          systolic: nil,
          diastolic: nil
        )
      end

      def parse_blood_pressure(entry)
        names = column_names(entry, BLOOD_PRESSURE_KEYS - %w[kind])
        # Distinctness before type checks, so two keys naming one column say
        # the columns differ rather than naming a type.
        unless names.values.uniq.size == names.size
          raise InvalidMappingError, "blood_pressure patient, date, systolic, diastolic, and unit columns must differ"
        end

        Resource.new(
          kind: "blood_pressure",
          patient: patient_ref(entry),
          date: date_ref(entry),
          key: nil,
          status: nil,
          class_code: nil,
          code: nil,
          system: nil,
          value: nil,
          unit: plain_text_ref(entry, "unit"),
          systolic: decimal_ref(entry, "systolic"),
          diastolic: decimal_ref(entry, "diastolic")
        )
      end

      def parse_registration(entry)
        names = column_names(entry, REGISTRATION_KEYS - %w[kind])
        # Distinctness before type checks, as for blood_pressure.
        unless names.values.uniq.size == names.size
          raise InvalidMappingError,
            "registration identifier_system, identifier, beneficiary_class, and eligibility columns must differ"
        end

        Resource.new(
          kind: "registration",
          patient: nil,
          date: nil,
          key: nil,
          status: nil,
          class_code: nil,
          code: nil,
          system: nil,
          value: nil,
          unit: nil,
          systolic: nil,
          diastolic: nil,
          identifier_system: plain_text_ref(entry, "identifier_system"),
          identifier: plain_text_ref(entry, "identifier"),
          beneficiary_class: plain_text_ref(entry, "beneficiary_class"),
          eligibility: eligibility_ref(entry)
        )
      end

      # Text with a codes map whose every value is the eligibility system.
      def eligibility_ref(entry)
        name = column_name(entry, "eligibility")
        column = declared_column(name, "eligibility")
        unless column.type == "text" && column.codes.is_a?(Hash) && !column.codes.empty?
          raise InvalidMappingError, "eligibility column #{name} must be a text column with a codes map"
        end
        return name if column.codes.each_value.all? { |uri| uri == SupplementalJoin::ELIGIBILITY_SYSTEM }

        raise InvalidMappingError, "eligibility column #{name} codes must all be #{SupplementalJoin::ELIGIBILITY_SYSTEM}"
      end

      def column_names(entry, keys)
        keys.to_h { |key| [ key, column_name(entry, key) ] }
      end

      def require_distinct_code(kind, code, reserved, detail)
        return unless reserved.include?(code)

        raise InvalidMappingError, "#{kind} code must differ from its #{detail} columns"
      end

      def require_distinct_unit(unit, reserved)
        return unless reserved.include?(unit)

        raise InvalidMappingError, "lab unit must differ from its patient, date, code, system, and value columns"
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
        key.each do |name|
          type = @by_name.fetch(name).type
          next if type == "text" || type == "date"

          raise InvalidMappingError, "encounter key column #{name} must be text or date, not #{type}"
        end

        key.map { |name| name.dup.freeze }.freeze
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
        if entry["kind"] != "blood_pressure" && @blood_pressure_columns.include?(name)
          raise InvalidMappingError,
            "#{entry['kind']} patient cannot name column #{name}: it belongs to the blood_pressure entry"
        end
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

      # +system_ref+, then every codes value must be +uri+.
      def system_uri_ref(entry, uri)
        name = system_ref(entry)
        return name if @by_name.fetch(name).codes.each_value.all? { |value| value == uri }

        raise InvalidMappingError, "system column #{name} codes must all be #{uri}"
      end

      def decimal_ref(entry, key)
        name = column_name(entry, key)
        column = declared_column(name, key)
        unless column.type == "decimal"
          raise InvalidMappingError, "#{key} column #{name} must be type decimal"
        end

        name
      end

      # Text, and no codes map. Used for a lab or blood_pressure unit.
      def plain_text_ref(entry, key)
        name = column_name(entry, key)
        column = declared_column(name, key)
        unless column.type == "text"
          raise InvalidMappingError, "#{key} column #{name} must be type text"
        end
        if column.codes
          raise InvalidMappingError, "#{key} column #{name} cannot declare codes"
        end

        name
      end

      def column_name(entry, key)
        value = entry[key]
        unless value.is_a?(String) && !value.empty?
          raise InvalidMappingError, "#{entry["kind"]} #{key} must name a column"
        end

        value.dup.freeze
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

        value.dup.freeze
      end
    end
  end
end
