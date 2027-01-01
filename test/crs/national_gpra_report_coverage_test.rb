# frozen_string_literal: true

require "fileutils"
require "test_helper"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each test then fails on the missing constant
end

# rook#158: with a coverage report, a measure that needs an element no loaded
# source supplies is "could not determine" for the whole site: never a rate,
# a zero, or "not met". Covered measures evaluate exactly as without
# coverage. Runs over the synthetic parity population.
class Rook::Crs::NationalGpraReportCoverageTest < Minitest::Test
  REPORT = Rook::Crs::NationalGpraReport
  NO_A1C = "diabetic patients without a documented A1c"
  GLYCEMIC = [ "Poor Glycemic Control", "Good Glycemic Control" ].freeze
  CANONICAL_LABELS = (REPORT::MEASURES.keys - REPORT::PARITY_LABEL_ALIASES.keys).freeze
  ALL_LABELS = (CANONICAL_LABELS + REPORT::DENTAL_MEASURES.keys + REPORT::INFLUENZA_MEASURES.keys).freeze
  SITE = Rook::SourceDescriptor.new(id: "cov-site", platform: :rpms, channel: :primary_fhir)

  def setup
    population = ParityHarness::ParityPopulation.load
    @root = Dir.mktmpdir
    feeds = ParityHarness::PopulationRenderer.new(population).render("rpms", root: @root)
    @resources = Rook::Ingest.load(*feeds)
    @period = population.period
    @baseline = REPORT.new(resources: @resources, period: @period)
  end

  def teardown
    FileUtils.rm_rf(@root) if @root
  end

  def not_determined
    Rook::MeasureResult::NotDeterminedError
  end

  def elements
    Rook::SourceCoverage::ELEMENTS.keys
  end

  def coverage_without(*missing)
    source = Rook::SourceCoverage::Source.new(descriptor: SITE, elements: elements - missing, loaded: true)
    Rook::SourceCoverage.new([ source ])
  end

  def report_with(coverage)
    REPORT.new(resources: @resources, period: @period, coverage: coverage)
  end

  def by_label(report, results)
    results.to_h { |result| [ report.parity_label(result), result ] }
  end

  def coverage_reasons(report)
    report.incomplete_reasons.select { |reason| reason.include?(": no loaded source supplies ") }
  end

  def assert_same_counts(expected, actual, label)
    assert_predicate actual, :determined?, label
    assert_equal expected.numerator, actual.numerator, label
    assert_equal expected.denominator, actual.denominator, label
    assert_in_delta expected.rate, actual.rate, 0.00001, label
  end

  # --- constructor ----------------------------------------------------------

  def test_coverage_must_be_a_source_coverage
    assert_kind_of REPORT, report_with(coverage_without)
    assert_raises(ArgumentError) { REPORT.new(resources: @resources, period: @period, coverage: {}) }
    assert_raises(ArgumentError) { REPORT.new(resources: @resources, period: @period, coverage: [ SITE ]) }
  end

  def test_coverage_reads_back_and_is_nil_when_not_given
    coverage = coverage_without
    assert_same coverage, report_with(coverage).coverage
    assert_nil @baseline.coverage
    assert_nil REPORT.new(resources: @resources, period: @period, coverage: nil).coverage
  end

  # --- full coverage --------------------------------------------------------

  def test_full_coverage_evaluates_every_measure_exactly_as_without_coverage
    report = report_with(coverage_without)

    @baseline.results.zip(report.results).each { |base, result| assert_same_counts(base, result, result.measure.id) }
    @baseline.dental_results.zip(report.dental_results).each { |base, result| assert_same_counts(base, result, result.measure.id) }
    @baseline.influenza_results.zip(report.influenza_results).each { |base, result| assert_same_counts(base, result, result.measure.id) }
    assert_equal @baseline.memberships, report.memberships
    assert_equal @baseline.complete?, report.complete?
    assert_equal @baseline.incomplete_reasons, report.incomplete_reasons
    assert_equal @baseline.patient_list(NO_A1C).map(&:id), report.patient_list(NO_A1C).map(&:id)
  end

  # --- one element missing --------------------------------------------------

  def test_without_lab_results_glycemic_control_could_not_be_determined
    report = report_with(coverage_without("lab-results"))
    results = by_label(report, report.results)

    GLYCEMIC.each do |label|
      result = results.fetch(label)
      assert_predicate result, :could_not_determine?, label
      assert_equal [ "lab-results" ], result.missing_elements, label
      assert_raises(not_determined, label) { result.rate }
      assert_raises(not_determined, label) { result.denominator }
    end
  end

  def test_without_lab_results_every_other_measure_is_evaluated_as_today
    report = report_with(coverage_without("lab-results"))
    results = by_label(report, report.results)
    base = by_label(@baseline, @baseline.results)

    (CANONICAL_LABELS - GLYCEMIC).each { |label| assert_same_counts(base.fetch(label), results.fetch(label), label) }
    @baseline.dental_results.zip(report.dental_results).each { |b, r| assert_same_counts(b, r, r.measure.id) }
    @baseline.influenza_results.zip(report.influenza_results).each { |b, r| assert_same_counts(b, r, r.measure.id) }
  end

  def test_could_not_determine_results_keep_their_place_in_results
    report = report_with(coverage_without("lab-results"))

    assert_equal @baseline.results.map { |r| r.measure.id }, report.results.map { |r| r.measure.id }
  end

  def test_membership_queries_raise_for_an_undetermined_measure
    report = report_with(coverage_without("lab-results"))
    patient_id = @baseline.patient_list(NO_A1C).first&.id || "rpms-rp015"

    [ "Poor Glycemic Control", "Diabetes: Glycemic Control", "Good Glycemic Control" ].each do |label|
      assert_raises(not_determined, label) { report.in_denominator?(patient_id, label) }
      assert_raises(not_determined, label) { report.in_numerator?(patient_id, label) }
    end
  end

  def test_membership_queries_still_answer_for_a_covered_measure
    report = report_with(coverage_without("lab-results"))
    label = "Controlling High Blood Pressure"
    ids = @baseline.memberships.fetch(label).fetch(:denominator)

    ids.each { |id| assert report.in_denominator?(id, label), id }
  end

  def test_memberships_map_an_undetermined_label_to_its_missing_elements
    report = report_with(coverage_without("lab-results"))
    memberships = report.memberships

    assert_equal @baseline.memberships.keys, memberships.keys
    GLYCEMIC.each do |label|
      assert_equal({ could_not_determine: [ "lab-results" ] }, memberships.fetch(label), label)
    end
    (CANONICAL_LABELS - GLYCEMIC).each do |label|
      assert_equal @baseline.memberships.fetch(label), memberships.fetch(label), label
    end
  end

  def test_no_a1c_patient_list_raises_when_glycemic_control_is_undetermined
    report = report_with(coverage_without("lab-results"))

    assert_raises(not_determined) { report.patient_list(NO_A1C) }
    assert_raises(not_determined) { report.on_patient_list?("rpms-rp015", NO_A1C) }
  end

  def test_without_lab_results_the_report_is_incomplete_with_one_reason_per_measure
    report = report_with(coverage_without("lab-results"))

    refute_predicate report, :complete?
    assert_equal [
      "could not determine Poor Glycemic Control: no loaded source supplies lab results",
      "could not determine Good Glycemic Control: no loaded source supplies lab results"
    ], coverage_reasons(report)
  end

  def test_without_procedures_every_dental_measure_could_not_be_determined
    report = report_with(coverage_without("procedures"))

    report.dental_results.zip(REPORT::DENTAL_MEASURES.keys).each do |result, label|
      assert_predicate result, :could_not_determine?, label
      assert_includes result.missing_elements, "procedures", label
      assert_raises(not_determined, label) { report.in_denominator?("rpms-rp001", label) }
    end
  end

  def test_without_immunizations_influenza_could_not_be_determined_and_its_lists_raise
    report = report_with(coverage_without("immunizations"))

    report.influenza_results.zip(REPORT::INFLUENZA_MEASURES.keys).each do |result, label|
      assert_predicate result, :could_not_determine?, label
      assert_includes result.missing_elements, "immunizations", label
      assert_raises(not_determined, label) { report.in_numerator?("rpms-rp001", label) }
    end
    REPORT::INFLUENZA_PATIENT_LISTS.each do |list|
      assert_raises(not_determined, list) { report.patient_list(list) }
    end
  end

  # --- site-wide readers of an undetermined measure ---------------------------

  INFLUENZA_READERS = %i[influenza_undetermined_age_patients undetermined_influenza_records unclassified_immunizations].freeze

  def assert_readers_answer_as_baseline(report, readers)
    readers.each { |reader| assert_equal @baseline.public_send(reader), report.public_send(reader), reader.to_s }
  end

  def test_unresolved_bp_readings_raises_when_blood_pressure_is_undetermined
    %w[vital-signs pregnancy-status].each do |missing|
      report = report_with(coverage_without(missing))
      result = by_label(report, report.results).fetch("Controlling High Blood Pressure")

      assert_predicate result, :could_not_determine?, missing
      assert_raises(not_determined, missing) { report.unresolved_bp_readings }
    end
  end

  def test_unresolved_bp_readings_answers_when_blood_pressure_is_determined
    assert_readers_answer_as_baseline(report_with(coverage_without("lab-results")), [ :unresolved_bp_readings ])
    assert_readers_answer_as_baseline(report_with(coverage_without), [ :unresolved_bp_readings ])
    assert_readers_answer_as_baseline(report_with(nil), [ :unresolved_bp_readings ])
  end

  def test_influenza_readers_raise_when_influenza_is_undetermined
    %w[immunizations allergies].each do |missing|
      report = report_with(coverage_without(missing))

      assert(report.influenza_results.any?(&:could_not_determine?), missing)
      INFLUENZA_READERS.each do |reader|
        assert_raises(not_determined, "#{reader} without #{missing}") { report.public_send(reader) }
      end
    end
  end

  def test_influenza_readers_answer_with_full_coverage_and_without_coverage
    assert_readers_answer_as_baseline(report_with(coverage_without), INFLUENZA_READERS)
    assert_readers_answer_as_baseline(report_with(nil), INFLUENZA_READERS)
    assert_readers_answer_as_baseline(report_with(coverage_without("lab-results")), INFLUENZA_READERS)
  end

  def test_undetermined_dental_records_raises_when_any_dental_measure_is_undetermined
    report = report_with(coverage_without("screenings"))
    dental = report.dental_results.zip(REPORT::DENTAL_MEASURES.keys)

    assert(dental.any? { |result, _| result.could_not_determine? }, "no dental measure is undetermined")
    assert(dental.any? { |result, _| result.determined? }, "every dental measure is undetermined")
    assert_raises(not_determined) { report.undetermined_dental_records }
    assert_raises(not_determined) { report_with(coverage_without("procedures")).undetermined_dental_records }
  end

  def test_undetermined_dental_records_answers_with_full_coverage_and_without_coverage
    assert_readers_answer_as_baseline(report_with(coverage_without), [ :undetermined_dental_records ])
    assert_readers_answer_as_baseline(report_with(nil), [ :undetermined_dental_records ])
  end

  # --- registration elements missing -----------------------------------------

  def test_reasons_name_each_measure_once_in_report_order_with_element_labels
    report = report_with(coverage_without("ihs-beneficiary-class", "lab-results"))

    expected = ALL_LABELS.map do |label|
      missing = GLYCEMIC.include?(label) ? "IHS beneficiary classification, lab results" : "IHS beneficiary classification"
      "could not determine #{label}: no loaded source supplies #{missing}"
    end
    refute_predicate report, :complete?
    assert_equal expected, coverage_reasons(report)
    assert_includes report.incomplete_reasons,
      "could not determine Poor Glycemic Control: no loaded source supplies IHS beneficiary classification, lab results"
  end

  def test_missing_elements_are_in_elements_order
    report = report_with(coverage_without("lab-results", "ihs-beneficiary-class"))
    result = by_label(report, report.results).fetch("Poor Glycemic Control")

    assert_equal %w[ihs-beneficiary-class lab-results], result.missing_elements
  end

  # --- no source at all -------------------------------------------------------

  def test_no_source_at_all_leaves_every_measure_could_not_be_determined
    report = report_with(Rook::SourceCoverage.new([]))
    all = report.results + report.dental_results + report.influenza_results
    order = elements

    assert_equal ALL_LABELS.size, all.size
    all.each do |result|
      assert_predicate result, :could_not_determine?, result.measure.id
      missing = result.missing_elements
      assert_empty %w[patient-demographics ihs-beneficiary-class gpra-community encounters] - missing, result.measure.id
      assert_equal missing.sort_by { |element| order.index(element) }, missing, result.measure.id
      assert_raises(not_determined, result.measure.id) { result.rate }
    end
    refute_predicate report, :complete?
    assert_equal ALL_LABELS.size, coverage_reasons(report).size
  end

  def test_a_failed_source_counts_as_supplying_nothing
    failed = Rook::SourceCoverage::Source.new(descriptor: SITE, elements: elements, loaded: false)
    report = report_with(Rook::SourceCoverage.new([ failed ]))

    report.results.each { |result| assert_predicate result, :could_not_determine?, result.measure.id }
    assert_raises(not_determined) { report.patient_list(NO_A1C) }
  end
end
