# frozen_string_literal: true

require "test_helper"
require "date"

# Monthly measure trend against a clinic's own baseline (rook#124). Each month
# end is evaluated over its trailing 12 months through MeasureDefinition#evaluate
# and compared with the baseline in percentage points. A month (or baseline)
# with an empty denominator has an unknown rate: nil, never 0% and never carried
# forward. All data is synthetic.
class Rook::MeasureTrendTest < Minitest::Test
  # Synthetic patient: eligible for the denominator when +eligible_on+ falls in
  # the period; in the numerator when also +controlled+.
  TrendPatient = Struct.new(:id, :name, :eligible_on, :controlled, keyword_init: true)

  # Test-only measure whose rates fall out of real evaluation over dated facts.
  class SyntheticControlMeasure < Rook::MeasureDefinition
    def id = "synthetic-trend-control"
    def title = "Synthetic Trend Control"
    def interpretation = "Higher is better. Numerator = controlled eligible patients."

    def in_denominator?(patient, period)
      period.cover?(patient.eligible_on)
    end

    def in_numerator?(patient, _period)
      patient.controlled == true
    end

    def care_gap?(patient, period)
      !in_numerator?(patient, period)
    end

    def gap_reason(_patient, _period)
      "Synthetic patient not controlled"
    end
  end

  # Records every #evaluate call so the test can see the periods asked for.
  class RecordingMeasure < SyntheticControlMeasure
    def calls
      @calls ||= []
    end

    def evaluate(patients, period, reporter_display: nil)
      calls << { period: Rook::ReportingPeriod.wrap(period), reporter_display: reporter_display }
      super
    end
  end

  T = Rook::Crs::Terminology
  CLINIC_A = "Synthetic Clinic A"
  CONSORTIUM = "Synthetic Consortium"

  RISING_BASELINE = Rook::ReportingPeriod.new(Date.new(2024, 1, 1), Date.new(2024, 12, 31))
  RISING_MONTH_ENDS = [ Date.new(2025, 1, 31), Date.new(2025, 2, 28), Date.new(2025, 3, 31) ].freeze

  # [eligible_on, denominator count, controlled count] slices. Trailing periods:
  # 2025-01-31 -> 2024-02-01..2025-01-31, 2025-02-28 -> 2024-03-01..2025-02-28,
  # 2025-03-31 -> 2024-04-01..2025-03-31.
  #   baseline 2024: 4+3+3+10 = 20, 2+1+2+5 = 10   -> 50.0%
  #   2025-01-31:    3+3+10+9 = 25, 1+2+5+5 = 13   -> 52.0%
  #   2025-02-28:   3+10+9+18 = 40, 2+5+5+10 = 22  -> 55.0%
  #   2025-03-31:  10+9+18+8 = 45, 5+5+10+7 = 27   -> 60.0%
  RISING_SLICES = [
    [ Date.new(2024, 1, 15), 4, 2 ],
    [ Date.new(2024, 2, 15), 3, 1 ],
    [ Date.new(2024, 3, 15), 3, 2 ],
    [ Date.new(2024, 6, 15), 10, 5 ],
    [ Date.new(2025, 1, 15), 9, 5 ],
    [ Date.new(2025, 2, 15), 18, 10 ],
    [ Date.new(2025, 3, 15), 8, 7 ]
  ].freeze

  # Two eligible in 2023 (1 controlled), four in 2026 (3 controlled), none
  # between: 2023-12-31 -> 50.0%, 2025-03-31 -> empty, 2026-12-31 -> 75.0%.
  GAP_SLICES = [
    [ Date.new(2023, 6, 15), 2, 1 ],
    [ Date.new(2026, 6, 15), 4, 3 ]
  ].freeze
  GAP_MONTH_ENDS = [ Date.new(2023, 12, 31), Date.new(2025, 3, 31), Date.new(2026, 12, 31) ].freeze

  # -- Rising rate ---------------------------------------------------------

  def test_rising_rate_reports_changes_from_baseline_in_percentage_points
    trend = rising_trend

    assert_equal 20, trend.baseline.denominator
    assert_equal 10, trend.baseline.numerator
    assert_equal 50.0, trend.baseline_rate
    assert_equal [ 25, 40, 45 ], trend.months.map { |entry| entry.result.denominator }
    assert_equal [ 52.0, 55.0, 60.0 ], trend.months.map(&:rate)
    assert_equal [ 2.0, 5.0, 10.0 ], trend.months.map(&:change)
  end

  def test_months_follow_the_given_month_ends_in_order
    trend = rising_trend

    assert_equal RISING_MONTH_ENDS, trend.months.map(&:month_end)
    assert_equal 3, trend.months.size
  end

  def test_baseline_is_a_measure_result_for_the_baseline_period
    trend = rising_trend

    assert_instance_of Rook::MeasureResult, trend.baseline
    assert_equal RISING_BASELINE, trend.baseline.period
    assert_equal "summary", trend.baseline.to_fhir.type
    assert_equal "2024-01-01", trend.baseline.to_fhir.period.start
    assert_equal "2024-12-31", trend.baseline.to_fhir.period.end
  end

  def test_each_month_is_a_summary_measure_report_with_its_own_period
    trend = rising_trend

    trend.months.each do |entry|
      assert_instance_of Rook::MeasureResult, entry.result
      assert_equal "summary", entry.result.to_fhir.type
      assert_equal entry.result.period, entry.period
    end
    assert_equal 3, trend.months.map(&:period).uniq.size
  end

  def test_baseline_period_accepts_an_inclusive_date_range
    trend = Rook::MeasureTrend.new(
      measure: SyntheticControlMeasure.new, patients: rising_patients,
      baseline_period: Date.new(2024, 1, 1)..Date.new(2024, 12, 31),
      month_ends: RISING_MONTH_ENDS
    )

    assert_equal RISING_BASELINE, trend.baseline.period
    assert_equal 50.0, trend.baseline_rate
  end

  # -- Trailing 12-month periods -------------------------------------------

  def test_each_month_period_is_the_trailing_twelve_months_to_its_month_end
    month_ends = [ Date.new(2025, 3, 31), Date.new(2025, 2, 28), Date.new(2024, 12, 31), Date.new(2024, 2, 29) ]
    expected = [
      [ Date.new(2024, 4, 1), Date.new(2025, 3, 31) ],
      [ Date.new(2024, 3, 1), Date.new(2025, 2, 28) ],
      [ Date.new(2024, 1, 1), Date.new(2024, 12, 31) ],
      [ Date.new(2023, 3, 1), Date.new(2024, 2, 29) ]
    ]
    trend = Rook::MeasureTrend.new(
      measure: SyntheticControlMeasure.new, patients: rising_patients,
      baseline_period: RISING_BASELINE, month_ends: month_ends
    )

    trend.months.zip(expected).each do |entry, (start_date, end_date)|
      assert_equal Rook::ReportingPeriod.new(start_date, end_date), entry.period
      assert_equal start_date.iso8601, entry.result.to_fhir.period.start
      assert_equal end_date.iso8601, entry.result.to_fhir.period.end
    end
  end

  def test_evaluates_through_the_measure_once_for_the_baseline_and_once_per_month
    measure = RecordingMeasure.new
    trend = Rook::MeasureTrend.new(
      measure: measure, patients: rising_patients, baseline_period: RISING_BASELINE,
      month_ends: RISING_MONTH_ENDS, reporter_display: CLINIC_A
    )
    trend.baseline
    trend.months

    expected_periods = [
      RISING_BASELINE,
      Rook::ReportingPeriod.new(Date.new(2024, 2, 1), Date.new(2025, 1, 31)),
      Rook::ReportingPeriod.new(Date.new(2024, 3, 1), Date.new(2025, 2, 28)),
      Rook::ReportingPeriod.new(Date.new(2024, 4, 1), Date.new(2025, 3, 31))
    ]

    assert_equal expected_periods.sort_by(&:start_date), measure.calls.map { |c| c[:period] }.sort_by(&:start_date)
    assert_equal [ CLINIC_A ] * 4, measure.calls.map { |c| c[:reporter_display] }
  end

  # -- Empty denominators --------------------------------------------------

  def test_a_month_with_an_empty_denominator_has_unknown_rate_and_change
    trend = gap_trend(baseline_period: Date.new(2023, 1, 1)..Date.new(2023, 12, 31))
    before, empty, after = trend.months

    assert_equal 2, trend.baseline.denominator
    assert_equal 50.0, trend.baseline_rate

    assert_equal 50.0, before.rate
    assert_equal 0.0, before.change

    assert_equal 0, empty.result.denominator
    assert_nil empty.rate, "an empty month's rate is unknown, not 0% or carried forward"
    assert_nil empty.change

    assert_equal 4, after.result.denominator
    assert_equal 75.0, after.rate
    assert_equal 25.0, after.change
  end

  def test_a_baseline_with_an_empty_denominator_leaves_every_change_unknown
    trend = gap_trend(baseline_period: Date.new(2025, 1, 1)..Date.new(2025, 12, 31))

    assert_equal 0, trend.baseline.denominator
    assert_nil trend.baseline_rate
    assert_equal [ 50.0, nil, 75.0 ], trend.months.map(&:rate)
    assert_equal [ nil, nil, nil ], trend.months.map(&:change)
  end

  # -- Reporter --------------------------------------------------------------

  def test_reporter_display_passes_through_to_baseline_and_every_month
    trend = rising_trend(reporter_display: CLINIC_A)

    assert_equal CLINIC_A, trend.baseline.to_fhir.reporter.display
    trend.months.each do |entry|
      assert_equal CLINIC_A, entry.result.to_fhir.reporter.display
    end
  end

  def test_without_reporter_display_no_reporter_is_set
    trend = rising_trend

    assert_nil trend.baseline.to_fhir.reporter
    trend.months.each { |entry| assert_nil entry.result.to_fhir.reporter }
  end

  def test_clinic_and_consortium_series_stay_distinguishable
    clinic = rising_trend(reporter_display: CLINIC_A)
    consortium = rising_trend(reporter_display: CONSORTIUM)

    assert_equal clinic.months.map(&:rate), consortium.months.map(&:rate)
    assert_equal [ CLINIC_A ] * 3, clinic.months.map { |e| e.result.to_fhir.reporter.display }
    assert_equal [ CONSORTIUM ] * 3, consortium.months.map { |e| e.result.to_fhir.reporter.display }
    assert_equal CONSORTIUM, consortium.baseline.to_fhir.reporter.display
  end

  # -- Fail closed -------------------------------------------------------------

  def test_rejects_a_month_end_that_is_not_the_last_day_of_its_month
    assert_raises(ArgumentError) { build_trend(month_ends: [ Date.new(2025, 3, 30) ]) }
  end

  def test_rejects_a_month_end_that_is_not_a_date
    assert_raises(ArgumentError) { build_trend(month_ends: [ "2025-03-31" ]) }
  end

  def test_rejects_an_empty_month_ends_list
    assert_raises(ArgumentError) { build_trend(month_ends: []) }
  end

  def test_rejects_a_nil_measure
    assert_raises(ArgumentError) { build_trend(measure: nil) }
  end

  def test_rejects_nil_patients
    assert_raises(ArgumentError) { build_trend(patients: nil) }
  end

  def test_rejects_a_hash_of_patients
    patient = rising_patients.first

    assert_raises(ArgumentError) { build_trend(patients: { "trend-rise-01" => patient }) }
  end

  def test_rejects_a_measure_that_is_not_a_measure_definition
    assert_raises(ArgumentError) { build_trend(measure: Object.new) }
  end

  def test_rejects_a_nil_baseline_period
    assert_raises(ArgumentError) { build_trend(baseline_period: nil) }
  end

  def test_rejects_a_baseline_range_of_date_times
    measure = RecordingMeasure.new

    assert_raises(ArgumentError) do
      build_trend(measure: measure, baseline_period: DateTime.new(2024, 1, 1)..DateTime.new(2024, 12, 31))
    end
    assert_empty measure.calls, "a DateTime baseline period must be rejected before the measure is evaluated"
  end

  # Rejected up front by MeasureTrend.new, before any evaluation: a String
  # period must not reach the measure (where a Date/String comparison would
  # raise an unrelated ArgumentError).
  def test_rejects_a_baseline_range_of_strings
    measure = RecordingMeasure.new

    assert_raises(ArgumentError) { build_trend(measure: measure, baseline_period: "2024-01-01".."2024-12-31") }
    assert_empty measure.calls, "a String baseline period must be rejected before the measure is evaluated"
  end

  def test_rejects_an_endless_baseline_range
    assert_raises(ArgumentError) { build_trend(baseline_period: Date.new(2024, 1, 1)..) }
  end

  def test_baseline_period_accepts_a_reporting_period
    trend = build_trend(baseline_period: RISING_BASELINE)

    assert_equal RISING_BASELINE, trend.baseline.period
    assert_equal 50.0, trend.baseline_rate
  end

  # A ReportingPeriod is only as good as its endpoints: both must be plain
  # Dates (instance_of?, so a DateTime subclass is refused), rejected up front
  # by MeasureTrend.new before the measure is evaluated.
  def test_rejects_a_reporting_period_baseline_of_date_times
    measure = RecordingMeasure.new
    period = Rook::ReportingPeriod.new(DateTime.new(2024, 1, 1, 12), DateTime.new(2024, 12, 31))

    assert_raises(ArgumentError) { build_trend(measure: measure, baseline_period: period) }
    assert_empty measure.calls, "a DateTime ReportingPeriod baseline must be rejected before the measure is evaluated"
  end

  def test_rejects_a_reporting_period_baseline_with_a_date_time_end
    measure = RecordingMeasure.new
    period = Rook::ReportingPeriod.new(Date.new(2024, 1, 1), DateTime.new(2024, 12, 31))

    assert_raises(ArgumentError) { build_trend(measure: measure, baseline_period: period) }
    assert_empty measure.calls, "a mixed Date/DateTime ReportingPeriod baseline must be rejected before evaluation"
  end

  def test_baseline_period_accepts_an_exclusive_end_date_range
    trend = build_trend(baseline_period: Date.new(2024, 1, 1)...Date.new(2025, 1, 1))

    assert_equal RISING_BASELINE, trend.baseline.period
    assert_equal "2024-12-31", trend.baseline.to_fhir.period.end
    assert_equal 50.0, trend.baseline_rate
  end

  # -- Single-pass patient source ------------------------------------------------

  # Enumerable whose #each yields the patients the first time only, like a
  # stream or cursor. Counts every #each call.
  class SinglePassPatients
    include Enumerable

    attr_reader :each_calls

    def initialize(patients)
      @patients = patients
      @each_calls = 0
    end

    def each(&block)
      @each_calls += 1
      return enum_for(:each) unless block
      return self if @each_calls > 1

      @patients.each(&block)
      self
    end
  end

  def test_a_single_pass_patient_source_is_read_once_and_matches_an_array
    source = SinglePassPatients.new(rising_patients)
    streamed = build_trend(patients: source)
    expected = rising_trend

    assert_equal expected.baseline.denominator, streamed.baseline.denominator
    assert_equal expected.baseline.numerator, streamed.baseline.numerator
    assert_equal 20, streamed.baseline.denominator
    assert_equal 50.0, streamed.baseline_rate
    assert_equal expected.months.map { |e| e.result.denominator }, streamed.months.map { |e| e.result.denominator }
    assert_equal expected.months.map { |e| e.result.numerator }, streamed.months.map { |e| e.result.numerator }
    assert_equal [ 52.0, 55.0, 60.0 ], streamed.months.map(&:rate)
    assert_equal [ 2.0, 5.0, 10.0 ], streamed.months.map(&:change)
    assert_equal 1, source.each_calls, "the patient source must be read exactly once"
  end

  # -- Caller's patients are left alone -------------------------------------------

  # The trend keeps its own copy: the caller's Array is neither frozen nor
  # mutated, and a later append to it does not change the trend's results.
  def test_the_callers_patients_array_is_not_frozen_and_later_appends_do_not_change_the_trend
    patients = rising_patients
    original_size = patients.size
    trend = build_trend(patients: patients)
    baseline_denominator = trend.baseline.denominator
    month_denominators = trend.months.map { |e| e.result.denominator }

    refute patients.frozen?, "MeasureTrend.new must not freeze the caller's patients Array"
    assert_equal original_size, patients.size
    extra = TrendPatient.new(id: "trend-rise-extra", name: "Synthetic Patient Extra",
      eligible_on: Date.new(2024, 6, 15), controlled: true)
    patients << extra

    assert_includes patients, extra
    assert_equal 20, baseline_denominator
    assert_equal [ 25, 40, 45 ], month_denominators
    assert_equal baseline_denominator, trend.baseline.denominator
    assert_equal month_denominators, trend.months.map { |e| e.result.denominator }
  end

  # -- Known 0% ------------------------------------------------------------------

  ZERO_MONTH_ENDS = [ Date.new(2025, 6, 30) ].freeze

  # Baseline 2024: 2 eligible, 1 controlled (50.0%). Month 2025-06-30
  # (2024-07-01..2025-06-30): 2 eligible, none controlled (0.0%).
  def test_a_month_with_patients_but_no_numerator_is_a_known_zero
    slices = [ [ Date.new(2024, 6, 15), 2, 1 ], [ Date.new(2025, 3, 15), 2, 0 ] ]
    month = slice_trend(slices, "trend-zero", baseline_period: RISING_BASELINE, month_ends: ZERO_MONTH_ENDS).months.first

    assert_equal 2, month.result.denominator
    assert_equal 0, month.result.numerator
    refute_nil month.rate, "a real 0% is known, not unknown"
    assert_equal 0.0, month.rate
    refute_nil month.change
    assert_equal(-50.0, month.change)
  end

  # Baseline 2024: 2 eligible, none controlled (0.0%). Month 2025-06-30:
  # 2 eligible, 1 controlled (50.0%).
  def test_a_baseline_with_patients_but_no_numerator_is_a_known_zero
    slices = [ [ Date.new(2024, 6, 15), 2, 0 ], [ Date.new(2025, 3, 15), 2, 1 ] ]
    trend = slice_trend(slices, "trend-zero", baseline_period: RISING_BASELINE, month_ends: ZERO_MONTH_ENDS)

    assert_equal 2, trend.baseline.denominator
    refute_nil trend.baseline_rate, "a real 0% baseline is known, not unknown"
    assert_equal 0.0, trend.baseline_rate
    assert_equal 50.0, trend.months.first.rate
    refute_nil trend.months.first.change
    assert_equal 50.0, trend.months.first.change
  end

  # -- Rounding ------------------------------------------------------------------

  # Baseline 2024: 1/3 (33.3%). 2025-06-30 (2024-07-01..2025-06-30): 1/2
  # (50.0%). 2025-12-31 (2025-01-01..2025-12-31): 2/3 (66.7%). Change is taken
  # from the displayed one-decimal rates: 50.0-33.3 = 16.7, 66.7-33.3 = 33.4.
  def test_change_is_the_rounded_difference_of_the_displayed_rates
    slices = [ [ Date.new(2024, 6, 15), 3, 1 ], [ Date.new(2025, 3, 15), 2, 1 ], [ Date.new(2025, 9, 15), 1, 1 ] ]
    trend = slice_trend(slices, "trend-round", baseline_period: RISING_BASELINE,
      month_ends: [ Date.new(2025, 6, 30), Date.new(2025, 12, 31) ])

    assert_equal 33.3, trend.baseline_rate
    assert_equal [ 2, 3 ], trend.months.map { |e| e.result.denominator }
    assert_equal [ 50.0, 66.7 ], trend.months.map(&:rate)
    assert_equal [ 16.7, 33.4 ], trend.months.map(&:change)
    trend.months.each { |entry| assert_kind_of Float, entry.change }
  end

  # -- Real CRS measure ----------------------------------------------------------

  CHBP_BASELINE = Date.new(2024, 1, 1)..Date.new(2024, 6, 30)
  CHBP_MONTH_ENDS = [ Date.new(2024, 6, 30), Date.new(2024, 12, 31), Date.new(2026, 6, 30) ].freeze

  # trend-pt-01: uncontrolled BP 2024-02-10, controlled 2024-11-15.
  # trend-pt-02: controlled BP 2024-03-05. Hypertension diagnosed on the first
  # visit of each; by 2026-06-30 neither diagnosis is in the two-year window.
  def test_controlling_high_blood_pressure_trend_over_a_synthetic_cohort
    patients = Rook::Crs::Population.new(chbp_resources).patients
    trend = Rook::MeasureTrend.new(
      measure: Rook::Crs::Measures::ControllingHighBloodPressure.new, patients: patients,
      baseline_period: CHBP_BASELINE, month_ends: CHBP_MONTH_ENDS, reporter_display: CLINIC_A
    )
    mid_year, year_end, empty = trend.months

    assert_equal 2, trend.baseline.denominator, "synthetic cohort must land in the baseline denominator"
    assert_equal 1, trend.baseline.numerator
    assert_equal 50.0, trend.baseline_rate

    assert_equal 2, mid_year.result.denominator
    assert_equal 50.0, mid_year.rate
    assert_equal 0.0, mid_year.change

    assert_equal 2, year_end.result.denominator
    assert_equal 100.0, year_end.rate
    assert_equal 50.0, year_end.change

    assert_equal 0, empty.result.denominator
    assert_nil empty.rate
    assert_nil empty.change
    assert_equal "2025-07-01", empty.result.to_fhir.period.start
    assert_equal "2026-06-30", empty.result.to_fhir.period.end

    assert_equal CLINIC_A, year_end.result.to_fhir.reporter.display
  end

  private

  def build_trend(measure: SyntheticControlMeasure.new, month_ends: RISING_MONTH_ENDS,
                  patients: rising_patients, baseline_period: RISING_BASELINE)
    Rook::MeasureTrend.new(
      measure: measure, patients: patients, baseline_period: baseline_period,
      month_ends: month_ends
    )
  end

  def slice_trend(slices, prefix, baseline_period:, month_ends:)
    Rook::MeasureTrend.new(
      measure: SyntheticControlMeasure.new, patients: patients_from(slices, prefix),
      baseline_period: baseline_period, month_ends: month_ends
    )
  end

  def rising_trend(reporter_display: nil)
    options = {
      measure: SyntheticControlMeasure.new, patients: rising_patients,
      baseline_period: RISING_BASELINE, month_ends: RISING_MONTH_ENDS
    }
    options[:reporter_display] = reporter_display if reporter_display
    Rook::MeasureTrend.new(**options)
  end

  def gap_trend(baseline_period:)
    Rook::MeasureTrend.new(
      measure: SyntheticControlMeasure.new, patients: patients_from(GAP_SLICES, "trend-gap"),
      baseline_period: baseline_period, month_ends: GAP_MONTH_ENDS
    )
  end

  def rising_patients
    patients_from(RISING_SLICES, "trend-rise")
  end

  def patients_from(slices, prefix)
    n = 0
    slices.flat_map do |eligible_on, count, controlled|
      Array.new(count) do |i|
        n += 1
        TrendPatient.new(id: format("%s-%02d", prefix, n), name: "Synthetic Patient #{n}",
          eligible_on: eligible_on, controlled: i < controlled)
      end
    end
  end

  def chbp_resources
    [
      chbp_patient("trend-pt-01"),
      encounter("trend-enc-01a", "trend-pt-01", "2024-02-10"),
      hypertension_pov("trend-cond-01", "trend-pt-01", "2024-02-10"),
      bp("trend-bp-01a", "trend-pt-01", "trend-enc-01a", "2024-02-10", 150, 95),
      encounter("trend-enc-01b", "trend-pt-01", "2024-11-15"),
      bp("trend-bp-01b", "trend-pt-01", "trend-enc-01b", "2024-11-15", 128, 78),
      chbp_patient("trend-pt-02"),
      encounter("trend-enc-02a", "trend-pt-02", "2024-03-05"),
      hypertension_pov("trend-cond-02", "trend-pt-02", "2024-03-05"),
      bp("trend-bp-02a", "trend-pt-02", "trend-enc-02a", "2024-03-05", 130, 80)
    ]
  end

  def chbp_patient(id)
    {
      "resourceType" => "Patient",
      "id" => id,
      "birthDate" => "1970-05-01",
      "extension" => [
        { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
        { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
      ]
    }
  end

  def encounter(id, patient_id, date)
    {
      "resourceType" => "Encounter",
      "id" => id,
      "status" => "finished",
      "class" => { "code" => "AMB" },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "period" => { "start" => date }
    }
  end

  def hypertension_pov(id, patient_id, date)
    {
      "resourceType" => "Condition",
      "id" => id,
      "category" => [ { "coding" => [ { "code" => "encounter-diagnosis" } ] } ],
      "code" => { "coding" => [ { "system" => T::ICD10, "code" => "I10" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "recordedDate" => date
    }
  end

  def bp(id, patient_id, encounter_id, date, systolic, diastolic)
    {
      "resourceType" => "Observation",
      "id" => id,
      "status" => "final",
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => "85354-9" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "encounter" => { "reference" => "Encounter/#{encounter_id}" },
      "effectiveDateTime" => date,
      "component" => [ component("8480-6", systolic), component("8462-4", diastolic) ]
    }
  end

  def component(loinc, value)
    {
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => loinc } ] },
      "valueQuantity" => { "value" => value }
    }
  end
end
