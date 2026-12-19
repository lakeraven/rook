# frozen_string_literal: true

require "fhir_models"
require "rook/reporting_period"
require "rook/definitions/fhir_measure"
require "rook/stratification"

module Rook
  # Engine-neutral measure result, backed by a FHIR R4 MeasureReport.
  #
  # MeasureReport is the engine's single native output (rook#92): whichever
  # engine evaluated the measure — the demo's plain-Ruby predicates or the
  # production ViewDefinition engine (rook#59) — results land in the same
  # summary MeasureReport shape, and every export format (UDS tables, CRS
  # flat files, dashboards) is a projection of it. The scalar readers here
  # (#denominator, #numerator, #rate) are themselves projections from the
  # wrapped MeasureReport, so renderers never depend on how the counts were
  # computed.
  #
  # Stratum counts (rook#133) ride on the same report as
  # group.stratifier: one stratifier per code, one stratum per key, each with
  # its own denominator and numerator populations. #stratifier projects them
  # back, like the scalar readers.
  #
  # The care-gap worklist rides alongside as CareGap entries (patient +
  # human-readable reason) on the Ruby object only. The summary MeasureReport
  # stays clean of subject-level data (mrt-2); patient-level evidence will
  # land later as a proper subject-list MeasureReport (rook#92).
  class MeasureResult
    MEASURE_POPULATION_SYSTEM = Definitions::FhirMeasure::MEASURE_POPULATION_SYSTEM
    IMPROVEMENT_NOTATION_SYSTEM = "http://terminology.hl7.org/CodeSystem/measure-improvement-notation"
    IMPROVEMENT_NOTATIONS = %i[increase decrease].freeze
    MEASURE_CANONICAL_BASE = Definitions::FhirMeasure::CANONICAL_BASE
    STRATIFIER_SYSTEM = "https://rook.lakeraven.com/fhir/CodeSystem/measure-stratifier"

    # One care-gap worklist entry. +patient+ is any object with an #id (and
    # ideally a #name); +reason+ is the human-readable outreach reason.
    CareGap = Struct.new(:patient, :reason, keyword_init: true) do
      def patient_reference
        "Patient/#{patient.id}"
      end
    end

    # Builds a summary MeasureReport from population counts. This is the seam
    # every evaluation engine targets: hand over counts (plus the optional
    # care-gap worklist) and get the canonical result shape back.
    #
    # The signature will grow — exclusions, initial-population and external
    # measure canonicals are tracked in rook#59/#92.
    #
    # +improvement_notation+ defaults from the measure's own declaration
    # (#improvement_notation, when the measure responds to it), falling back
    # to :increase; an explicit argument overrides the measure.
    #
    # +reporter_display+ (optional) names the reporting organization — e.g. a
    # clinic label or a consortium label — as MeasureReport.reporter (a
    # display-only Organization-style Reference), so reports for the same
    # measure and period from different reporters stay distinguishable.
    #
    # +stratifiers+ (optional, rook#133) is an Array of
    # { code: String, strata: { key => { denominator:, numerator: } } },
    # emitted in order as group.stratifier. Counts are emitted exactly:
    # nothing is suppressed, rounded or merged here (small-cell suppression,
    # if any, belongs to a renderer). Each stratum count must be a valid
    # count no larger than the group's. The partition stratifiers
    # (Rook::Stratification::PARTITION_STRATIFIERS: race-aian, site) must add
    # up exactly: their strata denominators sum to the group denominator and
    # their numerators to the group numerator, so an empty one is accepted
    # only for an empty group. Other stratifiers must still cover every group
    # patient: their strata denominators sum to at least the group
    # denominator and their numerators to at least the group numerator, but
    # may sum above it (a patient with two tribal affiliations sits in both
    # strata; no patient sits in none). The
    # race-aian stratifier accepts only Rook::Stratification::RACE_AIAN_STRATA
    # keys, so AI/AN people can never be reported as "other" or
    # "multiracial". Anything else raises ArgumentError.
    def self.from_counts(measure:, period:, denominator:, numerator:, care_gaps: [],
      improvement_notation: nil, reporter_display: nil, stratifiers: [])
      validate_counts!(denominator, numerator)
      validate_stratifiers!(stratifiers, denominator, numerator)
      improvement_notation ||= default_improvement_notation(measure)
      unless IMPROVEMENT_NOTATIONS.include?(improvement_notation)
        raise ArgumentError, "improvement_notation must be :increase or :decrease, got #{improvement_notation.inspect}"
      end

      period = ReportingPeriod.wrap(period)
      reference, numerator_clause, denominator_clause = measure_reference(measure)
      group = {
        population: [
          population_entry("denominator", denominator, denominator_clause),
          population_entry("numerator", numerator, numerator_clause)
        ]
      }
      # A zero denominator has no meaningful proportion: omit measureScore
      # entirely (the #rate reader projects an absent score as 0.0).
      group[:code] = { coding: [ { system: Definitions::FhirMeasure::CLAUSE_ID_SYSTEM, code: numerator_clause } ] } if numerator_clause
      group[:measureScore] = { value: (numerator.to_f / denominator).round(4) } if denominator.positive?
      group[:stratifier] = stratifiers.map { |entry| stratifier_entry(entry) } unless stratifiers.empty?

      attributes = {
        status: "complete",
        type: "summary",
        measure: reference,
        period: period.to_fhir_period,
        improvementNotation: {
          coding: [ { system: IMPROVEMENT_NOTATION_SYSTEM, code: improvement_notation.to_s } ]
        },
        group: [ group ]
      }
      attributes[:reporter] = { display: reporter_display } if reporter_display
      report = FHIR::MeasureReport.new(attributes)

      new(measure: measure, period: period, measure_report: report, care_gaps: care_gaps)
    end

    # [the MeasureReport's `measure`, the numerator clause id, the denominator clause id]: for a
    # measure that cites definition clauses, the generated FHIR Measure's canonical and version
    # ("<canonical>|<release>", rook#236), the one numerator clause it counts and the denominator
    # clause it counts (the instance's #denominator_clause when it responds, else the single cited
    # denominator); for one without citations, the id-based canonical and no clauses. Fails closed
    # when the citations do not name one topic in one release and one numerator, when the
    # denominator is not one of the cited denominators, and for a class that inherits its citations.
    def self.measure_reference(measure)
      all = measure.class.respond_to?(:citations) ? measure.class.citations : []
      if all.empty?
        inherited = measure.class.ancestors.drop(1).find { |a| a.respond_to?(:citations) && a.citations.any? }
        raise ArgumentError, "#{measure.class} cites no clauses of its own but #{inherited} does" if inherited

        return [ "#{MEASURE_CANONICAL_BASE}/#{measure.id}", nil, nil ]
      end

      citations = all.reject { |citation| citation.clause_id.start_with?("populations#") }

      unless measure.respond_to?(:definition_program)
        raise ArgumentError, "#{measure.class} cites definition clauses but has no definition_program"
      end

      slugs = citations.map { |citation| citation.clause_id.split("#", 2).first }.uniq
      releases = citations.map(&:release).uniq
      unless slugs.size == 1 && releases.size == 1
        raise ArgumentError,
              "#{measure.class} must cite one topic in one release, got topics #{slugs.inspect} " \
              "and releases #{releases.inspect}"
      end

      numerators = citations.map(&:clause_id).select { |id| id.split("#", 2).last.start_with?("numerator-") }
      raise ArgumentError, "#{measure.class} must cite exactly one numerator clause, got #{numerators.inspect}" unless numerators.size == 1

      reference = "#{Definitions::FhirMeasure.canonical(measure.definition_program, slugs.first)}|#{releases.first}"
      [ reference, numerators.first, denominator_clause(measure, citations) ]
    end
    private_class_method :measure_reference

    def self.denominator_clause(measure, citations)
      cited = citations.map(&:clause_id).select { |id| id.split("#", 2).last.start_with?("denominator-") }.uniq
      if measure.respond_to?(:denominator_clause)
        answer = measure.denominator_clause
        return answer if cited.include?(answer)

        raise ArgumentError,
              "#{measure.class} answers denominator clause #{answer.inspect}, not one of its cited #{cited.inspect}"
      end
      return cited.first if cited.size == 1

      raise ArgumentError,
            "#{measure.class} must cite exactly one denominator clause or answer #denominator_clause, got #{cited.inspect}"
    end
    private_class_method :denominator_clause

    def self.default_improvement_notation(measure)
      measure.respond_to?(:improvement_notation) ? measure.improvement_notation : :increase
    end
    private_class_method :default_improvement_notation

    def self.validate_counts!(denominator, numerator)
      unless denominator.is_a?(Integer) && denominator >= 0
        raise ArgumentError, "denominator must be a non-negative Integer, got #{denominator.inspect}"
      end
      unless numerator.is_a?(Integer) && numerator >= 0
        raise ArgumentError, "numerator must be a non-negative Integer, got #{numerator.inspect}"
      end
      raise ArgumentError, "numerator #{numerator} exceeds denominator #{denominator}" if numerator > denominator
    end
    private_class_method :validate_counts!

    def self.validate_stratifiers!(stratifiers, denominator, numerator)
      raise ArgumentError, "stratifiers must be an Array, got #{stratifiers.inspect}" unless stratifiers.is_a?(Array)

      codes = stratifiers.map do |entry|
        raise ArgumentError, "stratifier must be a Hash, got #{entry.inspect}" unless entry.is_a?(Hash)

        code = entry[:code]
        raise ArgumentError, "stratifier code must be a non-blank String, got #{code.inspect}" if blank?(code)

        strata = entry[:strata]
        raise ArgumentError, "stratifier #{code} strata must be a Hash, got #{strata.inspect}" unless strata.is_a?(Hash)

        strata.each { |key, counts| validate_stratum!(code, key, counts, denominator, numerator) }
        validate_strata_sums!(code, strata, denominator, numerator)
        code
      end
      duplicate = codes.find { |code| codes.count(code) > 1 }
      raise ArgumentError, "duplicate stratifier code #{duplicate.inspect}" if duplicate
    end
    private_class_method :validate_stratifiers!

    def self.validate_stratum!(code, key, counts, denominator, numerator)
      raise ArgumentError, "stratifier #{code} has a blank stratum key #{key.inspect}" if blank?(key)
      if code == Stratification::RACE_AIAN && !Stratification::RACE_AIAN_STRATA.include?(key)
        raise ArgumentError, "stratifier #{code} stratum #{key.inspect} is not one of " \
                             "#{Stratification::RACE_AIAN_STRATA.join(", ")}"
      end
      raise ArgumentError, "stratifier #{code} stratum #{key} counts must be a Hash" unless counts.is_a?(Hash)

      stratum_denominator = counts[:denominator]
      stratum_numerator = counts[:numerator]
      { denominator: stratum_denominator, numerator: stratum_numerator }.each do |name, count|
        next if count.is_a?(Integer) && count >= 0

        raise ArgumentError, "stratifier #{code} stratum #{key} #{name} must be a non-negative Integer, " \
                             "got #{count.inspect}"
      end
      if stratum_numerator > stratum_denominator
        raise ArgumentError, "stratifier #{code} stratum #{key} numerator #{stratum_numerator} " \
                             "exceeds its denominator #{stratum_denominator}"
      end
      if stratum_denominator > denominator
        raise ArgumentError, "stratifier #{code} stratum #{key} denominator #{stratum_denominator} " \
                             "exceeds the group denominator #{denominator}"
      end
      return unless stratum_numerator > numerator

      raise ArgumentError, "stratifier #{code} stratum #{key} numerator #{stratum_numerator} " \
                           "exceeds the group numerator #{numerator}"
    end
    private_class_method :validate_stratum!

    # A partition stratifier puts every group patient in exactly one stratum,
    # so its strata must add up to the group totals exactly. Any other
    # stratifier puts every group patient in at least one stratum, so its
    # strata must add up to at least the group totals.
    def self.validate_strata_sums!(code, strata, denominator, numerator)
      partition = Stratification::PARTITION_STRATIFIERS.include?(code)
      { denominator: denominator, numerator: numerator }.each do |name, group_count|
        strata_sum = strata.values.sum { |counts| counts[name] }
        if partition && strata_sum != group_count
          raise ArgumentError, "stratifier #{code} strata #{name}s sum to #{strata_sum}, " \
                               "not the group #{name} #{group_count}"
        end
        next unless strata_sum < group_count

        raise ArgumentError, "stratifier #{code} strata #{name}s sum to #{strata_sum}, " \
                             "short of the group #{name} #{group_count}: every group patient needs a stratum"
      end
    end
    private_class_method :validate_strata_sums!

    def self.blank?(value)
      !value.is_a?(String) || value.strip.empty?
    end
    private_class_method :blank?

    def self.stratifier_entry(entry)
      {
        code: [ { coding: [ { system: STRATIFIER_SYSTEM, code: entry[:code] } ] } ],
        stratum: entry[:strata].map do |key, counts|
          stratum = {
            value: { text: key },
            population: [
              population_entry("denominator", counts[:denominator], nil),
              population_entry("numerator", counts[:numerator], nil)
            ]
          }
          # As for the group: a zero denominator carries no measureScore.
          if counts[:denominator].positive?
            stratum[:measureScore] = { value: (counts[:numerator].to_f / counts[:denominator]).round(4) }
          end
          stratum
        end
      }
    end
    private_class_method :stratifier_entry

    def self.population_entry(code, count, clause_id)
      entry = { code: { coding: [ { system: MEASURE_POPULATION_SYSTEM, code: code } ] }, count: count }
      if clause_id
        entry[:extension] = [ { url: Definitions::FhirMeasure::CLAUSE_ID_EXTENSION, valueString: clause_id } ]
      end
      entry
    end
    private_class_method :population_entry

    # Wraps an already-built summary MeasureReport. The report must carry the
    # canonical shape the scalar readers project from: a group with integer
    # denominator and numerator population counts, and a measureScore whenever
    # the denominator is nonzero (a zero denominator legitimately omits the
    # score). Anything else raises ArgumentError — loudly, instead of the
    # readers silently coercing a wrong-shape report to 0 / 0.0.
    def initialize(measure:, period:, measure_report:, care_gaps: [])
      @measure = measure
      @period = period
      @measure_report = measure_report
      @care_gaps = care_gaps.freeze
      validate_report_shape!
    end

    attr_reader :measure, :period, :measure_report, :care_gaps

    alias_method :to_fhir, :measure_report

    def denominator
      population_count("denominator")
    end

    def numerator
      population_count("numerator")
    end

    # Proportion in 0.0..1.0, projected from the MeasureReport's measureScore.
    def rate
      group&.measureScore&.value.to_f
    end

    def rate_percent
      (rate * 100).round(1)
    end

    # Stratum counts for the stratifier coded +code+, projected from the
    # MeasureReport: { key => { denominator: Integer, numerator: Integer } }
    # in report order, or nil when the report has no such stratifier.
    def stratifier(code)
      entry = stratifier_entries.find { |stratifier| stratifier_code(stratifier) == code }
      return nil unless entry

      Array(entry.stratum).to_h do |stratum|
        [ stratum.value&.text,
          { denominator: stratum_count(stratum, "denominator"), numerator: stratum_count(stratum, "numerator") } ]
      end
    end

    # Stratifier codes in report order ([] when there are none).
    def stratifier_codes
      stratifier_entries.map { |stratifier| stratifier_code(stratifier) }
    end

    private

    def validate_report_shape!
      raise ArgumentError, "MeasureReport must have a group" if group.nil?

      %w[denominator numerator].each do |code|
        count = raw_population_count(code)
        unless count.is_a?(Integer)
          raise ArgumentError, "MeasureReport group must carry an integer #{code} population count"
        end
      end
      return unless population_count("denominator").positive?
      return unless group.measureScore&.value.nil?

      raise ArgumentError, "MeasureReport with a nonzero denominator must carry a measureScore"
    end

    def group
      measure_report.group.first
    end

    def stratifier_entries
      Array(group.stratifier)
    end

    def stratifier_code(stratifier)
      Array(stratifier.code).first&.coding&.first&.code
    end

    def stratum_count(stratum, code)
      Array(stratum.population).find do |entry|
        entry.code&.coding&.any? { |coding| coding.code == code }
      end&.count
    end

    def population_count(code)
      # Guaranteed an Integer by #validate_report_shape!.
      raw_population_count(code)
    end

    def raw_population_count(code)
      population = group&.population&.find do |entry|
        entry.code&.coding&.any? { |coding| coding.code == code }
      end
      population&.count
    end
  end
end
