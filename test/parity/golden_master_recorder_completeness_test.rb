# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "json"
require_relative "../../features/parity/support/crs_report"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/parity_table"
require_relative "../../features/parity/support/seed_renderer"
require_relative "golden_master_recorder_test"

class GoldenMasterRecorderCompletenessTest < Minitest::Test
  RECORDER = ParityHarness::GoldenMasterRecorder
  ERROR = RECORDER::Error
  PREFIX = RECORDER::PREFIX
  REPORT = ParityHarness::CrsReport
  POP = ParityHarness::ParityPopulation
  TABLE = ParityHarness::ParityTable
  RENDERER = ParityHarness::SeedRenderer
  SEEDABLE_PATH = GoldenMasterRecorderTest::SEEDABLE_PATH
  TWIN_IMAGE = GoldenMasterRecorderTest::TWIN_IMAGE
  BGP_BUILD = GoldenMasterRecorderTest::BGP_BUILD
  ClosableTwin = GoldenMasterRecorderTest::ClosableTwin
  FakeReport = GoldenMasterRecorderTest::FakeReport
  ReplaySeeder = GoldenMasterRecorderTest::ReplaySeeder

  ALL_FIVE_LABELS = [
    "Poor Glycemic Control",
    "Good Glycemic Control",
    "Controlling High Blood Pressure",
    "Depression Screening 12-17",
    "Depression Screening 18+",
    "Dental Access",
    "Dental Sealants",
    "Topical Fluoride",
    "Influenza 6 months-17",
    "Influenza 18+"
  ].freeze
  FULL_MEASURE_LABELS = {
    [ "Diabetes: Glycemic Control", "Poor Glycemic Control (GPRA)" ] =>
      "Poor Glycemic Control",
    [ "Good Glycemic Control", "Good Glycemic Control" ] =>
      "Good Glycemic Control",
    [ "Controlling High Blood Pressure - Million Hearts", "Controlled BP (GPRA)" ] =>
      "Controlling High Blood Pressure",
    [ "Depression Screening 12-17", "Documented Depression Screening (12-17 UP) (GPRA)" ] =>
      "Depression Screening 12-17",
    [ "Depression Screening", "Documented Depression Screening (18+ UP) (GPRA)" ] =>
      "Depression Screening 18+",
    [ "Access to Dental Service", "Documented Dental Visit (GPRA)" ] =>
      "Dental Access",
    [ "Dental Sealants", "With intact dental sealants (GPRA)" ] =>
      "Dental Sealants",
    [ "Topical Fluoride", "With topical fluoride application (GPRA)" ] =>
      "Topical Fluoride",
    [ "Influenza 6 months-17", "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" ] =>
      "Influenza 6 months-17",
    [ "Influenza", "Documented Influenza IZ 18+ (GPRAMA)" ] =>
      "Influenza 18+"
  }.freeze

  def setup
    @out_dir = Dir.mktmpdir("rook-golden-complete-")
    @population_path = File.join(@out_dir, "population.yml")
    FileUtils.cp(SEEDABLE_PATH, @population_path)
    @population = POP.load(@population_path)
    @period = @population.period
  end

  def teardown
    FileUtils.remove_entry(@out_dir) if @out_dir && Dir.exist?(@out_dir)
  end

  def test_recording_with_all_five_mapped_is_complete_and_writes_each_measure
    recorder = build_recorder(report_for: ->(_t) { full_fake_report })
    refute recorder.complete?

    path = recorder.record
    payload = JSON.parse(File.read(path))
    assert_equal ALL_FIVE_LABELS.sort, payload.fetch("measures").keys.sort
    refute_empty payload.dig("measures", "Good Glycemic Control", "denominator")
    refute_empty payload.dig("measures", "Depression Screening 12-17", "denominator")

    poor_denom = payload.dig("measures", "Poor Glycemic Control", "denominator")
    good_denom = payload.dig("measures", "Good Glycemic Control", "denominator")
    assert_equal poor_denom, good_denom

    assert recorder.complete?
    assert_empty recorder.unmapped_measures
    assert_empty recorder.incomplete_measures
  end

  def test_measure_labels_without_depression_12_17_leaves_recording_incomplete
    labels = FULL_MEASURE_LABELS.reject { |_pair, label| label == "Depression Screening 12-17" }
    recorder = build_recorder(
      measure_labels: labels,
      report_for: ->(_t) { full_fake_report }
    )
    assert_equal [ "Depression Screening 12-17" ], recorder.unmapped_measures

    path = recorder.record
    payload = JSON.parse(File.read(path))
    refute payload.fetch("measures").key?("Depression Screening 12-17")
    assert_includes recorder.incomplete_measures, "Depression Screening 12-17"
    refute recorder.complete?
  end

  def test_measure_labels_rejects_unknown_parity_label
    labels = FULL_MEASURE_LABELS.merge(
      [ "Good Glycemic Control", "Good Glycemic Control" ] => "Not A Real Measure"
    )
    error = assert_raises(ERROR) { build_recorder(measure_labels: labels) }
    assert_includes error.message, "Not A Real Measure"
    assert_includes error.message, PREFIX
  end

  def test_measure_labels_rejects_unknown_crs_measure_name
    labels = FULL_MEASURE_LABELS.merge(
      [ "No Such CRS Measure", "Good Glycemic Control" ] => "Good Glycemic Control"
    )
    labels.delete([ "Good Glycemic Control", "Good Glycemic Control" ])
    error = assert_raises(ERROR) { build_recorder(measure_labels: labels) }
    assert_includes error.message, "No Such CRS Measure"
  end

  def test_measure_labels_rejects_non_numerator_list_name
    labels = FULL_MEASURE_LABELS.merge(
      [ "Good Glycemic Control", "Documented A1c" ] => "Good Glycemic Control"
    )
    labels.delete([ "Good Glycemic Control", "Good Glycemic Control" ])
    error = assert_raises(ERROR) { build_recorder(measure_labels: labels) }
    assert_includes error.message, "Documented A1c"
  end

  def test_close_raises_after_successful_write_leaves_recording_incomplete
    twin = CloseRaisingTwin.new
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_t) { full_fake_report }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_match(/twin close failed after write/, error.message)
    refute recorder.complete?
    assert_equal TABLE::MEASURES, recorder.incomplete_measures
    assert_equal 1, twin.close_count
    golden_path = RECORDER.path_for(@period, dir: @out_dir)
    assert_path_exists golden_path, "golden file must be installed before close fails"
    payload = JSON.parse(File.read(golden_path))
    assert_equal ALL_FIVE_LABELS.sort, payload.fetch("measures").keys.sort
  end

  def test_second_failed_record_after_success_marks_incomplete
    twin = ClosableTwin.new
    runs = 0
    report_for = lambda do |_t|
      runs += 1
      raise StandardError, "report blew up" if runs > 1

      full_fake_report
    end
    recorder = build_recorder(twin: twin, report_for: report_for)
    recorder.record
    assert recorder.complete?

    assert_raises(ERROR) { recorder.record }
    refute recorder.complete?
  end

  def test_measure_labels_rejects_label_mismatch_for_known_pair
    pair = [ "Good Glycemic Control", "Good Glycemic Control" ]
    labels = { pair => "Controlling High Blood Pressure" }
    error = assert_raises(ERROR) { build_recorder(measure_labels: labels) }
    assert_includes error.message, PREFIX
    assert_includes error.message, "Good Glycemic Control"
  end

  def test_measure_labels_rejects_permuted_depression_screening_pairs
    teen_pair = [
      "Depression Screening 12-17",
      "Documented Depression Screening (12-17 UP) (GPRA)"
    ]
    adult_pair = [
      "Depression Screening",
      "Documented Depression Screening (18+ UP) (GPRA)"
    ]
    labels = FULL_MEASURE_LABELS.merge(
      teen_pair => "Depression Screening 18+",
      adult_pair => "Depression Screening 12-17"
    )
    error = assert_raises(ERROR) { build_recorder(measure_labels: labels) }
    assert_includes error.message, PREFIX
    assert_includes error.message, "Depression Screening"
  end

  def test_measure_labels_copy_is_not_affected_by_later_hash_mutation
    labels = FULL_MEASURE_LABELS.dup
    recorder = build_recorder(measure_labels: labels)
    assert_empty recorder.unmapped_measures

    teen_pair = [
      "Depression Screening 12-17",
      "Documented Depression Screening (12-17 UP) (GPRA)"
    ]
    labels.delete(teen_pair)
    assert_empty recorder.unmapped_measures
  end

  def test_measure_labels_key_array_mutation_does_not_change_unmapped_or_recorded_measures
    teen_pair = [
      "Depression Screening 12-17",
      "Documented Depression Screening (12-17 UP) (GPRA)"
    ].map(&:dup)
    teen_label = "Depression Screening 12-17".dup
    labels = FULL_MEASURE_LABELS.transform_keys { |key| key.map(&:dup) }.transform_values(&:dup)
    labels[[ teen_pair[0], teen_pair[1] ]] = teen_label
    recorder = build_recorder(measure_labels: labels, report_for: ->(_t) { full_fake_report })
    assert_empty recorder.unmapped_measures

    teen_pair.replace([ "No Such CRS Measure", "No Such List" ])
    assert_empty recorder.unmapped_measures

    path = recorder.record
    payload = JSON.parse(File.read(path))
    refute payload.fetch("measures").key?("No Such CRS Measure")
    assert payload.fetch("measures").key?(teen_label)
    assert recorder.complete?
  end

  def test_measure_labels_value_mutation_does_not_change_unmapped_or_recorded_measures
    good_pair = [ "Good Glycemic Control", "Good Glycemic Control" ].map(&:dup)
    good_label = "Good Glycemic Control".dup
    labels = FULL_MEASURE_LABELS.transform_keys { |key| key.map(&:dup) }.transform_values(&:dup)
    labels[[ good_pair[0], good_pair[1] ]] = good_label
    recorder = build_recorder(measure_labels: labels, report_for: ->(_t) { full_fake_report })
    assert_empty recorder.unmapped_measures

    good_label.replace("Not A Real Measure")
    assert_empty recorder.unmapped_measures

    path = recorder.record
    payload = JSON.parse(File.read(path))
    assert payload.fetch("measures").key?("Good Glycemic Control")
    refute payload.fetch("measures").key?("Not A Real Measure")
    assert recorder.complete?
  end

  def test_injected_measure_labels_hash_order_matches_parity_table_measures_in_output
    reversed_labels = FULL_MEASURE_LABELS.to_a.reverse.to_h
    default_recorder = build_recorder(report_for: ->(_t) { full_fake_report })
    reversed_recorder = build_recorder(
      measure_labels: reversed_labels,
      report_for: ->(_t) { full_fake_report }
    )
    default_path = default_recorder.record
    reversed_path = reversed_recorder.record
    default_body = File.read(default_path)
    reversed_body = File.read(reversed_path)

    default_keys = JSON.parse(default_body).fetch("measures").keys
    reversed_keys = JSON.parse(reversed_body).fetch("measures").keys
    assert_equal TABLE::MEASURES, default_keys
    assert_equal TABLE::MEASURES, reversed_keys
    assert_equal default_body, reversed_body
  end

  def test_complete_false_before_record_and_after_failed_record
    recorder = build_recorder(report_for: ->(_t) { full_fake_report })
    refute recorder.complete?
    assert_equal TABLE::MEASURES, recorder.incomplete_measures

    twin = ClosableTwin.new
    failing = build_recorder(
      twin: twin,
      bgp_build_for: ->(_t) { nil }
    )
    refute failing.complete?
    assert_raises(ERROR) { failing.record }
    refute failing.complete?
  end

  private

  def build_recorder(twin: nil, measure_labels: FULL_MEASURE_LABELS, report_for: nil, bgp_build_for: nil)
    twin ||= ClosableTwin.new
    args = {
      population_path: @population_path,
      out_dir: @out_dir,
      twin_image: TWIN_IMAGE,
      twin_source: -> { twin },
      site_setup: ->(_t) { },
      seeder_for: ->(_t) { ReplaySeeder.new(default_dfn_map) },
      report_for: report_for || ->(_t) { FakeReport.new(hrns: default_hrns, run_result: five_measure_success_report) },
      bgp_build_for: bgp_build_for || ->(_t) { BGP_BUILD },
      measure_labels: measure_labels
    }
    RECORDER.new(**args)
  end

  def full_fake_report
    FakeReport.new(hrns: default_hrns, run_result: five_measure_success_report)
  end

  def default_dfn_map
    {
      "RP801" => 11_801,
      "RP802" => 11_802,
      "RP803" => 11_803,
      "RP804" => 11_804
    }
  end

  def default_hrns
    default_dfn_map.values.to_h { |dfn| [ dfn, format("%06d", dfn) ] }
  end

  def printed_name_for_parity(parity_id)
    patient = @population.patients.find { |entry| entry.parity_id == parity_id }
    raise "missing parity id #{parity_id}" unless patient

    patient.name[0, 23].strip
  end

  def default_name_by_hrn
    default_dfn_map.to_h do |parity_id, dfn|
      [ default_hrns.fetch(dfn), printed_name_for_parity(parity_id) ]
    end
  end

  def five_measure_success_report
    hrn_rp801 = default_hrns.fetch(11_801)
    hrn_rp802 = default_hrns.fetch(11_802)
    hrn_rp804 = default_hrns.fetch(11_804)
    shared_glycemic_denom = default_dfn_map.values.map { |dfn| default_hrns.fetch(dfn) }
    report = {
      "Diabetes: Glycemic Control" => {
        "numerator" => { "Poor Glycemic Control (GPRA)" => [ hrn_rp801 ] },
        "denominator" => shared_glycemic_denom,
        "exclusion" => {}
      },
      "Good Glycemic Control" => {
        "numerator" => { "Good Glycemic Control" => [ hrn_rp802 ] },
        "denominator" => shared_glycemic_denom,
        "exclusion" => {}
      },
      "Controlling High Blood Pressure - Million Hearts" => {
        "numerator" => { "Controlled BP (GPRA)" => [ hrn_rp802 ] },
        "denominator" => [ hrn_rp802, hrn_rp804 ],
        "exclusion" => {}
      },
      "Depression Screening" => {
        "numerator" => { "Documented Depression Screening (18+ UP) (GPRA)" => [] },
        "denominator" => [ hrn_rp801 ],
        "exclusion" => {}
      },
      "Depression Screening 12-17" => {
        "numerator" => { "Documented Depression Screening (12-17 UP) (GPRA)" => [ hrn_rp804 ] },
        "denominator" => [ hrn_rp804 ],
        "exclusion" => {}
      },
      "Access to Dental Service" => {
        "numerator" => { "Documented Dental Visit (GPRA)" => [ hrn_rp802 ] },
        "denominator" => [ hrn_rp801, hrn_rp802 ],
        "exclusion" => {}
      },
      "Dental Sealants" => {
        "numerator" => { "With intact dental sealants (GPRA)" => [] },
        "denominator" => [ hrn_rp804 ],
        "exclusion" => {}
      },
      "Topical Fluoride" => {
        "numerator" => { "With topical fluoride application (GPRA)" => [] },
        "denominator" => [ hrn_rp804 ],
        "exclusion" => {}
      },
      "Influenza 6 months-17" => {
        "numerator" => { "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" => [] },
        "denominator" => [ hrn_rp801 ],
        "exclusion" => {}
      },
      "Influenza" => {
        "numerator" => { "Documented Influenza IZ 18+ (GPRAMA)" => [] },
        "denominator" => [ hrn_rp801 ],
        "exclusion" => {}
      }
    }
    attach_patients!(report)
    report
  end

  class CloseRaisingTwin < ClosableTwin
    def close
      super
      raise StandardError, "twin close failed after write"
    end
  end

  def attach_patients!(report)
    name_by_hrn = default_name_by_hrn
    report.each do |name, entry|
      code = case name
      when "Depression Screening", "Depression Screening 12-17", "Access to Dental Service", "Dental Sealants",
        "Topical Fluoride", "Influenza 6 months-17", "Influenza" then "UP"
      when "Controlling High Blood Pressure - Million Hearts" then "HTN PT"
      else "UPDM"
      end
      hrns = []
      hrns.concat(Array(entry.fetch("denominator")).map(&:to_s))
      entry.fetch("numerator").each_value { |values| hrns.concat(Array(values).map(&:to_s)) }
      entry.fetch("exclusion").each_value { |values| hrns.concat(Array(values).map(&:to_s)) }
      entry["patients"] = hrns.uniq.to_h do |hrn|
        printed = name_by_hrn.fetch(hrn)
        in_denom = Array(entry.fetch("denominator")).map(&:to_s).include?(hrn)
        [ hrn, { "name" => printed, "denominators" => in_denom ? [ code ] : [] } ]
      end
    end
  end
end
