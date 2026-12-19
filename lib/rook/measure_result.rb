# frozen_string_literal: true

require "fhir_models"
require "rook/reporting_period"
require "rook/source_coverage"
require "rook/definitions/fhir_measure"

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
  # The care-gap worklist rides alongside as CareGap entries (patient +
  # human-readable reason) on the Ruby object only. The summary MeasureReport
  # stays clean of subject-level data (mrt-2); patient-level evidence will
  # land later as a proper subject-list MeasureReport (rook#92).
  #
  # A measure whose inputs no loaded source supplies is "could not
  # determine" (rook#158): built by .could_not_determine, it names its
  # +missing_elements+ (Rook::SourceCoverage::ELEMENTS ids) and its
  # MeasureReport has status "error", no population count or measureScore,
  # one COULD_NOT_DETERMINE_EXTENSION per missing element, and the
  # improvementNotation a counted result would carry. Its #denominator, #numerator, #rate, #rate_percent and
  # #care_gaps raise NotDeterminedError, never 0, 0.0, nil or an empty worklist.
  class MeasureResult
    # Raised when a count, rate or care-gap worklist is read from a
    # could-not-determine result.
    class NotDeterminedError < StandardError; end

    MEASURE_POPULATION_SYSTEM = Definitions::FhirMeasure::MEASURE_POPULATION_SYSTEM
    IMPROVEMENT_NOTATION_SYSTEM = "http://terminology.hl7.org/CodeSystem/measure-improvement-notation"
    IMPROVEMENT_NOTATIONS = %i[increase decrease].freeze
    MEASURE_CANONICAL_BASE = Definitions::FhirMeasure::CANONICAL_BASE
    # A could-not-determine MeasureReport names each missing element in one
    # of these (valueString: the Rook::SourceCoverage::ELEMENTS id).
    COULD_NOT_DETERMINE_EXTENSION = "https://rook.lakeraven.com/fhir/StructureDefinition/could-not-determine-element"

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
    # The signature will grow — exclusions, initial-population, stratifiers,
    # and external measure canonicals are tracked in rook#59/#92.
    #
    # +improvement_notation+ defaults from the measure's own declaration
    # (#improvement_notation, when the measure responds to it), falling back
    # to :increase; an explicit argument overrides the measure.
    #
    # +reporter_display+ (optional) names the reporting organization — e.g. a
    # clinic label or a consortium label — as MeasureReport.reporter (a
    # display-only Organization-style Reference), so reports for the same
    # measure and period from different reporters stay distinguishable.
    def self.from_counts(measure:, period:, denominator:, numerator:, care_gaps: [],
      improvement_notation: nil, reporter_display: nil)
      validate_counts!(denominator, numerator)
      improvement_notation = resolve_improvement_notation(measure, improvement_notation)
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

      attributes = {
        status: "complete",
        type: "summary",
        measure: reference,
        period: period.to_fhir_period,
        improvementNotation: improvement_notation_concept(improvement_notation),
        group: [ group ]
      }
      attributes[:reporter] = { display: reporter_display } if reporter_display
      report = FHIR::MeasureReport.new(attributes)

      new(measure: measure, period: period, measure_report: report, care_gaps: care_gaps)
    end

    # The result of a measure that cannot be determined for the whole site
    # because no loaded source supplies +missing_elements+ (a non-empty Array
    # of Rook::SourceCoverage::ELEMENTS ids). Its MeasureReport cites the
    # measure, period and improvementNotation a counted result would (the
    # measure's default, else :increase), with status "error", no count or
    # score, and one COULD_NOT_DETERMINE_EXTENSION per missing element, in
    # ELEMENTS order.
    def self.could_not_determine(measure:, period:, missing_elements:)
      missing_elements = validate_missing_elements!(missing_elements)
      improvement_notation = resolve_improvement_notation(measure, nil)
      period = ReportingPeriod.wrap(period)
      reference, numerator_clause, denominator_clause = measure_reference(measure)
      group = {
        population: [
          population_entry("denominator", nil, denominator_clause),
          population_entry("numerator", nil, numerator_clause)
        ].map { |entry| entry.except(:count) }
      }
      group[:code] = { coding: [ { system: Definitions::FhirMeasure::CLAUSE_ID_SYSTEM, code: numerator_clause } ] } if numerator_clause
      report = FHIR::MeasureReport.new(
        extension: missing_elements.map { |element| { url: COULD_NOT_DETERMINE_EXTENSION, valueString: element } },
        status: "error",
        type: "summary",
        measure: reference,
        period: period.to_fhir_period,
        improvementNotation: improvement_notation_concept(improvement_notation),
        group: [ group ]
      )

      new(measure: measure, period: period, measure_report: report, missing_elements: missing_elements)
    end

    # +missing_elements+ in Rook::SourceCoverage::ELEMENTS order; raises
    # ArgumentError unless it is a non-empty Array of element ids.
    def self.validate_missing_elements!(missing_elements)
      unless missing_elements.is_a?(Array) && !missing_elements.empty?
        raise ArgumentError, "missing_elements must be a non-empty Array, got #{missing_elements.inspect}"
      end

      SourceCoverage.ordered(missing_elements)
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

    def self.resolve_improvement_notation(measure, improvement_notation)
      improvement_notation ||= measure.respond_to?(:improvement_notation) ? measure.improvement_notation : :increase
      return improvement_notation if IMPROVEMENT_NOTATIONS.include?(improvement_notation)

      raise ArgumentError, "improvement_notation must be :increase or :decrease, got #{improvement_notation.inspect}"
    end
    private_class_method :resolve_improvement_notation

    def self.improvement_notation_concept(improvement_notation)
      { coding: [ { system: IMPROVEMENT_NOTATION_SYSTEM, code: improvement_notation.to_s } ] }
    end
    private_class_method :improvement_notation_concept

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
    #
    # With non-empty +missing_elements+ the result could not be determined:
    # the report must instead have status "error", carry no population
    # count and no measureScore, and name exactly +missing_elements+, in
    # order, in COULD_NOT_DETERMINE_EXTENSION extensions; +care_gaps+ must be
    # empty. A counted report carries no such extension.
    def initialize(measure:, period:, measure_report:, care_gaps: [], missing_elements: [])
      @measure = measure
      @period = period
      @measure_report = measure_report
      @care_gaps = care_gaps.freeze
      if missing_elements.is_a?(Array) && missing_elements.empty?
        @missing_elements = [].freeze
        validate_report_shape!
      else
        @missing_elements = MeasureResult.validate_missing_elements!(missing_elements).freeze
        validate_undetermined_shape!
      end
    end

    attr_reader :measure, :period, :measure_report, :missing_elements

    alias_method :to_fhir, :measure_report

    def could_not_determine?
      !@missing_elements.empty?
    end

    def determined?
      !could_not_determine?
    end

    def denominator
      ensure_determined!
      population_count("denominator")
    end

    def numerator
      ensure_determined!
      population_count("numerator")
    end

    # Proportion in 0.0..1.0, projected from the MeasureReport's measureScore.
    def rate
      ensure_determined!
      group&.measureScore&.value.to_f
    end

    def rate_percent
      (rate * 100).round(1)
    end

    # The care-gap worklist; an undetermined result has no worklist to read.
    def care_gaps
      ensure_determined!
      @care_gaps
    end

    private

    def ensure_determined!
      return if determined?

      raise NotDeterminedError,
            "could not determine #{measure_name}: no loaded source supplies " \
            "#{@missing_elements.map { |element| SourceCoverage::ELEMENTS.fetch(element) }.join(', ')}"
    end

    def measure_name
      measure.respond_to?(:title) ? measure.title : measure.to_s
    end

    def validate_undetermined_shape!
      raise ArgumentError, "a could-not-determine result carries no care gaps" unless @care_gaps.empty?
      raise ArgumentError, "a could-not-determine MeasureReport must have status error" unless measure_report.status == "error"
      unless missing_element_extension_values == @missing_elements
        raise ArgumentError, "a could-not-determine MeasureReport must name each missing element, in order, " \
                             "in a #{COULD_NOT_DETERMINE_EXTENSION} extension"
      end

      Array(measure_report.group).each do |entry|
        raise ArgumentError, "a could-not-determine MeasureReport carries no measureScore" unless entry.measureScore.nil?
        next if Array(entry.population).all? { |population| population.count.nil? }

        raise ArgumentError, "a could-not-determine MeasureReport carries no population count"
      end
    end

    def validate_report_shape!
      raise ArgumentError, "MeasureReport must have a group" if group.nil?
      unless missing_element_extension_values.empty?
        raise ArgumentError, "a counted MeasureReport carries no #{COULD_NOT_DETERMINE_EXTENSION} extension"
      end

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

    def missing_element_extension_values
      Array(measure_report.extension).select { |ext| ext.url == COULD_NOT_DETERMINE_EXTENSION }.map(&:valueString)
    end

    def group
      measure_report.group.first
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
