# frozen_string_literal: true

module Rook
  # Measure-result stratification (rook#133): AI/AN race, tribal affiliation
  # and site.
  #
  # A stratifier maps each patient to the stratum keys it belongs to; its
  # counts land on Rook::MeasureResult.from_counts(stratifiers:) as
  # MeasureReport.group.stratifier. Stratification never changes who is
  # counted: it only sorts the denominator and numerator patients a measure
  # already chose into strata (for GPRA, IHS beneficiary class still decides the
  # denominator).
  #
  # Race is read from every US Core race extension on the FHIR Patient. AI/AN
  # alone and AI/AN in combination are separate strata, and an AI/AN person
  # is never folded into "other" or "multiracial": the race stratifier only
  # ever yields one of RACE_AIAN_STRATA.
  #
  # Readers take a FHIR Patient as a String-keyed Hash and never raise on a
  # malformed shape: an entry that is not the expected Hash/Array simply
  # contributes nothing, except that a race ombCategory Rook cannot read
  # (including one whose valueCoding is not a Hash) fails closed (see
  # .race_aian_stratum).
  module Stratification
    RACE_AIAN = "race-aian"
    TRIBAL_AFFILIATION = "tribal-affiliation"
    SITE = "site"

    RACE_AIAN_STRATA = %w[aian-alone aian-in-combination not-aian unknown].freeze
    NOT_RECORDED = "not-recorded"

    US_CORE_RACE = "http://hl7.org/fhir/us/core/StructureDefinition/us-core-race"
    US_CORE_TRIBAL_AFFILIATION = "http://hl7.org/fhir/us/core/StructureDefinition/us-core-tribal-affiliation"
    OMB_RACE_SYSTEM = "urn:oid:2.16.840.1.113883.6.238"
    V3_RACE_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-Race"
    # The OMB race categories are published under both the CDC Race &
    # Ethnicity OID and HL7's canonical v3-Race URL; an ombCategory coding
    # under either counts.
    OMB_RACE_SYSTEMS = [ OMB_RACE_SYSTEM, V3_RACE_SYSTEM ].freeze
    TRIBAL_ENTITY_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-TribalEntityUS"
    AIAN = "1002-5"
    OMB_RACE_CATEGORIES = %w[1002-5 2028-9 2054-5 2076-8 2106-3].freeze
    # An ombCategory coded unknown or asked-but-declined reports no race and
    # is ignored; any other coding Rook cannot read fails closed (see
    # .race_aian_stratum).
    NULL_FLAVOR_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-NullFlavor"
    RACE_NULL_FLAVORS = %w[UNK ASKU].freeze

    # Stratifiers that partition the group: every denominator patient lands in
    # exactly one stratum, so their strata must add up to the group totals
    # (Rook::MeasureResult.from_counts enforces it). Tribal affiliation is not
    # one: a multi-affiliation patient sits in several strata.
    PARTITION_STRATIFIERS = [ RACE_AIAN, SITE ].freeze

    # Maps patients to stratum keys and counts them. The block takes one
    # patient and returns an Array of stratum keys (Strings); a patient counts
    # once in each distinct key it returns, and must return at least one.
    class Stratifier
      attr_reader :code

      def initialize(code:, &block)
        raise ArgumentError, "Stratifier needs a block mapping a patient to stratum keys" unless block

        @code = code
        @keys_for = block
      end

      # { "<stratum>" => { denominator: Integer, numerator: Integer } }, strata
      # in first-seen order over the denominator patients. +numerator_patients+
      # must be a subset of +denominator_patients+, matched by identity (the
      # measure hands back the same objects); a numerator patient outside the
      # denominator, or a patient the block gives no stratum key, raises
      # ArgumentError instead of silently going uncounted.
      def counts(denominator_patients, numerator_patients)
        in_denominator = {}.compare_by_identity
        denominator_patients.each { |patient| in_denominator[patient] = true }
        in_numerator = {}.compare_by_identity
        numerator_patients.each do |patient|
          unless in_denominator.key?(patient)
            raise ArgumentError, "stratifier #{code}: a numerator patient is not one of the denominator patients"
          end

          in_numerator[patient] = true
        end
        denominator_patients.each_with_object({}) do |patient, strata|
          counted_in_numerator = in_numerator.key?(patient)
          keys = keys_for(patient)
          raise ArgumentError, "stratifier #{code}: the block returned no stratum key for a patient" if keys.empty?

          keys.each do |key|
            counts = strata[key] ||= { denominator: 0, numerator: 0 }
            counts[:denominator] += 1
            counts[:numerator] += 1 if counted_in_numerator
          end
        end
      end

      private

      def keys_for(patient)
        Array(@keys_for.call(patient)).uniq
      end
    end

    module_function

    # One of RACE_AIAN_STRATA for a FHIR Patient Hash, from every us-core-race
    # ombCategory sub-extension. Each one is classified as:
    # - readable: a valueCoding Hash with a system in OMB_RACE_SYSTEMS and a
    #   code in OMB_RACE_CATEGORIES;
    # - a null flavor (a valueCoding Hash coded NullFlavor UNK or ASKU):
    #   ignored, it reports no race;
    # - unreadable: anything else (a valueCoding that is missing, nil or not
    #   a Hash, another value[x] in its place, an unknown or missing system, a
    #   code outside the five OMB categories, an OMB code under another
    #   system).
    # Unreadable entries fail closed: something other than AI/AN was
    # reported beside a readable 1002-5, so "alone" cannot be claimed
    # (aian-in-combination); without a readable 1002-5 the entry could be
    # AI/AN, so neither not-aian nor aian-alone can be claimed (unknown).
    # Non-Hash entries in the extension Arrays, a non-Array extension, and the
    # detailed and text sub-extensions are skipped.
    def race_aian_stratum(patient_hash)
      readable = []
      unreadable = false
      sub_extensions(patient_hash, US_CORE_RACE, "ombCategory").each do |entry|
        coding = entry["valueCoding"]
        case race_coding_kind(coding)
        when :readable then readable << coding["code"]
        when :unreadable then unreadable = true
        end
      end
      readable.uniq!

      if readable.include?(AIAN)
        readable.size > 1 || unreadable ? "aian-in-combination" : "aian-alone"
      elsif unreadable || readable.empty? then "unknown"
      else "not-aian"
      end
    end

    # The distinct TribalEntityUS codes in every us-core-tribal-affiliation
    # tribalAffiliation sub-extension, in first-seen order, or
    # [NOT_RECORDED] when there are none.
    def tribal_affiliation_strata(patient_hash)
      codes = sub_extensions(patient_hash, US_CORE_TRIBAL_AFFILIATION, "tribalAffiliation").flat_map do |entry|
        concept = entry["valueCodeableConcept"]
        codings = concept.is_a?(Hash) ? concept["coding"] : nil
        next [] unless codings.is_a?(Array)

        codings.filter_map do |coding|
          next unless coding.is_a?(Hash) && coding["system"] == TRIBAL_ENTITY_SYSTEM

          code = coding["code"]
          code if code.is_a?(String) && !code.strip.empty?
        end
      end.uniq

      codes.empty? ? [ NOT_RECORDED ] : codes
    end

    # Race stratifier over patients exposing #fhir_patient. A partition: each
    # patient lands in exactly one of RACE_AIAN_STRATA.
    def race_aian_stratifier
      Stratifier.new(code: RACE_AIAN) { |patient| [ race_aian_stratum(patient.fhir_patient) ] }
    end

    # Tribal-affiliation stratifier over patients exposing #fhir_patient. Not
    # a partition: a patient with more than one distinct affiliation code is
    # counted in EACH code's stratum, so no affiliation is dropped or merged
    # into a catch-all. Those strata can then sum above the group totals.
    def tribal_affiliation_stratifier
      Stratifier.new(code: TRIBAL_AFFILIATION) { |patient| tribal_affiliation_strata(patient.fhir_patient) }
    end

    # Site stratifier: the block returns the patient's single site label. A
    # partition by construction.
    def site_stratifier(&site_for)
      raise ArgumentError, "site_stratifier needs a block returning the patient's site label" unless site_for

      Stratifier.new(code: SITE) { |patient| [ site_for.call(patient) ] }
    end

    # Hash sub-extensions named +sub_url+ inside every Hash extension on
    # +patient_hash+ whose url is +url+. Anything malformed is skipped.
    def sub_extensions(patient_hash, url, sub_url)
      hash_entries(patient_hash.is_a?(Hash) ? patient_hash["extension"] : nil)
        .select { |extension| extension["url"] == url }
        .flat_map { |extension| hash_entries(extension["extension"]) }
        .select { |entry| entry["url"] == sub_url }
    end

    def hash_entries(value)
      value.is_a?(Array) ? value.grep(Hash) : []
    end

    # :readable, :null_flavor or :unreadable for an ombCategory valueCoding
    # (see #race_aian_stratum); anything but a Hash is :unreadable.
    def race_coding_kind(coding)
      return :unreadable unless coding.is_a?(Hash)

      system = coding["system"]
      code = coding["code"]
      if OMB_RACE_SYSTEMS.include?(system) && OMB_RACE_CATEGORIES.include?(code) then :readable
      elsif system == NULL_FLAVOR_SYSTEM && RACE_NULL_FLAVORS.include?(code) then :null_flavor
      else :unreadable
      end
    end
    private_class_method :sub_extensions, :hash_entries, :race_coding_kind
  end
end
