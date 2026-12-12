# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_report"

class CrsReportRemainingMeasuresTest < Minitest::Test
  include ParityHarness::RpcDoubles

  REPORT = ParityHarness::CrsReport
  OUTPUT_ERROR = ParityHarness::CrsReport::OutputError
  THREE_MEASURES_FIXTURE = File.expand_path("fixtures/crs_npl_three_measures.txt", __dir__)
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
      numerator: {
        4 => "Poor Glycemic Control (GPRA)",
        555 => "Good Glycemic Control"
      },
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

  def test_glycemic_control_constant_includes_good_and_poor_numerator_lists
    assert_equal EXPECTED_GLYCEMIC_CONTROL, REPORT::GLYCEMIC_CONTROL
  end

  def test_depression_screening_12_17_constant_matches_twin_lists
    assert_equal EXPECTED_DEPRESSION_SCREENING_12_17, REPORT::DEPRESSION_SCREENING_12_17
  end

  def test_measures_lists_glycemic_bp_depression_18_and_12_17_in_order
    expected = [
      REPORT::GLYCEMIC_CONTROL,
      REPORT::BP_CONTROL,
      REPORT::DEPRESSION_SCREENING,
      REPORT::DEPRESSION_SCREENING_12_17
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
      report.run(period: PERIOD)
    end

    refute_nil queued, "queue_patient_lists must be called"
    lists = queued.fetch(:lists)
    assert_equal({ 3 => [ 4, 555, 2, 3 ], 171 => [ 364, 365 ], 26 => [ 40, 41, 238, 244 ] }, lists)

    gets_iens = twin.calls_to(:gets_entry).map { |call| call.kwargs.fetch(:iens).to_s }
    assert_equal %w[4, 555, 2, 3, 364, 365, 40, 41, 238, 244,].sort, gets_iens.sort
    assert_equal gets_iens.size, gets_iens.uniq.size
  end

  def test_run_rejects_duplicate_measure_instances
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    report = REPORT.new(twin)
    measures = REPORT::MEASURES + [ REPORT::DEPRESSION_SCREENING ]

    error = assert_raises(ArgumentError) do
      with_five_measures_run_stubs(twin) { report.run(period: PERIOD, measures: measures) }
    end
    assert_match(/more than once|duplicate/i, error.message)
  end

  def test_parse_five_measures_fixture_separates_glycemic_numerators_and_depression_age_cohorts
    result = parse_five_measures(five_measures_fixture_lines)

    glycemic = result.fetch("Diabetes: Glycemic Control")
    assert_equal(
      {
        "Poor Glycemic Control (GPRA)" => [ "990072" ],
        "Good Glycemic Control" => [ "990071" ]
      },
      glycemic.fetch("numerator")
    )
    assert_equal %w[990071 990072], glycemic.fetch("denominator").sort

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

  def three_measures_fixture_lines = File.readlines(THREE_MEASURES_FIXTURE, chomp: true)

  def parse_five_measures(lines, measures: default_four_measures, period: PERIOD)
    REPORT.parse(lines, measures: measures, descriptions: FIVE_MEASURES_DESCRIPTIONS, period: period)
  end

  def default_four_measures
    [
      REPORT::GLYCEMIC_CONTROL,
      REPORT::BP_CONTROL,
      REPORT::DEPRESSION_SCREENING,
      REPORT::DEPRESSION_SCREENING_12_17
    ]
  end

  def five_measures_fixture_lines
    lines = three_measures_fixture_lines.dup

    documented_idx = lines.index { |line| line == "List of diabetic patients with a documented A1c." }
    flunk("fixture missing documented A1c list") if documented_idx.nil?

    total_idx = lines.index.with_index { |line, idx|
      idx > documented_idx && line == "Total # of patients on list: 0"
    }
    flunk("fixture missing total on documented A1c list") if total_idx.nil?

    patient_good = "PARITY,SYNTHGLYGOOD     990071 UNKNOWN       F   54  03/03/70 09/10/25  09/10/25"
    patient_poor = "PARITY,SYNTHGLYPOOR     990072 UNKNOWN       M   59  04/04/65 02/10/25  02/10/25"
    evidence = "UPDM                          "
    lines.slice!(total_idx)
    lines.insert(total_idx, patient_poor, evidence, patient_good, evidence)

    poor_idx = lines.index { |line| line.start_with?("List of diabetic patients with poor Glycemic control") }
    flunk("fixture missing poor glycemic list") if poor_idx.nil?

    poor_total_idx = lines.index.with_index { |line, idx|
      idx > poor_idx && line == "Total # of patients on list: 0"
    }
    lines.slice!(poor_total_idx)
    lines.insert(poor_total_idx, patient_poor, evidence)

    good_list_page = list_page(
      description: "List of diabetic patients with good Glycemic control (A1c less than (<) 8).",
      patients: [ [ patient_good, evidence ] ]
    )
    lines.insert(poor_idx, *good_list_page)

    teen_patient = "PARITY,SYNTHTEENSCRN     990081 UNKNOWN       F   15  06/06/10 04/02/25  04/02/25"
    teen_evidence = "UP                            SCREEN: 04/02/25 Meas PHQ9"
    teen_pages = [
      list_page(
        description: DEPRESSION_12_17_DESCRIPTIONS.fetch(238),
        patients: [ [ teen_patient, teen_evidence ] ]
      ),
      list_page(
        description: DEPRESSION_12_17_DESCRIPTIONS.fetch(244),
        patients: []
      )
    ].flatten
    lines.concat(teen_pages)

    lines
  end

  def list_page(description:, patients:)
    header = [
      "\f",
      "                       ***** SENSITIVE INFORMATION *****",
      "   SM                              Dec 07, 2026   Section 2 of 2, Page 99",
      "",
      "                  ***  IHS 2025 GPRA/GPRAMA Patient List  ***",
      "                             CRS 2025, Version 25.1",
      "                                DEMO IHS CLINIC",
      "                  Report Period: Jan 01, 2025 to Dec 31, 2025",
      "                                  All Patients",
      "",
      "--------------------------------------------------------------------------------",
      description,
      "",
      "UP=User Pop; AC=Active Clinical; UPDM=User Pop Diabetic; AD=Active Diabetic;",
      "AAD=Active Adult Diabetic; PREG=Pregnant Female; IMM=Active IMM Pkg Pt; ",
      "CHD=Active Coronary Heart Disease; HR=High Risk Patient",
      "PATIENT NAME            HRN    COMMUNITY     SEX AGE DOB      LAST MEDI-  LAST ",
      " DENOMINATOR                  NUMERATOR                       CAL VISIT   VISIT",
      "--------------------------------------------------------------------------------"
    ]
    body = patients.flat_map { |row, ev| [ row, ev ] }
    footer = patients.empty? ? [ "Total # of patients on list: 0", "" ] : [ "", "" ]
    header + body + footer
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