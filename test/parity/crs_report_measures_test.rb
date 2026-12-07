# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_report"

class CrsReportMeasuresTest < Minitest::Test
  include ParityHarness::RpcDoubles

  REPORT = ParityHarness::CrsReport
  OUTPUT_ERROR = ParityHarness::CrsReport::OutputError
  THREE_MEASURES_FIXTURE = File.expand_path("fixtures/crs_npl_three_measures.txt", __dir__)
  GLYCEMIC_FIXTURE = File.expand_path("fixtures/crs_npl_glycemic_control.txt", __dir__)
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  GLYCEMIC_DESCRIPTIONS = {
    2 => "List of diabetic patients with a documented A1c.",
    3 => "List of diabetic patients without a documented A1c.",
    4 => "List of diabetic patients with poor Glycemic control (A1c than (>) 9)."
  }.freeze

  BP_LIST_DESCRIPTIONS = {
    364 => "List of hypertensive patients with BP <140/90.",
    365 => "List of hypertensive patients with BP >=140/90 or no BP documented."
  }.freeze

  DEPRESSION_LIST_DESCRIPTIONS = {
    40 => "List of User Population patients 18+ screened for depression/diagnosed with mood disorder.",
    41 => "List of User Population patients 18+ not screened for depression/diagnosed with mood disorder."
  }.freeze

  THREE_MEASURES_DESCRIPTIONS = GLYCEMIC_DESCRIPTIONS
    .merge(BP_LIST_DESCRIPTIONS)
    .merge(DEPRESSION_LIST_DESCRIPTIONS)
    .freeze

  EXPECTED_BP_CONTROL = REPORT::Measure.new(
    name: "Controlling High Blood Pressure - Million Hearts",
    indicator: 171,
    denominator_code: "HTN PT",
    lists: {
      numerator: { 364 => "Controlled BP (GPRA)" },
      denominator: { 364 => "Controlled BP (GPRA)", 365 => "Not Controlled BP (GPRA)" },
      exclusion: {}
    }
  )

  EXPECTED_DEPRESSION_SCREENING = REPORT::Measure.new(
    name: "Depression Screening",
    indicator: 26,
    denominator_code: "UP",
    lists: {
      numerator: { 40 => "Documented Depression Screening (18+ UP) (GPRA)" },
      denominator: {
        40 => "Documented Depression Screening (18+ UP) (GPRA)",
        41 => "No Documented Depression Screening (18+ UP) (GPRA)"
      },
      exclusion: {}
    }
  )

  def three_measures_fixture_lines = File.readlines(THREE_MEASURES_FIXTURE, chomp: true)

  def parse_three_measures(lines, measures: default_three_measures, period: PERIOD)
    REPORT.parse(lines, measures: measures, descriptions: THREE_MEASURES_DESCRIPTIONS, period: period)
  end

  def default_three_measures
    [ REPORT::GLYCEMIC_CONTROL, REPORT::BP_CONTROL, REPORT::DEPRESSION_SCREENING ]
  end

  # -- measure constants --------------------------------------------------------

  def test_bp_control_constant_matches_twin_lists
    assert_equal EXPECTED_BP_CONTROL, REPORT::BP_CONTROL
  end

  def test_depression_screening_constant_matches_twin_lists
    assert_equal EXPECTED_DEPRESSION_SCREENING, REPORT::DEPRESSION_SCREENING
  end

  def test_measures_lists_glycemic_bp_and_depression_in_order
    assert_equal [ REPORT::GLYCEMIC_CONTROL, REPORT::BP_CONTROL, REPORT::DEPRESSION_SCREENING ], REPORT::MEASURES
  end

  # -- parse three-measures fixture ---------------------------------------------

  def test_parse_three_measures_fixture_membership_for_all_measures
    result = parse_three_measures(three_measures_fixture_lines)

    bp = result.fetch("Controlling High Blood Pressure - Million Hearts")
    assert_equal({ "Controlled BP (GPRA)" => [ "990060" ] }, bp.fetch("numerator"))
    assert_equal [ "990060" ], bp.fetch("denominator")
    assert_equal({}, bp.fetch("exclusion"))
    bp_patient = bp.dig("patients", "990060")
    assert_equal [ "HTN PT" ], bp_patient.fetch("denominators")

    depression = result.fetch("Depression Screening")
    assert_equal({ "Documented Depression Screening (18+ UP) (GPRA)" => [ "990061" ] }, depression.fetch("numerator"))
    assert_equal %w[990059 990060 990061], depression.fetch("denominator")

    glycemic = result.fetch("Diabetes: Glycemic Control")
    assert_equal({ "Poor Glycemic Control (GPRA)" => [] }, glycemic.fetch("numerator"))
    assert_equal [], glycemic.fetch("denominator")
  end

  def test_parse_three_measures_fixture_with_bp_control_only
    result = parse_three_measures(three_measures_fixture_lines, measures: [ REPORT::BP_CONTROL ])
    bp = result.fetch("Controlling High Blood Pressure - Million Hearts")

    assert_equal({ "Controlled BP (GPRA)" => [ "990060" ] }, bp.fetch("numerator"))
    assert_equal [ "990060" ], bp.fetch("denominator")
    assert_equal({}, bp.fetch("exclusion"))
    assert_equal [ "HTN PT" ], bp.dig("patients", "990060", "denominators")
  end

  def test_parse_three_measures_fixture_with_depression_screening_only
    result = parse_three_measures(three_measures_fixture_lines, measures: [ REPORT::DEPRESSION_SCREENING ])
    depression = result.fetch("Depression Screening")

    assert_equal({ "Documented Depression Screening (18+ UP) (GPRA)" => [ "990061" ] }, depression.fetch("numerator"))
    assert_equal %w[990059 990060 990061], depression.fetch("denominator")
  end

  # -- missing measure lists ----------------------------------------------------

  def test_parse_raises_when_bp_control_lists_are_absent_from_output
    lines = lines_without_list_blocks(
      three_measures_fixture_lines,
      "List of hypertensive patients with BP <140/90.",
      "List of hypertensive patients with BP >=140/90 or no BP documented."
    )

    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines) }
    assert_includes error.message,
      "Controlling High Blood Pressure - Million Hearts list Controlled BP (GPRA): description not found"
  end

  def test_parse_raises_when_depression_screening_numerator_list_is_absent_from_output
    lines = lines_without_list_blocks(
      three_measures_fixture_lines,
      "List of User Population patients 18+ screened for depression/diagnosed"
    )

    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines) }
    assert_includes error.message,
      "Depression Screening list Documented Depression Screening (18+ UP) (GPRA): description not found"
  end

  # -- HTN PT evidence rules ----------------------------------------------------

  def test_parse_raises_when_htn_pt_evidence_appears_on_a_depression_list
    lines = three_measures_fixture_lines.dup
    patient_idx = lines.index { |l| l.include?("990061") && l.include?("CRSDEP") }
    lines[patient_idx + 1] = "HTN PT                        SCREEN: 04/02/25 Meas PHQ9"

    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines, measures: [ REPORT::DEPRESSION_SCREENING ]) }
    assert_match(/unknown denominator code|malformed denominator codes/, error.message)
  end

  def test_parse_raises_when_bare_htn_evidence_appears_on_bp_numerator_list
    lines = three_measures_fixture_lines.dup
    idx = lines.index { |l| l.start_with?("HTN PT") }
    lines[idx] = "HTN                           128/78"

    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines, measures: [ REPORT::BP_CONTROL ]) }
    assert_includes error.message, "unknown denominator code HTN"
  end

  def test_parse_raises_when_htn_pt_up_evidence_appears_on_bp_numerator_list
    lines = three_measures_fixture_lines.dup
    idx = lines.index { |l| l.start_with?("HTN PT") }
    lines[idx] = "HTN PT,UP                     128/78"

    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines, measures: [ REPORT::BP_CONTROL ]) }
    assert_match(/unknown denominator code|malformed denominator codes/, error.message)
  end

  # -- summary pages ------------------------------------------------------------

  def test_parse_raises_when_a_summary_page_header_has_no_closing_dashed_rule
    lines = three_measures_fixture_lines.dup
    start = summary_page_form_feed_index(lines, page_number: 7)
    flunk("fixture has no summary page 7") if start.nil?

    cursor = start + 1
    while cursor < lines.size && !bare_form_feed?(lines[cursor])
      break if dashes_rule?(lines[cursor])

      cursor += 1
    end
    lines.slice!(cursor) if cursor < lines.size && dashes_rule?(lines[cursor])

    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines) }
    assert_includes error.message, "page header"
  end

  def test_parse_raises_when_a_requested_list_description_appears_only_on_a_summary_page
    lines = three_measures_fixture_lines.dup
    description_lines = [
      "List of User Population patients 18+ screened for depression/diagnosed ",
      "with mood disorder."
    ]
    start = summary_page_form_feed_index(lines, page_number: 7)
    insert_at = start + 1
    while insert_at < lines.size && !dashes_rule?(lines[insert_at])
      insert_at += 1
    end
    insert_at += 1
    lines.insert(insert_at, *description_lines)

    lines = lines_without_list_blocks(
      lines,
      "List of User Population patients 18+ screened for depression/diagnosed"
    )

    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines) }
    assert_includes error.message,
      "Depression Screening list Documented Depression Screening (18+ UP) (GPRA): description not found"
  end

  # -- run queue payload --------------------------------------------------------

  def test_run_with_default_measures_queues_all_three_indicator_lists
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    queued = nil
    period = PERIOD
    report = REPORT.new(twin)
    fixture_lines = three_measures_fixture_lines

    result = with_three_measures_run_stubs(
      twin,
      report_output: ->(*) { fixture_lines },
      queue: lambda { |**kwargs|
        queued = kwargs
        { report_ien: 42, raw: "" }
      }
    ) do
      report.run(period: period)
    end

    refute_nil queued, "queue_patient_lists must be called"
    lists = queued.fetch(:lists)
    assert_equal({ 3 => [ 4, 2, 3 ], 171 => [ 364, 365 ], 26 => [ 40, 41 ] }, lists)
    expected = REPORT.parse(
      fixture_lines,
      measures: REPORT::MEASURES,
      descriptions: THREE_MEASURES_DESCRIPTIONS,
      period: period
    )
    assert_equal expected, result

    gets_iens = twin.calls_to(:gets_entry).map { |call| call.kwargs.fetch(:iens).to_s }
    assert_equal %w[4, 2, 3, 364, 365, 40, 41,].sort, gets_iens.sort
    assert_equal gets_iens.size, gets_iens.uniq.size
  end

  private

  def bare_form_feed?(line) = line.to_s.match?(/\A[ \t]*\f[ \t]*\z/)

  def dashes_rule?(line) = line.to_s.strip.match?(/\A-{5,}\z/)

  def summary_page_form_feed_index(lines, page_number:)
    page_re = /Page #{page_number}\s*\z/
    lines.each_with_index do |line, index|
      next unless bare_form_feed?(line)

      header_lines = []
      offset = 1
      while index + offset < lines.size && !dashes_rule?(lines[index + offset])
        header_lines << lines[index + offset].to_s
        offset += 1
      end
      next unless index + offset < lines.size && dashes_rule?(lines[index + offset])
      next if header_lines.empty?

      summary_page = header_lines.any? { |text| text.strip.match?(page_re) } &&
        header_lines.any? { |text| text.include?("Previous Year Period:") } &&
        !header_lines.any? { |text| text.include?("All Patients") }
      return index if summary_page
    end
    nil
  end

  def lines_without_list_blocks(lines, *description_prefixes)
    out = lines.dup
    description_prefixes.each do |prefix|
      start = out.index { |line| line.start_with?(prefix) }
      next if start.nil?

      finish = out.index.with_index { |line, index| index > start && bare_form_feed?(line) }
      out.slice!(start..finish) if finish
    end
    out
  end

  def with_three_measures_run_stubs(twin, site_parameters: nil, queue: nil, wait: nil, report_output: nil, gets: nil)
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    site_parameters ||= [
      { location: { ien: DIVISION.fetch(:ien) },
        community_taxonomy: { ien: 7, name: "ZZROOK PARITY COMMUNITIES" } }
    ]
    queue ||= ->(**) { { report_ien: 1, raw: "" } }
    wait ||= ->(*) { { status: RpmsRpc::Crs::COMPLETED } }
    report_output ||= ->(*) { File.readlines(GLYCEMIC_FIXTURE, chomp: true) }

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
      text = THREE_MEASURES_DESCRIPTIONS.fetch(ien) { raise "unexpected list ien #{ien}" }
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
