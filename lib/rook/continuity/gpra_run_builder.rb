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
    # Programmer errors raise ArgumentError before any data is read. Data
    # problems return an unreadable run, so a comparison reads "not
    # determined" instead of zero.
    class GpraRunBuilder
      T = Rook::Crs::Terminology
      OBSERVATION_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
      # Errors the evaluation raises on bad data: an unparseable date, a
      # missing required field, a value of the wrong type or shape. Rescued
      # around the report evaluation only.
      DATA_ERRORS = [ ArgumentError, KeyError, TypeError, NoMethodError ].freeze
      ALL_FACTS = Run::REASON_CODES.keys.freeze
      # Facts each measure's populations read. None but the glycemic measures
      # reads lab results.
      EXPLAINED_BY = {
        "Poor Glycemic Control" => ALL_FACTS,
        "Good Glycemic Control" => ALL_FACTS
      }.freeze
      NO_LAB_FACTS = (ALL_FACTS - [ "lab_in_taxonomy" ]).freeze
      CLINICAL_TYPES = %w[Encounter Condition Observation Procedure].freeze

      def self.build(resources:, period:, source:, patient_key:)
        new(resources, period, source, patient_key).build
      end

      def initialize(resources, period, source, patient_key)
        @resources = resources
        @period = wrap_period(period)
        @source = source
        @patient_key = patient_key
        validate_arguments!
      end

      def build
        problem = resource_problem
        return Run.unreadable(problem) if problem

        keys = patient_keys
        check_references
        check_shapes
        memberships = evaluate
        Run.from_h(document(keys, memberships))
      rescue DataProblem => error
        Run.unreadable(error.message)
      end

      private

      class DataProblem < StandardError; end
      private_constant :DataProblem

      def wrap_period(period)
        valid = period.is_a?(Rook::ReportingPeriod) ||
                (period.is_a?(Range) && period.begin.instance_of?(Date) && period.end.instance_of?(Date))
        raise ArgumentError, "period must be a Rook::ReportingPeriod or a Date Range" unless valid

        Rook::ReportingPeriod.wrap(period)
      end

      def validate_arguments!
        unless @source.is_a?(String) && !@source.empty?
          raise ArgumentError, "source must be a non-empty String"
        end
        return if @patient_key == :resource_id || (@patient_key.is_a?(String) && !@patient_key.empty?)

        raise ArgumentError, "patient_key must be :resource_id or a non-empty identifier system String"
      end

      def resource_problem
        return "resources is not an array" unless @resources.is_a?(Array)
        return "a resource is not an object" unless @resources.all?(Hash)

        ids = patient_resources.map { |patient| patient["id"] }
        return "a patient has no id" if ids.any?(&:nil?)

        ids = ids.map(&:to_s)
        duplicate = ids.tally.find { |_id, count| count > 1 }
        "two patients share the id #{duplicate.first.inspect}" if duplicate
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
          body["explained_by"] = EXPLAINED_BY.fetch(label, NO_LAB_FACTS)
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
        @report ||= Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period)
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

      def malformable_lists(resource)
        case resource["resourceType"]
        when "Patient" then [ resource["extension"] ]
        when "Observation", "Condition" then [ dict(resource["code"])["coding"] ]
        else []
        end
      end

      def patient_reference(resource)
        subject = dict(resource["subject"])["reference"]
        subject.nil? ? dict(resource["beneficiary"])["reference"] : subject
      end

      # Shapes the evaluation cannot read without raising or misreading: every
      # entry of these lists must be an object.
      def check_shapes
        @resources.each do |resource|
          type = resource["resourceType"]
          lists = malformable_lists(resource)
          next if lists.all? { |value| value.nil? || (value.is_a?(Array) && value.all?(Hash)) }

          raise DataProblem, "#{type} #{resource["id"]} has a malformed list"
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
          [ keys.fetch(id), facts_for(patient, records.fetch(id)) ]
        end
      end

      def facts_for(patient, record)
        encounters = record.encounters.map { |encounter| [ encounter, start_date(record, encounter) ] }
        {
          "visit" => visit?(encounters),
          "clinic_mapped" => clinic_mapped(encounters),
          "lab_in_taxonomy" => lab_in_taxonomy(record),
          "beneficiary_status" => beneficiary_status?(patient)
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

      # Only encounters that could be a User Population visit: a qualifying
      # class (or none, for an unmapped site profile) dated in the window or
      # undated.
      def clinic_mapped(encounters)
        candidates = encounters.select do |encounter, date|
          (klass(encounter).nil? || qualifying_class?(encounter)) && (date.nil? || window.cover?(date))
        end
        return nil if candidates.empty?

        candidates.all? { |encounter, _date| clinic_coded?(encounter) }
      end

      def klass(encounter)
        dict(encounter["class"])["code"]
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

      def lab_in_taxonomy(record)
        labs = record.observations.select do |observation|
          laboratory?(observation) && in_period_or_undated?(record, observation)
        end
        return nil if labs.empty?

        labs.all? { |lab| recognised_lab?(lab) }
      end

      def laboratory?(observation)
        list(observation["category"]).any? do |concept|
          list(concept["coding"]).any? do |coding|
            coding["system"] == OBSERVATION_CATEGORY_SYSTEM && coding["code"] == "laboratory"
          end
        end
      end

      def in_period_or_undated?(record, observation)
        date = date_value(record, observation["issued"]) || date_value(record, observation["effectiveDateTime"])
        date.nil? || @period.cover?(date)
      end

      # Recognised by the first code.coding only, as the evaluation reads it.
      def recognised_lab?(observation)
        coding = list(dict(observation["code"])["coding"]).first
        !coding.nil? && T.a1c_lab_code?(coding["system"], coding["code"])
      end

      # The first beneficiary extension decides, as the evaluation reads it.
      def beneficiary_status?(patient)
        extension = list(patient["extension"]).find { |entry| entry["url"] == T::IHS_BENEFICIARY_EXT }
        !extension.nil? && extension["valueCode"].is_a?(String) && !extension["valueCode"].empty?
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
