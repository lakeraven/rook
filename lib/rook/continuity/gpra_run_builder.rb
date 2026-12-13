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
      # missing required field, a value of the wrong type.
      DATA_ERRORS = [ ArgumentError, KeyError, TypeError ].freeze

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

        Run.from_h(document)
      rescue DataProblem => error
        Run.unreadable(error.message)
      rescue *DATA_ERRORS => error
        Run.unreadable("evaluation failed: #{error.message}")
      end

      private

      class DataProblem < StandardError; end
      private_constant :DataProblem

      def wrap_period(period)
        valid = period.is_a?(Rook::ReportingPeriod) ||
                (period.is_a?(Range) && period.begin.is_a?(Date) && period.end.is_a?(Date))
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

      def document
        keys = patient_keys
        memberships = report.memberships
        {
          "source" => @source,
          "period" => { "start" => @period.start_date.iso8601, "end" => @period.end_date.iso8601 },
          "measures" => memberships.transform_values do |lists|
            lists.transform_values { |ids| ids.map { |id| keys.fetch(id) } }.transform_keys(&:to_s)
          end,
          "patients" => patient_facts(keys)
        }
      end

      def report
        @report ||= Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period)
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
                                 identifier["value"].is_a?(String) && !identifier["value"].empty?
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
        window_encounters = record.encounters.select { |encounter| in_window_or_undated?(encounter) }
        {
          "visit" => visit?(record),
          "clinic_mapped" => clinic_mapped(window_encounters),
          "lab_in_taxonomy" => lab_in_taxonomy(record),
          "beneficiary_status" => beneficiary_status?(patient)
        }
      end

      def window
        (@period.end_date << 36)..@period.end_date
      end

      def visit?(record)
        record.encounters.any? do |encounter|
          date = parse_date(encounter.dig("period", "start"))
          Rook::Crs::PatientRecord::QUALIFYING_CLASSES.include?(encounter.dig("class", "code")) &&
            !date.nil? && window.cover?(date)
        end
      end

      def in_window_or_undated?(encounter)
        date = parse_date(encounter.dig("period", "start"))
        date.nil? || window.cover?(date)
      end

      def clinic_mapped(encounters)
        return nil if encounters.empty?

        encounters.all? { |encounter| clinic_coded?(encounter) }
      end

      def clinic_coded?(encounter)
        list(encounter["type"]).any? do |concept|
          list(concept["coding"]).any? do |coding|
            coding["system"] == T::CLINIC_CODE_SYSTEM && coding["code"].is_a?(String) && !coding["code"].empty?
          end
        end
      end

      def lab_in_taxonomy(record)
        labs = record.observations.select { |observation| laboratory?(observation) && in_period_or_undated?(observation) }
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

      def in_period_or_undated?(observation)
        date = parse_date(observation["issued"]) || parse_date(observation["effectiveDateTime"])
        date.nil? || @period.cover?(date)
      end

      def recognised_lab?(observation)
        list(observation.dig("code", "coding")).any? do |coding|
          T.a1c_lab_code?(coding["system"], coding["code"])
        end
      end

      def beneficiary_status?(patient)
        list(patient["extension"]).any? do |extension|
          extension["url"] == T::IHS_BENEFICIARY_EXT &&
            extension["valueCode"].is_a?(String) && !extension["valueCode"].empty?
        end
      end

      def list(value)
        value.is_a?(Array) ? value.grep(Hash) : []
      end

      def parse_date(value)
        return nil if value.nil? || value.to_s.empty?

        Date.parse(value.to_s)
      end
    end
  end
end
