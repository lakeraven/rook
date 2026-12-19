# frozen_string_literal: true

require "test_helper"
require "json"
require "rook/crs/measures"
require "rook/crs/national_gpra_report"
require "rook/demo"

# A MeasureReport names its denominator stratum (rook#236, round 2): for a measure that cites
# definition clauses, the report's denominator population carries the clause id of the
# denominator it counts, and its numerator population the numerator clause id, as the
# FhirMeasure::CLAUSE_ID_EXTENSION extension. The denominator clause is the instance's
# #denominator_clause when it answers one, else the class's single cited denominator; anything
# else fails closed. Demo measures carry no extension. All counts here are synthetic.
class Rook::MeasureResultDenominatorClauseTest < Minitest::Test
  CLAUSE_ID_EXTENSION = "https://rook.lakeraven.com/fhir/StructureDefinition/definition-clause-id"
  FHIR_DIR = File.expand_path("../../definitions/ihs-crs/26.0/fhir", __dir__)
  M = Rook::Crs::Measures

  def setup
    @period = Rook::ReportingPeriod.new(Date.new(2025, 7, 1), Date.new(2026, 6, 30))
  end

  def report_for(measure, denominator: 10, numerator: 4)
    Rook::MeasureResult.from_counts(measure: measure, period: @period, denominator: denominator,
                                    numerator: numerator).measure_report
  end

  def population(report, code)
    found = report.group.first.population.find { |p| p.code&.coding&.any? { |c| c.code == code } }
    refute_nil found, "the report has no #{code} population"
    found
  end

  def extensions(report, code) = Array(population(report, code).extension).map(&:to_hash)

  def clause_extension(clause_id) = [ { "url" => CLAUSE_ID_EXTENSION, "valueString" => clause_id } ]

  def assert_clauses(report, denominator, numerator, why)
    assert_equal clause_extension(denominator), extensions(report, "denominator"), "#{why}: denominator clause"
    assert_equal clause_extension(numerator), extensions(report, "numerator"), "#{why}: numerator clause"
  end

  # The single clause id an extension list carries, failing when there is not exactly one.
  def clause_id_of(report, code, why)
    found = extensions(report, code).select { |e| e["url"] == CLAUSE_ID_EXTENSION }
    assert_equal 1, found.size, "#{why}: the #{code} population carries one clause id extension: #{found.inspect}"
    found.first["valueString"]
  end

  def committed_measures
    paths = Dir.glob(File.join(FHIR_DIR, "*.json")).sort
    assert_equal 26, paths.size, "definitions/ihs-crs/26.0/fhir/ holds 26 Measures"
    paths.to_h do |path|
      measure = JSON.parse(File.read(path, encoding: "UTF-8"))
      [ "#{measure['url']}|#{measure['version']}", measure ]
    end
  end

  def registry_instances
    report = Rook::Crs::NationalGpraReport
    registries = %i[MEASURES DENTAL_MEASURES INFLUENZA_MEASURES].map { |name| report.const_get(name) }
    instances = registries.flat_map { |registry| registry.map { |label, build| [ label, build.call ] } }
    assert instances.size >= 12, "the NationalGpraReport registries hold too few measures: #{instances.size}"
    instances
  end

  def population_clause(population)
    Array(population["extension"]).find { |e| e["url"] == CLAUSE_ID_EXTENSION }&.fetch("valueString")
  end

  def population_code(population) = population.dig("code", "coding", 0, "code")

  # Synthetic measure classes that cite clauses of a made-up topic.
  class SyntheticCited < Rook::MeasureDefinition
    def id = "synthetic-cited"
    def title = "Synthetic Cited"
    def definition_program = "ihs-crs"
  end

  class SyntheticNoDenominator < SyntheticCited
    implements "topic-a#numerator-1", release: "26.0"
  end

  class SyntheticTwoDenominators < SyntheticCited
    implements "topic-a#denominator-1", release: "26.0"
    implements "topic-a#denominator-2", release: "26.0"
    implements "topic-a#numerator-1", release: "26.0"
  end

  class SyntheticAnsweredDenominator < SyntheticCited
    implements "topic-a#denominator-1", release: "26.0"
    implements "topic-a#denominator-2", release: "26.0"
    implements "topic-a#numerator-1", release: "26.0"

    def initialize(clause:, **options)
      super(**options)
      @clause = clause
    end

    def denominator_clause = @clause
  end

  class SyntheticAnswerOnOneDenominator < SyntheticCited
    implements "topic-a#denominator-1", release: "26.0"
    implements "topic-a#numerator-1", release: "26.0"

    def denominator_clause = "topic-a#denominator-9"
  end

  # --- the stratum's denominator clause --------------------------------------

  def test_influenza_strata_report_their_own_denominator_clause
    expected = { pediatric: "influenza#denominator-3", adult: "influenza#denominator-4",
                 elderly: "influenza#denominator-5" }
    expected.each do |stratum, clause_id|
      report = report_for(M::InfluenzaImmunization.new(stratum: stratum))
      assert_clauses(report, clause_id, "influenza#numerator-1", "influenza #{stratum}")
    end
  end

  def test_depression_screening_strata_report_their_own_denominator_clause
    assert_clauses(report_for(M::DepressionScreening.new(age_range: 12..17, stratum_label: "12-17")),
                   "depression-screening#denominator-3", "depression-screening#numerator-1", "depression 12-17")
    assert_clauses(report_for(M::DepressionScreening.new(age_range: 18.., stratum_label: "18+")),
                   "depression-screening#denominator-4", "depression-screening#numerator-1", "depression 18+")
  end

  def test_depression_screening_with_another_age_range_raises_naming_the_class
    [ 0..11, 12..64, 18..64, 65.. ].each do |range|
      measure = M::DepressionScreening.new(age_range: range, stratum_label: "synthetic")
      error = assert_raises(ArgumentError, "age_range #{range.inspect}") { report_for(measure) }
      assert_includes error.message, "DepressionScreening"
    end
  end

  def test_a_single_denominator_measure_reports_its_cited_denominator
    assert_clauses(report_for(M::PoorGlycemicControl.new), "diabetes-glycemic-control#denominator-1",
                   "diabetes-glycemic-control#numerator-2", "poor glycemic control")
    assert_clauses(report_for(M::GoodGlycemicControl.new), "diabetes-glycemic-control#denominator-1",
                   "diabetes-glycemic-control#numerator-4", "good glycemic control")
  end

  def test_an_instance_answer_among_the_cited_denominators_is_used
    report = report_for(SyntheticAnsweredDenominator.new(clause: "topic-a#denominator-2"))
    assert_clauses(report, "topic-a#denominator-2", "topic-a#numerator-1", "instance answer")
  end

  # --- fail closed ------------------------------------------------------------

  def test_no_cited_denominator_raises_naming_the_class
    error = assert_raises(ArgumentError) { report_for(SyntheticNoDenominator.new) }
    assert_includes error.message, "SyntheticNoDenominator"
  end

  def test_two_cited_denominators_without_an_instance_answer_raise_naming_the_class
    error = assert_raises(ArgumentError) { report_for(SyntheticTwoDenominators.new) }
    assert_includes error.message, "SyntheticTwoDenominators"
  end

  def test_an_instance_answer_not_among_the_cited_denominators_raises_naming_the_class
    [ "topic-a#denominator-3", "topic-b#denominator-1", "topic-a#numerator-1", nil ].each do |clause|
      error = assert_raises(ArgumentError, clause.inspect) { report_for(SyntheticAnsweredDenominator.new(clause: clause)) }
      assert_includes error.message, "SyntheticAnsweredDenominator"
    end
    error = assert_raises(ArgumentError) { report_for(SyntheticAnswerOnOneDenominator.new) }
    assert_includes error.message, "SyntheticAnswerOnOneDenominator"
  end

  # --- every registered CRS measure matches a group of its committed Measure ---

  def test_every_registered_crs_measure_names_clauses_of_one_group_of_its_measure
    by_reference = committed_measures
    registry_instances.each do |label, measure|
      why = "#{label} (#{measure.id})"
      report = report_for(measure)
      committed = by_reference.fetch(report.measure) { flunk "#{why}: no committed Measure #{report.measure}" }
      code = report.group.first.code&.to_hash
      refute_nil code, "#{why}: the report group carries no code"
      groups = committed.fetch("group").select { |group| group["code"] == code }
      assert_equal 1, groups.size, "#{why}: group code #{code.inspect} names one Measure group"
      populations = groups.first.fetch("population")
      %w[denominator numerator].each do |kind|
        clause_id = clause_id_of(report, kind, why)
        matching = populations.select { |p| population_code(p) == kind && population_clause(p) == clause_id }
        assert_equal 1, matching.size, "#{why}: #{kind} clause #{clause_id} is a #{kind} population of that group"
      end
    end
  end

  # --- demo measures and counts --------------------------------------------------

  def test_demo_report_populations_carry_no_extension
    report = report_for(Rook::Demo::Measures::DiabetesHbA1cPoorControl.new)
    assert_empty extensions(report, "denominator")
    assert_empty extensions(report, "numerator")
  end

  def test_counts_and_scores_are_unchanged_for_a_stratum
    result = Rook::MeasureResult.from_counts(measure: M::InfluenzaImmunization.new(stratum: :adult),
                                             period: @period, denominator: 8, numerator: 6)
    assert_equal 8, result.denominator
    assert_equal 6, result.numerator
    assert_in_delta 0.75, result.rate, 0.0001
    assert_equal 8, population(result.measure_report, "denominator").count
    assert_equal 6, population(result.measure_report, "numerator").count
  end

  def test_a_zero_denominator_still_omits_the_score_and_names_the_clauses
    report = report_for(M::InfluenzaImmunization.new(stratum: :elderly), denominator: 0, numerator: 0)
    assert_nil report.group.first.measureScore
    assert_clauses(report, "influenza#denominator-5", "influenza#numerator-1", "zero denominator")
  end
end
