# frozen_string_literal: true

require "test_helper"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each test then fails on the missing constant
end

# rook#158: a measure whose inputs no loaded source supplies is "could not
# determine" for the whole site. Its result never reads as a count, a rate,
# zero or nil, and its MeasureReport carries no population count or score,
# names each missing element in an extension, and keeps its improvement
# notation.
class Rook::MeasureResultCouldNotDetermineTest < Minitest::Test
  FakeMeasure = Struct.new(:id, :title)
  MISSING_ELEMENT_EXTENSION = "https://rook.lakeraven.com/fhir/StructureDefinition/could-not-determine-element"

  def setup
    @measure = FakeMeasure.new("cov-measure", "Coverage Measure")
    @period = Rook::ReportingPeriod.new(Date.new(2025, 1, 1), Date.new(2025, 12, 31))
  end

  def undetermined(measure: @measure, missing: %w[ihs-beneficiary-class lab-results])
    Rook::MeasureResult.could_not_determine(measure: measure, period: @period, missing_elements: missing)
  end

  def test_not_determined_error_is_a_standard_error
    assert_operator Rook::MeasureResult::NotDeterminedError, :<, StandardError
  end

  def test_answers_could_not_determine_with_its_missing_elements
    result = undetermined

    refute_predicate result, :determined?
    assert_predicate result, :could_not_determine?
    assert_equal %w[ihs-beneficiary-class lab-results], result.missing_elements
    assert_same @measure, result.measure
  end

  def test_care_gaps_raise_instead_of_reading_an_empty_worklist
    assert_raises(Rook::MeasureResult::NotDeterminedError) { undetermined.care_gaps }
  end

  def test_a_counted_result_answers_its_care_gaps
    gap = Rook::MeasureResult::CareGap.new(patient: Struct.new(:id).new("cov-p1"), reason: "Synthetic gap")
    counted = Rook::MeasureResult.from_counts(measure: @measure, period: @period, denominator: 2, numerator: 1, care_gaps: [ gap ])
    empty = Rook::MeasureResult.from_counts(measure: @measure, period: @period, denominator: 2, numerator: 2)

    assert_equal [ gap ], counted.care_gaps
    assert_equal [], empty.care_gaps
  end

  def test_the_could_not_determine_extension_is_in_rooks_fhir_namespace
    assert_equal MISSING_ELEMENT_EXTENSION, Rook::MeasureResult::COULD_NOT_DETERMINE_EXTENSION
    assert_equal Rook::Definitions::FhirMeasure::CLAUSE_ID_EXTENSION.sub(/[^\/]+\z/, ""),
      Rook::MeasureResult::COULD_NOT_DETERMINE_EXTENSION.sub(/[^\/]+\z/, "")
  end

  def test_counts_and_rates_raise_instead_of_reading_zero
    result = undetermined

    %i[denominator numerator rate rate_percent].each do |reader|
      assert_raises(Rook::MeasureResult::NotDeterminedError, reader.to_s) { result.public_send(reader) }
    end
  end

  def test_missing_elements_must_be_non_empty
    assert_raises(ArgumentError) { undetermined(missing: []) }
  end

  def test_missing_elements_must_be_canonical
    assert_raises(ArgumentError) { undetermined(missing: [ "cov-unknown-element" ]) }
    assert_raises(ArgumentError) { undetermined(missing: nil) }
  end

  def test_measure_report_is_an_error_summary_with_no_count_or_score
    report = undetermined.measure_report

    assert_instance_of FHIR::MeasureReport, report
    assert_equal "error", report.status
    assert_equal "summary", report.type
    assert_equal "#{Rook::MeasureResult::MEASURE_CANONICAL_BASE}/cov-measure", report.measure
    assert_equal "2025-01-01", report.period.start
    assert_equal "2025-12-31", report.period.end
    Array(report.group).each do |group|
      assert_nil group.measureScore, "a could-not-determine group carries a measureScore"
      Array(group.population).each do |population|
        assert_nil population.count, "a could-not-determine population carries a count"
      end
    end
  end

  def test_measure_report_names_each_missing_element_in_an_extension_in_order
    missing = %w[ihs-beneficiary-class allergies pregnancy-status]
    result = undetermined(missing: missing)
    extensions = Array(result.measure_report.extension).select { |ext| ext.url == MISSING_ELEMENT_EXTENSION }

    assert_equal missing, result.missing_elements
    assert_equal missing, extensions.map(&:valueString)
  end

  def test_measure_report_has_one_extension_for_a_single_missing_element
    extensions = Array(undetermined(missing: [ "lab-results" ]).measure_report.extension)

    assert_equal [ [ MISSING_ELEMENT_EXTENSION, "lab-results" ] ], extensions.map { |ext| [ ext.url, ext.valueString ] }
  end

  def test_a_counted_measure_report_has_no_missing_element_extension
    counted = Rook::MeasureResult.from_counts(measure: @measure, period: @period, denominator: 4, numerator: 1)

    assert_empty Array(counted.measure_report.extension).select { |ext| ext.url == MISSING_ELEMENT_EXTENSION }
  end

  def test_measure_report_keeps_the_improvement_notation_a_counted_result_would
    [ @measure, Rook::Crs::Measures::PoorGlycemicControl.new ].each do |measure|
      counted = Rook::MeasureResult.from_counts(measure: measure, period: @period, denominator: 4, numerator: 1)
      notation = undetermined(measure: measure).measure_report.improvementNotation

      refute_nil notation, measure.id
      assert_equal counted.measure_report.improvementNotation.coding.map { |c| [ c.system, c.code ] },
        notation.coding.map { |c| [ c.system, c.code ] }, measure.id
    end
    assert_equal "decrease",
      undetermined(measure: Rook::Crs::Measures::PoorGlycemicControl.new).measure_report.improvementNotation.coding.first.code
  end

  def test_to_fhir_is_the_measure_report
    result = undetermined
    assert_same result.measure_report, result.to_fhir
  end

  def test_measure_report_cites_the_same_measure_a_counted_result_would
    measure = Rook::Crs::Measures::PoorGlycemicControl.new
    counted = Rook::MeasureResult.from_counts(measure: measure, period: @period, denominator: 4, numerator: 1)
    result = undetermined(measure: measure)

    assert_equal counted.measure_report.measure, result.measure_report.measure
    assert_equal counted.measure_report.period.start, result.measure_report.period.start
    assert_equal counted.measure_report.period.end, result.measure_report.period.end
  end

  def test_a_counted_result_is_determined
    result = Rook::MeasureResult.from_counts(measure: @measure, period: @period, denominator: 20, numerator: 8)

    assert_predicate result, :determined?
    refute_predicate result, :could_not_determine?
    assert_equal [], result.missing_elements
    assert_equal 20, result.denominator
    assert_in_delta 0.40, result.rate, 0.0001
  end
end
