# frozen_string_literal: true

require "date"
require "rook/reporting_period"
require "rook/crs/national_gpra_report"
require "rook/crs/terminology"

module Rook
  module Continuity
    # Builds a Run from a National GPRA evaluation of an ingest-seam resource
    # set: population membership comes from Rook::Crs::NationalGpraReport, the
    # four input facts from the same FHIR resources (rook#141).
    #
    # A patient the site profile could not determine is in no list, which a
    # comparison would read as having left: the run is unreadable instead.
    #
    # Programmer errors raise ArgumentError before any data is read. Data
    # problems return an unreadable run, so a comparison reads "not
    # determined" instead of zero.
    class GpraRunBuilder
      T = Rook::Crs::Terminology
      OBSERVATION_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
      # Errors the evaluation raises on bad data: an unparseable date, a
      # missing required field, a value of the wrong type. Rescued around the
      # report evaluation only. NoMethodError is a bug, never data: shapes
      # that would raise it are refused up front (check_shapes).
      DATA_ERRORS = [ ArgumentError, KeyError, TypeError ].freeze
      FHIR_ID = /\A[A-Za-z0-9\-.]{1,64}\z/
      ALL_FACTS = Run::REASON_CODES.keys.freeze
      NO_LAB_FACTS = (ALL_FACTS - [ "lab_in_taxonomy" ]).freeze
      # Facts each population reads. Only the glycemic numerators read lab
      # results; no denominator reads a lab.
      GLYCEMIC = { "denominator" => NO_LAB_FACTS, "numerator" => ALL_FACTS }.freeze
      NO_LAB = { "denominator" => NO_LAB_FACTS, "numerator" => NO_LAB_FACTS }.freeze
      EXPLAINED_BY = {
        "Poor Glycemic Control" => GLYCEMIC,
        "Good Glycemic Control" => GLYCEMIC
      }.freeze
      CLINICAL_TYPES = %w[Encounter Condition Observation Procedure].freeze

      # Every value the evaluation reads, by resource type: [ path, kind ].
      # :each steps into every element of an Array of Hashes. Kinds: :hash, an
      # object; :list, an Array of objects; :number, absent or an Integer or
      # Float (never true or false). Absent (nil) is always allowed.
      REFERENCES = [ [ %w[subject], :hash ], [ %w[beneficiary], :hash ] ].freeze
      CODE_CODING = [ [ %w[code], :hash ], [ %w[code coding], :list ] ].freeze
      CATEGORY = [ [ %w[category], :list ], [ %w[category coding], :list, :each ] ].freeze
      SHAPES = {
        "Patient" => [ [ %w[extension], :list ], [ %w[identifier], :list ] ],
        "Encounter" => [
          [ %w[class], :hash ], [ %w[period], :hash ], [ %w[type], :list ], [ %w[type coding], :list, :each ], *REFERENCES
        ],
        "Condition" => [
          *CODE_CODING, *CATEGORY, [ %w[clinicalStatus], :hash ], [ %w[clinicalStatus coding], :list ], *REFERENCES
        ],
        "Observation" => [
          *CODE_CODING, *CATEGORY, [ %w[encounter], :hash ],
          [ %w[valueQuantity], :hash ], [ %w[valueQuantity value], :number ],
          [ %w[valueCodeableConcept], :hash ], [ %w[valueCodeableConcept coding], :list ],
          [ %w[component], :list ],
          [ %w[component code], :hash, :each ], [ %w[component code coding], :list, :each ],
          [ %w[component valueQuantity], :hash, :each ], [ %w[component valueQuantity value], :number, :each ],
          *REFERENCES
        ],
        "Procedure" => [ *CODE_CODING, [ %w[period], :hash ], *REFERENCES ]
      }.freeze

      # +sources:+ (an Array of Rook::SourceDescriptor, default none) is passed
      # to NationalGpraReport, so supplemental-channel facts are read (rook#255).
      def self.build(resources:, period:, source:, patient_key:, sources: [])
        new(resources, period, source, patient_key, sources: sources).build
      end

      def initialize(resources, period, source, patient_key, sources: [])
        @resources = resources
        @period = wrap_period(period)
        @source = source
        @patient_key = patient_key
        @sources = sources
        validate_arguments!
      end

      def build
        problem = resource_problem
        return Run.unreadable(problem) if problem

        check_shapes
        unconfirmed = unconfirmed_problem
        return Run.unreadable(unconfirmed) if unconfirmed

        check_references
        keys = patient_keys
        memberships = evaluate
        held_out = report.undetermined_patients
        unless held_out.empty?
          return Run.unreadable("#{held_out.size} patients could not be determined by the site profile")
        end

        Run.from_h(document(keys, memberships))
      rescue DataProblem => error
        Run.unreadable(error.message)
      end

      private

      class DataProblem < StandardError; end
      private_constant :DataProblem

      # rook#202: unconfirmed document-extracted evidence is held out of the
      # evaluation, so who stayed or left cannot be determined. Checked before
      # anything can raise on a held-out Patient.
      def unconfirmed_problem
        count = report.excluded_unconfirmed.size
        return nil if count.zero?

        "could not determine #{count} #{count == 1 ? 'resource' : 'resources'} extracted from a document " \
          "and not confirmed by a person"
      end

      def wrap_period(period)
        valid = if period.is_a?(Rook::ReportingPeriod)
          period.start_date.instance_of?(Date) && period.end_date.instance_of?(Date)
        else
          period.is_a?(Range) && period.begin.instance_of?(Date) && period.end.instance_of?(Date)
        end
        raise ArgumentError, "period must be a Rook::ReportingPeriod or a Date Range of Dates" unless valid

        Rook::ReportingPeriod.wrap(period)
      end

      def validate_arguments!
        validate_sources!
        unless @source.is_a?(String) && !@source.empty?
          raise ArgumentError, "source must be a non-empty String"
        end
        return if @patient_key == :resource_id || (@patient_key.is_a?(String) && !@patient_key.empty?)

        raise ArgumentError, "patient_key must be :resource_id or a non-empty identifier system String"
      end

      # As Rook::Crs::Population validates it, before any data is read.
      def validate_sources!
        unless @sources.is_a?(Array) && @sources.all?(Rook::SourceDescriptor)
          raise ArgumentError, "sources: must be an Array of Rook::SourceDescriptor"
        end
        return if @sources.map(&:id).uniq.size == @sources.size

        raise ArgumentError, "sources: must not share an id"
      end

      def resource_problem
        return "resources is not an array" unless @resources.is_a?(Array)
        return "a resource is not an object" unless @resources.all?(Hash)
        unless @resources.all? { |resource| resource["resourceType"].is_a?(String) && !resource["resourceType"].empty? }
          return "a resource has no resourceType"
        end

        patient_problem || duplicate_problem
      end

      def patient_problem
        ids = patient_resources.map { |patient| patient["id"] }
        return "a patient has no id" if ids.any?(&:nil?)

        bad = ids.find { |id| !(id.is_a?(String) && FHIR_ID.match?(id)) }
        return "a patient id is not a FHIR id: #{bad.inspect}" if bad

        duplicate = ids.tally.find { |_id, count| count > 1 }
        "two patients share the id #{duplicate.first.inspect}" if duplicate
      end

      # The evaluation would count a resource sent twice twice.
      def duplicate_problem
        keyed = @resources.reject { |resource| resource["id"].nil? }.map { |resource| [ resource["resourceType"], resource["id"] ] }
        type, id = keyed.tally.find { |_key, count| count > 1 }&.first
        "two #{type} resources share the id #{id.inspect}" if type
      end

      def patient_resources
        @patient_resources ||= @resources.select { |resource| resource["resourceType"] == "Patient" }
      end

      def document(keys, memberships)
        {
          "source" => @source,
          "period" => { "start" => @period.start_date.iso8601, "end" => @period.end_date.iso8601 },
          "measures" => measures_document(keys, memberships),
          "patients" => patient_facts(keys)
        }
      end

      def measures_document(keys, memberships)
        memberships.to_h do |label, lists|
          body = lists.to_h { |name, ids| [ name.to_s, ids.map { |id| keys.fetch(id) } ] }
          body["explained_by"] = EXPLAINED_BY.fetch(label, NO_LAB)
          [ label, body ]
        end
      end

      # The only place data errors are rescued: the National GPRA evaluation
      # over the resources, which raises on a malformed input shape.
      def evaluate
        report.memberships
      rescue *DATA_ERRORS => error
        raise DataProblem, "evaluation failed: #{error.message}"
      end

      def report
        @report ||= Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period, sources: @sources)
      end

      # An Encounter, Condition, Observation or Procedure the evaluation would
      # silently drop because its patient reference does not resolve.
      def check_references
        references = patient_resources.to_h { |patient| [ "Patient/#{patient["id"]}", true ] }
        @resources.each do |resource|
          next unless CLINICAL_TYPES.include?(resource["resourceType"])

          reference = patient_reference(resource)
          next if reference.is_a?(String) && references.key?(reference)

          raise DataProblem, "#{resource["resourceType"]} #{resource["id"]} has no resolvable patient reference"
        end
      end

      def patient_reference(resource)
        subject = dict(resource["subject"])["reference"]
        subject.nil? ? dict(resource["beneficiary"])["reference"] : subject
      end

      # Shapes the evaluation cannot read without raising or misreading, run
      # up front over the table above.
      def check_shapes
        @resources.each do |resource|
          SHAPES.fetch(resource["resourceType"], []).each do |path, kind, each|
            next if shape_ok?(resource, path, kind, each)

            raise DataProblem,
                  "#{resource["resourceType"]} #{resource["id"].inspect} has a malformed #{path.join(".")}"
          end
        end
      end

      def shape_ok?(resource, path, kind, each)
        nodes = [ resource ]
        path[0...-1].each_with_index do |step, index|
          nodes = nodes.flat_map { |node| fan_out(node[step], each && index.zero?) }
          return false unless nodes.all?(Hash)
        end
        nodes.all? { |node| kind_ok?(node[path.last], kind) }
      end

      def fan_out(value, each)
        return [] if value.nil?

        each && value.is_a?(Array) ? value : [ value ]
      end

      def kind_ok?(value, kind)
        return true if value.nil?

        case kind
        when :hash then value.is_a?(Hash)
        when :list then value.is_a?(Array) && value.all?(Hash)
        when :number then value.is_a?(Integer) || value.is_a?(Float)
        end
      end

      # Patient.id => the key both runs are joined on.
      def patient_keys
        keys = patient_resources.to_h { |patient| [ patient["id"].to_s, key_for(patient) ] }
        values = keys.values
        raise DataProblem, "two patients share one patient key" if values.uniq.size != values.size

        keys
      end

      def key_for(patient)
        return patient["id"].to_s if @patient_key == :resource_id

        values = list(patient["identifier"]).filter_map do |identifier|
          identifier["value"] if identifier["system"] == @patient_key &&
                                 identifier["value"].is_a?(String) && !identifier["value"].strip.empty?
        end.uniq
        raise DataProblem, "patient #{patient["id"]} has no identifier value in #{@patient_key}" if values.empty?
        raise DataProblem, "patient #{patient["id"]} has two values in #{@patient_key}" if values.size > 1

        values.first
      end

      def patient_facts(keys)
        records = report.patient_records.to_h { |record| [ record.id, record ] }
        patient_resources.to_h do |patient|
          id = patient["id"].to_s
          [ keys.fetch(id), facts_for(records.fetch(id)) ]
        end
      end

      def facts_for(record)
        encounters = record.encounters.map { |encounter| [ encounter, start_date(record, encounter) ] }
        {
          "visit" => (visit = visit?(encounters)),
          "clinic_mapped" => clinic_mapped(encounters, visit),
          "lab_in_taxonomy" => lab_in_taxonomy(record),
          "beneficiary_status" => beneficiary_status?(record)
        }
      end

      def window
        (@period.end_date << 36)..@period.end_date
      end

      def visit?(encounters)
        encounters.any? do |encounter, date|
          qualifying_class?(encounter) && !date.nil? && window.cover?(date)
        end
      end

      # Over the encounters that could be a User Population visit (dated in
      # the window or undated): false only when there is no qualifying visit
      # and an encounter dated in the window shows the site-profile mapping
      # gap (no class and no IHS clinic coding), which is why there is none.
      def clinic_mapped(encounters, visit)
        candidates = encounters.select { |_encounter, date| date.nil? || window.cover?(date) }
        return nil if candidates.empty?
        return true if visit

        candidates.none? { |encounter, date| !date.nil? && klass(encounter).nil? && !clinic_coded?(encounter) }
      end

      def klass(encounter)
        code = dict(encounter["class"])["code"]
        code.is_a?(String) ? code : nil
      end

      def qualifying_class?(encounter)
        Rook::Crs::PatientRecord::QUALIFYING_CLASSES.include?(klass(encounter))
      end

      def start_date(record, encounter)
        date_value(record, dict(encounter["period"])["start"])
      end

      def clinic_coded?(encounter)
        list(encounter["type"]).any? do |concept|
          list(concept["coding"]).any? do |coding|
            coding["system"] == T::CLINIC_CODE_SYSTEM && coding["code"].is_a?(String) && !coding["code"].empty?
          end
        end
      end

      # nil when the patient has any unmapped lab: a laboratory-category
      # Observation whose first coding is outside the LOINC system, whatever
      # its date, since a taxonomy mapping could turn it into an A1c. Else true
      # when the evaluation has an A1c candidate in the period (the same rule
      # Population uses); nil otherwise. Never false. Every lab date is read
      # and the A1c check always runs, so an unreadable date is a DataProblem
      # even when an unmapped lab already decides the fact.
      def lab_in_taxonomy(record)
        unmapped = record.observations.count { |observation| unmapped_lab?(record, observation) }.positive?
        a1c = a1c_documented?(record)
        a1c && !unmapped ? true : nil
      end

      def a1c_documented?(record)
        record.a1c_documented?(@period)
      rescue ArgumentError => error
        raise DataProblem, error.message
      end

      def unmapped_lab?(record, observation)
        return false unless laboratory?(observation)

        lab_date(record, observation)
        first_coding(dict(observation["code"])["coding"])["system"] != T::LOINC
      end

      def first_coding(codings)
        first = codings.is_a?(Array) ? codings.first : nil
        dict(first)
      end

      def laboratory?(observation)
        list(observation["category"]).any? do |concept|
          list(concept["coding"]).any? do |coding|
            coding["system"] == OBSERVATION_CATEGORY_SYSTEM && coding["code"] == "laboratory"
          end
        end
      end

      def lab_date(record, observation)
        date_value(record, observation["issued"]) || date_value(record, observation["effectiveDateTime"])
      end

      # True when the evaluation determined a beneficiary class (rook#255):
      # missing, conflicting or unreadable classes hold the patient out.
      def beneficiary_status?(record)
        record.fact_determination("beneficiary-class").determined?
      end

      def dict(value)
        value.is_a?(Hash) ? value : {}
      end

      def list(value)
        value.is_a?(Array) ? value.grep(Hash) : []
      end

      # nil for an absent or empty value, as the evaluation reads it; anything
      # else must be a FHIR date or dateTime.
      def date_value(record, value)
        return nil if value.nil? || value == ""

        Rook::Crs::PatientRecord.parse_fhir_date(value) ||
          raise(DataProblem, "unparseable date on patient #{record.id}: #{value.inspect}")
      end
    end
  end
end
