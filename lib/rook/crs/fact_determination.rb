# frozen_string_literal: true

require "rook/crs/terminology"

module Rook
  module Crs
    # What the sources say about one registration fact of one patient
    # (beneficiary class, GPRA community) or about the IHS clinic of one
    # Encounter (rook#255). +status+ is :determined, :missing, :conflict or
    # :unreadable; +value+ is set only when :determined; +sources+ names every
    # contributing source ("Patient.extension", "Encounter.type", or a
    # supplemental feed's source id). Fails closed: a missing, conflicting or
    # unreadable fact is "could not determine", never a default value.
    FactDetermination = Data.define(:status, :value, :sources) do
      def determined? = status == :determined
    end

    # Builds FactDeterminations from readings and reads fact values from the
    # FHIR shapes documented in docs/measures/fhir-mapping.md.
    module SupplementalFacts
      FACT_NAMES = %w[beneficiary-class gpra-community clinic-code].freeze
      # Fact statuses that are read; DROPPED ones are as if absent; any other
      # status (or none) makes the fact unreadable.
      READ_STATUSES = %w[final amended corrected].freeze
      DROPPED_STATUSES = %w[entered-in-error cancelled].freeze
      EXTENSION_SOURCE = "Patient.extension"
      ENCOUNTER_TYPE_SOURCE = "Encounter.type"

      # A value a source carries but that is not of the documented shape.
      UNREADABLE = Object.new.freeze

      # One source's reading: +value+ is the fact value or UNREADABLE.
      Reading = Data.define(:source, :value)

      MISSING = FactDetermination.new(status: :missing, value: nil, sources: [].freeze)

      module_function

      # The determination over +readings+: missing when there are none,
      # unreadable when any is unreadable, determined when all agree,
      # otherwise a conflict.
      def determine(readings)
        return MISSING if readings.empty?

        sources = readings.map(&:source).uniq.freeze
        values = readings.map(&:value).uniq
        status =
          if values.include?(UNREADABLE) then :unreadable
          elsif values.size == 1 then :determined
          else :conflict
          end
        FactDetermination.new(status: status, value: status == :determined ? values.first : nil, sources: sources)
      end

      # True for an Observation with any code.coding in SUPPLEMENTAL_FACT_SYSTEM.
      def fact?(resource)
        resource["resourceType"] == "Observation" && !fact_codes(resource).empty?
      end

      # The codes of every code.coding entry in SUPPLEMENTAL_FACT_SYSTEM.
      def fact_codes(resource)
        hashes(dict(resource["code"])["coding"]).filter_map do |coding|
          coding["code"] if coding["system"] == Terminology::SUPPLEMENTAL_FACT_SYSTEM
        end
      end

      # The fact value of a supplemental-fact Observation, or UNREADABLE when
      # its status is not read or its value is not of the fact's shape.
      def fact_value(name, resource)
        return UNREADABLE unless READ_STATUSES.include?(resource["status"])

        case name
        when "beneficiary-class" then coded_value(resource, Terminology::BENEFICIARY_CLASS_SYSTEM)
        when "gpra-community" then boolean_value(resource["valueBoolean"])
        when "clinic-code" then coded_value(resource, Terminology::CLINIC_CODE_SYSTEM)
        end
      end

      def coded_value(resource, system)
        coding = hashes(dict(resource["valueCodeableConcept"])["coding"]).find { |entry| entry["system"] == system }
        code_value(coding && coding["code"])
      end

      def code_value(code)
        code.is_a?(String) && !code.empty? ? code : UNREADABLE
      end

      def boolean_value(value)
        [ true, false ].include?(value) ? value : UNREADABLE
      end

      def dict(value) = value.is_a?(Hash) ? value : {}

      # Hash entries of an Array, a lone Hash read as one entry (fail closed).
      def hashes(value)
        value = [ value ] if value.is_a?(Hash)
        value.is_a?(Array) ? value.grep(Hash) : []
      end
    end
  end
end
