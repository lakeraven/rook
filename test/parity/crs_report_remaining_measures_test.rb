# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_report"

class CrsReportRemainingMeasuresTest < Minitest::Test
  include ParityHarness::RpcDoubles

  REPORT = ParityHarness::CrsReport
  OUTPUT_ERROR = ParityHarness::CrsReport::OutputError
  FIVE_MEASURES_FIXTURE = File.expand_path("fixtures/crs_npl_five_measures.txt", __dir__)
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  GLYCEMIC_DESCRIPTIONS = {
    2 => "List of diabetic patients with a documented A1c.",
    3 => "List of diabetic patients without a documented A1c.",
    4 => "List of diabetic patients with poor Glycemic control (A1c than (>) 9).",
    555 => "List of diabetic patients with good Glycemic control (A1c less than (<) 8)."
  }.freeze

  DEPRESSION_12_17_DESCRIPTIONS = {
    238 => "List of User Population patients 12-17 screened for depression/diagnosed with mood disorder.",
    244 => "List of User Population patients 12-17 not screened for depression/diagnosed with mood disorder."
  }.freeze

  DEPRESSION_18_DESCRIPTIONS = {
    40 => "List of User Population patients 18+ screened for depression/diagnosed with mood disorder.",
    41 => "List of User Population patients 18+ not screened for depression/diagnosed with mood disorder."
  }.freeze

  BP_LIST_DESCRIPTIONS = {
    364 => "List of hypertensive patients with BP <140/90.",
    365 => "List of hypertensive patients with BP >=140/90 or no BP documented."
  }.freeze

  # The five measures the five-measures fixture carries lists for. The run
  # tests below pass them explicitly: the default MEASURES also queues the
  # dental lists (rook#150), covered by crs_report_dental_test.rb.
  FIVE_MEASURES = [
    REPORT::GLYCEMIC_CONTROL, REPORT::GOOD_GLYCEMIC_CONTROL, REPORT::BP_CONTROL,
    REPORT::DEPRESSION_SCREENING, REPORT::DEPRESSION_SCREENING_12_17
  ].freeze

  FIVE_MEASURES_DESCRIPTIONS = GLYCEMIC_DESCRIPTIONS
    .merge(BP_LIST_DESCRIPTIONS)
    .merge(DEPRESSION_18_DESCRIPTIONS)
    .merge(DEPRESSION_12_17_DESCRIPTIONS)
    .freeze

  EXPECTED_GLYCEMIC_CONTROL = REPORT::Measure.new(
    name: "Diabetes: Glycemic Control",
    indicator: 3,
    denominator_code: "UPDM",
    lists: {
      numerator: { 4 => "Poor Glycemic Control (GPRA)" },
      denominator: { 2 => "Documented A1c", 3 => "No Documented A1c" },
      exclusion: {}
    }
  )

  EXPECTED_GOOD_GLYCEMIC_CONTROL = REPORT::Measure.new(
    name: "Good Glycemic Control",
    indicator: 3,
    denominator_code: "UPDM",
    lists: {
      numerator: { 555 => "Good Glycemic Control" },
      denominator: { 2 => "Documented A1c", 3 => "No Documented A1c" },
      exclusion: {}
    }
  )

  EXPECTED_DEPRESSION_SCREENING_12_17 = REPORT::Measure.new(
    name: "Depression Screening 12-17",
    indicator: 26,
    denominator_code: "UP",
    lists: {
      numerator: { 238 => "Documented Depression Screening (12-17 UP) (GPRA)" },
      denominator: {
        238 => "Documented Depression Screening (12-17 UP) (GPRA)",
        244 => "No Documented Depression Screening (12-17 UP) (GPRA)"
      },
      exclusion: {}
    }
  )

  def test_glycemic_control_constant_matches_main_poor_numerator_only
    assert_equal EXPECTED_GLYCEMIC_CONTROL, REPORT::GLYCEMIC_CONTROL
  end

  def test_good_glycemic_control_constant_matches_twin_lists
    assert_equal EXPECTED_GOOD_GLYCEMIC_CONTROL, REPORT::GOOD_GLYCEMIC_CONTROL
  end

  def test_depression_screening_12_17_constant_matches_twin_lists
    assert_equal EXPECTED_DEPRESSION_SCREENING_12_17, REPORT::DEPRESSION_SCREENING_12_17
  end

  def test_measures_lists_all_five_in_order
    expected = [
      REPORT::GLYCEMIC_CONTROL,
      REPORT::GOOD_GLYCEMIC_CONTROL,
      REPORT::BP_CONTROL,
      REPORT::DEPRESSION_SCREENING,
      REPORT::DEPRESSION_SCREENING_12_17,
      REPORT::DENTAL_ACCESS,
      REPORT::DENTAL_SEALANTS,
      REPORT::TOPICAL_FLUORIDE,
      REPORT::INFLUENZA_6MO_17,
      REPORT::INFLUENZA
    ]
    assert_equal expected, REPORT::MEASURES
  end

  def test_run_merges_list_iens_per_indicator_in_measure_order
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    queued = nil
    report = REPORT.new(twin)
    fixture_lines = five_measures_fixture_lines

    with_five_measures_run_stubs(
      twin,
      report_output: ->(*) { fixture_lines },
      queue: lambda { |**kwargs|
        queued = kwargs
        { report_ien: 42, raw: "" }
      }
    ) do
      report.run(period: PERIOD, measures: FIVE_MEASURES)
    end

    refute_nil queued, "queue_patient_lists must be called"
    lists = queued.fetch(:lists)
    assert_equal({ 3 => [ 4, 2, 3, 555 ], 171 => [ 364, 365 ], 26 => [ 40, 41, 238, 244 ] }, lists)

    gets_iens = twin.calls_to(:gets_entry).map { |call| call.kwargs.fetch(:iens).to_s }
    assert_equal %w[4, 2, 3, 555, 364, 365, 40, 41, 238, 244,].sort, gets_iens.sort
    assert_equal gets_iens.size, gets_iens.uniq.size
  end

  def test_run_with_the_five_measures_queues_their_indicator_lists_and_parses_fixture
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    queued = nil
    period = PERIOD
    report = REPORT.new(twin)
    fixture_lines = five_measures_fixture_lines

    result = with_five_measures_run_stubs(
      twin,
      report_output: ->(*) { fixture_lines },
      queue: lambda { |**kwargs|
        queued = kwargs
        { report_ien: 42, raw: "" }
      }
    ) do
      report.run(period: period, measures: FIVE_MEASURES)
    end

    refute_nil queued, "queue_patient_lists must be called"
    lists = queued.fetch(:lists)
    assert_equal({ 3 => [ 4, 2, 3, 555 ], 171 => [ 364, 365 ], 26 => [ 40, 41, 238, 244 ] }, lists)
    expected = REPORT.parse(
      fixture_lines,
      measures: FIVE_MEASURES,
      descriptions: FIVE_MEASURES_DESCRIPTIONS,
      period: period
    )
    assert_equal expected, result
  end

  def test_run_rejects_duplicate_measure_instances
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    report = REPORT.new(twin)
    measures = FIVE_MEASURES + [ REPORT::DEPRESSION_SCREENING ]

    error = assert_raises(ArgumentError) do
      with_five_measures_run_stubs(twin) { report.run(period: PERIOD, measures: measures) }
    end
    assert_match(/more than once|duplicate/i, error.message)
  end

  def test_parse_rejects_teen_list_descriptions_copied_from_adult_iens
    descriptions = FIVE_MEASURES_DESCRIPTIONS.merge(
      238 => DEPRESSION_18_DESCRIPTIONS.fetch(40),
      244 => DEPRESSION_18_DESCRIPTIONS.fetch(41)
    )
    error = assert_raises(OUTPUT_ERROR) do
      REPORT.parse(
        five_measures_fixture_lines,
        measures: default_five_measures,
        descriptions: descriptions,
        period: PERIOD
      )
    end
    assert_shared_description_error(
      error,
      fragments: [
        "40 (Documented Depression Screening (18+ UP) (GPRA)) and 238 (Documented Depression Screening (12-17 UP) (GPRA))",
        "41 (No Documented Depression Screening (18+ UP) (GPRA)) and 244 (No Documented Depression Screening (12-17 UP) (GPRA))"
      ]
    )
  end

  def test_parse_rejects_good_glycemic_numerator_description_matching_poor_numerator
    descriptions = FIVE_MEASURES_DESCRIPTIONS.merge(
      555 => GLYCEMIC_DESCRIPTIONS.fetch(4)
    )
    error = assert_raises(OUTPUT_ERROR) do
      REPORT.parse(
        five_measures_fixture_lines,
        measures: default_five_measures,
        descriptions: descriptions,
        period: PERIOD
      )
    end
    assert_shared_description_error(
      error,
      fragments: [ "4 (Poor Glycemic Control (GPRA)) and 555 (Good Glycemic Control)" ]
    )
  end

  def test_parse_five_measures_fixture_separates_glycemic_numerators_and_depression_age_cohorts
    result = parse_five_measures(five_measures_fixture_lines)

    poor = result.fetch("Diabetes: Glycemic Control")
    assert_equal({ "Poor Glycemic Control (GPRA)" => [ "990072" ] }, poor.fetch("numerator"))
    assert_equal %w[990071 990072], poor.fetch("denominator").sort

    good = result.fetch("Good Glycemic Control")
    assert_equal({ "Good Glycemic Control" => [ "990071" ] }, good.fetch("numerator"))
    assert_equal %w[990071 990072], good.fetch("denominator").sort

    adult = result.fetch("Depression Screening")
    assert_equal({ "Documented Depression Screening (18+ UP) (GPRA)" => [ "990061" ] }, adult.fetch("numerator"))
    assert_equal %w[990059 990060 990061], adult.fetch("denominator").sort
    refute_includes adult.fetch("denominator"), "990081"
    refute_includes adult.fetch("numerator").values.flatten, "990081"

    teen = result.fetch("Depression Screening 12-17")
    assert_equal(
      { "Documented Depression Screening (12-17 UP) (GPRA)" => [ "990081" ] },
      teen.fetch("numerator")
    )
    assert_equal [ "990081" ], teen.fetch("denominator")
    refute_includes teen.fetch("denominator"), "990061"
  end

  private

  def assert_shared_description_error(error, *, fragments:)
    message = error.message
    assert_match(/description is shared by/, message, "expected shared-description prefix: #{message}")
    fragments.each do |fragment|
      assert_includes message, fragment, "expected shared-description detail: #{message}"
    end
  end

  def five_measures_fixture_lines = File.readlines(FIVE_MEASURES_FIXTURE, chomp: true)

  def parse_five_measures(lines, measures: default_five_measures, period: PERIOD)
    REPORT.parse(lines, measures: measures, descriptions: FIVE_MEASURES_DESCRIPTIONS, period: period)
  end

  def default_five_measures
    [
      REPORT::GLYCEMIC_CONTROL,
      REPORT::GOOD_GLYCEMIC_CONTROL,
      REPORT::BP_CONTROL,
      REPORT::DEPRESSION_SCREENING,
      REPORT::DEPRESSION_SCREENING_12_17
    ]
  end

  def with_five_measures_run_stubs(twin, site_parameters: nil, queue: nil, wait: nil, report_output: nil, gets: nil)
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    site_parameters ||= [
      { location: { ien: DIVISION.fetch(:ien) },
        community_taxonomy: { ien: 7, name: "ZZROOK PARITY COMMUNITIES" } }
    ]
    queue ||= ->(**) { { report_ien: 1, raw: "" } }
    wait ||= ->(*) { { status: RpmsRpc::Crs::COMPLETED } }
    report_output ||= ->(*) { five_measures_fixture_lines }

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      site_parameters
    end

    queue_stub = lambda do |*_, **kwargs|
      twin.record(:queue_patient_lists, [], kwargs)
      queue.call(**kwargs)
    end

    wait_stub = lambda do |*args, **kwargs|
      twin.record(:wait_for_report, args, kwargs)
      wait.call(*args, **kwargs)
    end

    output_stub = lambda do |*args, **kwargs|
      twin.record(:report_output, args, kwargs)
      report_output.call(*args, **kwargs)
    end

    default_gets = lambda do |*, **kwargs|
      twin.record(:gets_entry, [], kwargs)
      ien = kwargs.fetch(:iens).to_s.delete_suffix(",").to_i
      text = FIVE_MEASURES_DESCRIPTIONS.fetch(ien) { raise "unexpected list ien #{ien}" }
      { fields: { "1101" => { internal: text, external: text, text: [ text ] } }, error: false, malformed: false }
    end
    gets_stub = if gets
      lambda do |*args, **kwargs|
        twin.record(:gets_entry, [], kwargs)
        gets.call(*args, **kwargs)
      end
    else
      default_gets
    end

    RpmsRpc::Crs.stub(:site_parameters, site_stub) do
      RpmsRpc::Crs.stub(:queue_patient_lists, queue_stub) do
        RpmsRpc::Crs.stub(:wait_for_report, wait_stub) do
          RpmsRpc::Crs.stub(:report_output, output_stub) do
            RpmsRpc::DdrFileman.stub(:gets_entry, gets_stub) do
              yield
            end
          end
        end
      end
    end
  end
end
