# frozen_string_literal: true

require "rook/reporting_period"
require "rook/measure_result"

module Rook
  # Engine-neutral base class for a quality-measure definition.
  #
  # A measure definition carries identity (#id, #title, #interpretation) and
  # references clinical vocabularies ONLY by value-set URL through an injected
  # Rook::ValueSetResolver — never by hardcoded code lists. Evaluation lands in
  # a Rook::MeasureResult (a FHIR MeasureReport, rook#92) regardless of which
  # engine computed the populations; the production ViewDefinition engine
  # (rook#59) targets the same interfaces via MeasureResult.from_counts.
  #
  # This class also provides an in-memory evaluation strategy over an
  # enumerable of patient objects, driven by three predicates a subclass
  # implements:
  #   #in_denominator?(patient, period) -> Boolean
  #   #in_numerator?(patient, period)   -> Boolean  (patient already in denom)
  #   #care_gap?(patient, period)       -> Boolean  (denom patient needing outreach)
  # plus #gap_reason(patient, period) for the care-gap worklist.
  class MeasureDefinition
    # A declaration that a measure class implements one definition clause as of
    # one release (rook#235, ADR 0004).
    Citation = Data.define(:clause_id, :release)

    CLAUSE_ID_PATTERN = /\A[a-z0-9]+(-[a-z0-9]+)*#[a-z0-9]+([.-][a-z0-9]+)*\z/
    RELEASE_PATTERN = /\A\d+\.\d+\z/

    class << self
      # Declares a definition clause this class implements and the release it
      # was verified against, e.g. implements "topic#numerator-2", release: "26.0".
      def implements(clause_id, release:)
        validate_citation!(clause_id, release)
        if own_citations.any? { |citation| citation.clause_id == clause_id }
          raise ArgumentError, "#{clause_id} is already declared by #{name || inspect}"
        end

        @citations = (own_citations + [ Citation.new(clause_id: clause_id, release: release) ]).freeze
      end

      # This class's own declarations, in order (never inherited).
      def citations = own_citations

      private

      def own_citations = @citations || [].freeze

      def validate_citation!(clause_id, release)
        unless clause_id.is_a?(String) && clause_id.match?(CLAUSE_ID_PATTERN)
          raise ArgumentError, "clause id must be a String shaped slug#part, got #{clause_id.inspect}"
        end
        return if release.is_a?(String) && release.match?(RELEASE_PATTERN)

        raise ArgumentError, "release must be a String shaped major.minor, got #{release.inspect}"
      end
    end

    def initialize(value_set_resolver: nil)
      @value_set_resolver = value_set_resolver
    end

    attr_reader :value_set_resolver

    def id
      raise NotImplementedError
    end

    def title
      raise NotImplementedError
    end

    # Human-readable note on how to read the rate (higher vs lower is better).
    def interpretation
      raise NotImplementedError
    end

    # Direction in which a higher score signifies improvement: :increase
    # (default) or :decrease for inverse measures ("lower is better").
    # Stamped onto the MeasureReport as improvementNotation.
    def improvement_notation
      :increase
    end

    # Short reason string for a care-gap worklist entry.
    def gap_reason(patient, period)
      raise NotImplementedError
    end

    # Evaluates the measure over an enumerable of patients and returns the
    # canonical Rook::MeasureResult (MeasureReport-backed). +reporter_display+
    # (optional) names the reporting organization on the MeasureReport so
    # reports from different reporters stay distinguishable.
    #
    # +stratifiers+ (optional, rook#133) are Rook::Stratification::Stratifier
    # objects. Each counts the SAME denominator and numerator patients the
    # group counts (the lists are computed once here), so stratification
    # never changes who is in the measure.
    def evaluate(patients, period, reporter_display: nil, stratifiers: [])
      period = ReportingPeriod.wrap(period)
      denominator_patients = denominator(patients, period)
      numerator_patients = denominator_patients.select { |p| in_numerator?(p, period) }
      gaps = denominator_patients.select { |p| care_gap?(p, period) }.map do |patient|
        MeasureResult::CareGap.new(patient: patient, reason: gap_reason(patient, period))
      end

      MeasureResult.from_counts(
        measure: self,
        period: period,
        denominator: denominator_patients.size,
        numerator: numerator_patients.size,
        care_gaps: gaps,
        improvement_notation: improvement_notation,
        reporter_display: reporter_display,
        stratifiers: stratifiers.map do |stratifier|
          { code: stratifier.code, strata: stratifier.counts(denominator_patients, numerator_patients) }
        end
      )
    end

    # The population readers below take a Rook::ReportingPeriod or a Date
    # Range, as #evaluate does, and wrap it before the predicates see it.
    def denominator(patients, period)
      period = ReportingPeriod.wrap(period)
      patients.select { |p| in_denominator?(p, period) }
    end

    def numerator(patients, period)
      period = ReportingPeriod.wrap(period)
      denominator(patients, period).select { |p| in_numerator?(p, period) }
    end

    # Denominator patients who need outreach (the care-gap worklist).
    def care_gaps(patients, period)
      period = ReportingPeriod.wrap(period)
      denominator(patients, period).select { |p| care_gap?(p, period) }
    end

    def rate(patients, period)
      denom = denominator(patients, period).size
      return 0.0 if denom.zero?

      (numerator(patients, period).size.to_f / denom).round(4)
    end

    private

    # Expands a value-set URL to its code list via the injected resolver.
    def codes_in(value_set_url)
      raise "#{self.class} references value sets but has no value_set_resolver" unless value_set_resolver

      value_set_resolver.codes(value_set_url)
    end
  end
end
