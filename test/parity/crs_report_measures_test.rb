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
    4 => "List of diabetic patients with poor Glycemic control (A1c than (>) 9).",
    555 => "List of diabetic patients with good Glycemic control (A1c less than (<) 8)."
  }.freeze

  BP_LIST_DESCRIPTIONS = {
    364 => "List of hypertensive patients with BP <140/90.",
    365 => "List of hypertensive patients with BP >=140/90 or no BP documented."
  }.freeze

  DEPRESSION_LIST_DESCRIPTIONS = {
    40 => "List of User Population patients 18+ screened for depression/diagnosed with mood disorder.",
    41 => "List of User Population patients 18+ not screened for depression/diagnosed with mood disorder.",
    238 => "List of User Population patients 12-17 screened for depression/diagnosed with mood disorder.",
    244 => "List of User Population patients 12-17 not screened for depression/diagnosed with mood disorder."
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
    expected = [
      REPORT::GLYCEMIC_CONTROL,
      REPORT::BP_CONTROL,
      REPORT::DEPRESSION_SCREENING,
      REPORT::DEPRESSION_SCREENING_12_17
    ]
    assert_equal expected, REPORT::MEASURES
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
    lines = lines_without_list_blocks(
      lines,
      "List of User Population patients 18+ screened for depression/diagnosed"
    )

    start = summary_page_form_feed_index(lines, page_number: 7)
    insert_at = start + 1
    while insert_at < lines.size && !dashes_rule?(lines[insert_at])
      insert_at += 1
    end
    insert_at += 1
    lines.insert(insert_at, *description_lines)

    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines) }
    assert_includes error.message,
      "Depression Screening list Documented Depression Screening (18+ UP) (GPRA): description not found"
  end

  def test_parse_raises_when_patient_row_follows_summary_shaped_continuation_after_list_41
    lines = three_measures_fixture_lines.dup
    up_ac_idx = lines.index.with_index { |line, idx|
      line.to_s.strip == "UP,AC" && lines[idx - 1].to_s.include?("990060")
    }
    flunk("fixture missing list 41 UP,AC evidence line for 990060") if up_ac_idx.nil?

    insert_at = up_ac_idx + 1
    lines.insert(insert_at, *summary_shaped_continuation_page_with_extra_depression_patient)

    assert_parse_summary_skip_guard_raises(lines)
  end

  def test_parse_raises_when_form_feed_before_page_19_is_glued_to_sensitive_banner
    lines = three_measures_fixture_lines.dup
    page_19_ff = page_form_feed_index(lines, page_number: 19)
    sensitive_idx = page_19_ff + 1
    sensitive_idx += 1 while sensitive_idx < lines.size && lines[sensitive_idx].to_s.strip.empty?

    lines[sensitive_idx] = "\f#{lines[sensitive_idx]}"
    lines.slice!(page_19_ff)

    assert_parse_summary_skip_guard_raises(lines)
  end

  def test_parse_raises_when_form_feed_before_page_19_is_deleted
    lines = three_measures_fixture_lines.dup
    page_19_ff = page_form_feed_index(lines, page_number: 19)
    lines.slice!(page_19_ff)

    assert_parse_summary_skip_guard_raises(lines)
  end

  def test_parse_raises_when_list_364_resumes_after_summary_page_on_bp_control
    lines = three_measures_fixture_lines.dup
    htn_pt_idx = lines.index { |line| line.start_with?("HTN PT") && line.include?("128/78") }
    flunk("fixture missing list 364 HTN PT evidence line") if htn_pt_idx.nil?

    page_18_block = summary_page_block(lines, page_number: 18)
    list_364_preamble = list_page_lines_through_column_rule(lines, page_number: 19)
    resume_patient = "ZZSYNTH,RESUME          990078 UNKNOWN       M   60  04/04/65 06/10/25  06/10/25"
    resume_evidence = "HTN PT                        128/78"

    lines.insert(htn_pt_idx + 1, *page_18_block, *list_364_preamble, resume_patient, resume_evidence)

    assert_parse_summary_skip_guard_raises(lines)
  end

  def test_parse_raises_when_forbidden_line_appears_in_summary_page_body
    template = three_measures_fixture_lines
    patient_row = "ZZSYNTH,PAGE7           990070 UNKNOWN       F   44  05/05/80 04/02/25  04/02/25"
    evidence_row = "UP                            SCREEN: 04/02/25 Meas PHQ9"
    cases = {
      "patient row and evidence" => [ patient_row, evidence_row ],
      "legend line" => [
        "UP=User Pop; AC=Active Clinical; UPDM=User Pop Diabetic; AD=Active Diabetic;"
      ],
      "column header line" => [
        "PATIENT NAME            HRN    COMMUNITY     SEX AGE DOB      LAST MEDI-  LAST "
      ],
      "total patients on list" => [ "Total # of patients on list: 0" ],
      "end of section" => [ "END OF SECTION 2" ],
      "list description at column 1" => [ "List of hypertensive patients with BP <140/90." ],
      "sensitive information banner" => [ "                       ***** SENSITIVE INFORMATION *****" ]
    }

    cases.each do |label, inserted_lines|
      lines = template.dup
      insert_at = summary_page_body_insert_index(lines, page_number: 7)
      lines.insert(insert_at, *inserted_lines)

      error = assert_raises(OUTPUT_ERROR, "expected OutputError for #{label} in summary body") do
        parse_three_measures(lines)
      end
      refute_includes error.message, "description not found",
        "summary body #{label} should not fail as missing description (#{error.message})"
    end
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
    assert_equal({ 3 => [ 4, 555, 2, 3 ], 171 => [ 364, 365 ], 26 => [ 40, 41, 238, 244 ] }, lists)
    expected = REPORT.parse(
      fixture_lines,
      measures: REPORT::MEASURES,
      descriptions: THREE_MEASURES_DESCRIPTIONS,
      period: period
    )
    assert_equal expected, result

    gets_iens = twin.calls_to(:gets_entry).map { |call| call.kwargs.fetch(:iens).to_s }
    assert_equal %w[4, 555, 2, 3, 364, 365, 40, 41, 238, 244,].sort, gets_iens.sort
    assert_equal gets_iens.size, gets_iens.uniq.size
  end

  private

  def bare_form_feed?(line) = line.to_s.match?(/\A[ \t]*\f[ \t]*\z/)

  def dashes_rule?(line) = line.to_s.strip.match?(/\A-{5,}\z/)

  def page_form_feed_index(lines, page_number:)
    page_re = /Page #{page_number}\s*\z/
    page_line_idx = lines.index { |line| line.strip.match?(page_re) }
    flunk("fixture has no page line matching /Page #{page_number}\\s*\\z/") if page_line_idx.nil?

    idx = page_line_idx
    idx -= 1 while idx.positive? && !bare_form_feed?(lines[idx])
    unless bare_form_feed?(lines[idx])
      flunk("fixture page #{page_number}: no bare form feed preceding the page line")
    end

    idx
  end

  def summary_page_form_feed_index(lines, page_number:)
    index = page_form_feed_index(lines, page_number: page_number)
    header_lines = header_lines_through_dashed_rule(lines, form_feed_index: index)
    page_re = /Page #{page_number}\s*\z/

    summary_page = header_lines.any? { |text| text.strip.match?(page_re) } &&
      header_lines.any? { |text| text.include?("Previous Year Period:") } &&
      header_lines.none? { |text| text.include?("All Patients") }
    unless summary_page
      flunk("fixture page #{page_number} is not a summary page (need Previous Year Period and no All Patients)")
    end

    index
  end

  def header_lines_through_dashed_rule(lines, form_feed_index:)
    out = []
    cursor = form_feed_index + 1
    while cursor < lines.size && !dashes_rule?(lines[cursor])
      out << lines[cursor].to_s
      cursor += 1
    end
    flunk("fixture page at form feed #{form_feed_index} has no closing dashed rule") unless dashes_rule?(lines[cursor])

    out
  end

  def summary_page_body_insert_index(lines, page_number:)
    start = summary_page_form_feed_index(lines, page_number: page_number)
    cursor = start + 1
    while cursor < lines.size && !dashes_rule?(lines[cursor])
      cursor += 1
    end
    cursor + 1
  end

  def summary_page_block(lines, page_number:)
    start = summary_page_form_feed_index(lines, page_number: page_number)
    finish = lines.index.with_index { |line, idx| idx > start && bare_form_feed?(line) }
    flunk("fixture summary page #{page_number} has no following form feed") if finish.nil?

    lines[start...finish]
  end

  def list_page_lines_through_column_rule(lines, page_number:)
    start = page_form_feed_index(lines, page_number: page_number)
    dashed_count = 0
    out = []
    lines[start..].each do |line|
      out << line
      next unless dashes_rule?(line)

      dashed_count += 1
      break if dashed_count >= 2
    end
    unless dashed_count >= 2
      flunk("fixture list page #{page_number} has no column-header dashed rule after preamble")
    end

    out
  end

  def summary_shaped_continuation_page_with_extra_depression_patient
    patient_line = "ZZSYNTH,EXTRA           990077 UNKNOWN       M   59  04/04/65 02/10/25  02/10/25"
    evidence_line = "UP                            "
    [
      "\f",
      "",
      "                       ***** SENSITIVE INFORMATION *****",
      "   SM                              Dec 07, 2026   Section 2 of 2, Page 15",
      "",
      "                   *** IHS 2025 GPRA/GPRAMA Patient List ***",
      "                                DEMO IHS CLINIC",
      "                  Report Period: Jan 01, 2025 to Dec 31, 2025",
      "              Previous Year Period:  Jan 01, 2024 to Dec 31, 2024",
      "                 Baseline Period:  Jan 01, 2010 to Dec 31, 2010",
      "-" * 80,
      patient_line,
      evidence_line
    ]
  end

  def assert_parse_summary_skip_guard_raises(lines)
    error = assert_raises(OUTPUT_ERROR) { parse_three_measures(lines) }
    refute_includes error.message, "description not found"
    error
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
