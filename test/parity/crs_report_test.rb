# frozen_string_literal: true

require "test_helper"
require "json"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_report"

class CrsReportTest < Minitest::Test
  include ParityHarness::RpcDoubles

  REPORT = ParityHarness::CrsReport
  REPORT_ERROR = ParityHarness::CrsReport::Error
  OUTPUT_ERROR = ParityHarness::CrsReport::OutputError
  BQI_OK_REPLY = "7\u0000I00010RESULT^T01024MSG^I00010CTXIEN\u001E1^^3472\u001E"
  SUPPORT_DIR = File.expand_path("../../features/parity/support", __dir__)
  FIXTURE = File.expand_path("fixtures/crs_npl_glycemic_control.txt", __dir__)

  GLYCEMIC_DESCRIPTIONS = {
    2 => "List of diabetic patients with a documented A1c.",
    3 => "List of diabetic patients without a documented A1c.",
    4 => "List of diabetic patients with poor Glycemic control (A1c than (>) 9)."
  }.freeze
  GLYCEMIC_MEASURES = [ REPORT::GLYCEMIC_CONTROL ].freeze

  M_SIGNS = [ /yottadb/i, /\^DIE\b/, /\^DIC\b/, /\^DIQ\b/, /\^XLFDT/, /\^BGPXDU/, /IO\.popen/, /\bHALT\b/, /ydb_gbldir/ ].freeze

  def fixture_lines = File.readlines(FIXTURE, chomp: true)

  SECOND_PATIENT_LINE = "ZZSYNTH,SECOND          990061 SYNTH VLG     M   40  01/01/85 09/10/25  09/10/25"
  THIRD_PATIENT_LINE = "ZZSYNTH,THIRD           990062 SYNTH VLG     M   41  01/01/84 09/10/25  09/10/25"
  EVIDENCE_LINE = "UPDM,AD,AAD"
  NUMERATOR_COLUMN_INDEX = File.readlines(FIXTURE, chomp: true).find { |l|
    l.include?("DENOMINATOR") && l.include?("NUMERATOR")
  }.index("NUMERATOR")
  POOR_CONTROL_DESCRIPTION_THREE_LINES = [
    "List of diabetic patients with",
    "poor Glycemic control (A1c than",
    "(>) 9)."
  ].freeze

  def parse(lines, measures: GLYCEMIC_MEASURES, descriptions: GLYCEMIC_DESCRIPTIONS, period: nil)
    kwargs = { measures: measures, descriptions: descriptions }
    kwargs[:period] = period unless period.nil?
    REPORT.parse(lines, **kwargs)
  end

  def list_header_start(lines, description)
    lines.index { |l| l.start_with?(description) }
  end

  def without_documented_a1c_header
    "List of diabetic patients without a documented A1c."
  end

  def documented_a1c_header
    "List of diabetic patients with a documented A1c."
  end

  def poor_control_header
    "List of diabetic patients with poor Glycemic control (A1c than (>) 9)."
  end

  def lines_through_end_of_report(lines)
    idx = lines.index { |l| l.to_s.strip == "END OF REPORT" }
    idx.nil? ? lines : lines[...(idx + 1)]
  end

  # -- parse: fixture -----------------------------------------------------------

  def test_parse_fixture_puts_the_patient_in_the_denominator_not_the_poor_control_numerator
    result = parse(fixture_lines)
    measure = result.fetch("Diabetes: Glycemic Control")

    assert_includes measure.fetch("denominator"), "990060"
    assert_equal [], measure.dig("numerator", "Poor Glycemic Control (GPRA)")
    assert_equal({}, measure.fetch("exclusion"))

    patient = measure.dig("patients", "990060")
    assert_equal "ZZROOKPARITY,PG", patient.fetch("name")
    assert_equal %w[UPDM AD AAD], patient.fetch("denominators")

    assert_equal result, JSON.parse(JSON.generate(result))
  end

  def test_parse_puts_the_patient_in_the_numerator_when_the_fixture_shows_poor_control
    lines = fixture_lines
    start = lines.index { |l| l.include?("poor Glycemic control") }
    total_idx = lines.index.with_index { |l, i| i > start && l.start_with?("Total # of patients on list: 0") }
    lines[total_idx] = "ZZROOKPARITY,PG         990060 SYNTHVLG      F   54  03/03/70 09/10/25  09/10/25"
    lines.insert(total_idx + 1, "UPDM,AD,AAD")

    result = parse(lines)
    numerators = result.dig("Diabetes: Glycemic Control", "numerator", "Poor Glycemic Control (GPRA)")

    assert_equal [ "990060" ], numerators
  end

  def test_parse_puts_the_patient_in_the_numerator_when_numerator_evidence_contains_commas
    lines = fixture_lines.dup
    list3_start = list_header_start(lines, without_documented_a1c_header)
    list3_evidence_idx = lines.index.with_index { |l, i|
      i > list3_start && l.strip.start_with?("UPDM") && lines[i - 1].include?("990060")
    }
    lines[list3_evidence_idx] = "UPDM".ljust(NUMERATOR_COLUMN_INDEX)

    poor_start = list_header_start(lines, poor_control_header)
    total_idx = lines.index.with_index { |l, i| i > poor_start && l.start_with?("Total # of patients on list: 0") }
    lines[total_idx] = "ZZROOKPARITY,PG         990060 SYNTHVLG      F   54  03/03/70 09/10/25  09/10/25"
    numerator_text = "A1C 10.2 03/10/25, HGB A1C, LOINC 4548-4"
    lines.insert(total_idx + 1, evidence_line_with_numerator_in_column(EVIDENCE_LINE, numerator_text))

    result = parse(lines)
    numerators = result.dig("Diabetes: Glycemic Control", "numerator", "Poor Glycemic Control (GPRA)")

    assert_equal [ "990060" ], numerators
  end

  def test_parse_omits_a_denominator_list_patient_whose_evidence_lacks_the_denominator_code
    lines = fixture_lines
    header = "List of diabetic patients without a documented A1c."
    start_idx = lines.index { |l| l.start_with?(header) }
    evidence_idx = lines.index.with_index { |l, i| i > start_idx && l.strip == "UPDM,AD,AAD" }
    lines[evidence_idx] = "AD,AAD"

    result = parse(lines)

    refute_includes result.dig("Diabetes: Glycemic Control", "denominator"), "990060"
  end

  # -- parse: OutputError -------------------------------------------------------

  def test_parse_raises_on_empty_lines
    error = assert_raises(OUTPUT_ERROR) { parse([]) }
    assert_includes error.message, "Diabetes: Glycemic Control"
  end

  def test_parse_raises_when_a_requested_list_description_is_missing
    error = assert_raises(OUTPUT_ERROR) { parse(lines_without_poor_control_section(fixture_lines)) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "description not found"
  end

  def test_parse_raises_when_a_list_section_has_no_patients_and_no_explicit_zero
    lines = fixture_lines
    header = without_documented_a1c_header
    start_idx = lines.index { |l| l.start_with?(header) }
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines.slice!(patient_idx, 2)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "neither patients nor an explicit zero"
  end

  def test_parse_raises_when_a_description_appears_more_than_once
    lines = fixture_lines
    header = lines.find { |l| l.start_with?(without_documented_a1c_header) }
    insert_at = lines.index(header)
    lines.insert(insert_at, header)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "more than once"
  end

  def test_parse_raises_when_a_patient_line_has_no_evidence_line
    lines = fixture_lines
    start_idx = list_header_start(lines, without_documented_a1c_header)
    drop = lines.index.with_index { |l, i|
      i > start_idx && l.strip == EVIDENCE_LINE && lines[i - 1].include?("990060")
    }
    lines.delete_at(drop)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "no evidence line"
  end

  def test_parse_raises_when_a_line_carries_a_mumps_error
    lines = fixture_lines + [ "MUMPS error at BGPGUTL+42" ]

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "M error"
  end

  def test_parse_raises_when_missing_evidence_is_followed_by_another_patient_line
    lines = fixture_lines
    start_idx = list_header_start(lines, without_documented_a1c_header)
    evidence_idx = lines.index.with_index { |l, i|
      i > start_idx && l.strip == EVIDENCE_LINE && lines[i - 1].include?("990060")
    }
    lines[evidence_idx] = SECOND_PATIENT_LINE

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "no evidence line"
  end

  def test_parse_raises_when_evidence_line_is_not_a_known_code
    [ "A1C 10.2", "ZZSYNTH,SECOND" ].each do |bad_evidence|
      lines = fixture_lines
      start_idx = list_header_start(lines, without_documented_a1c_header)
      evidence_idx = lines.index.with_index { |l, i|
        i > start_idx && l.strip == EVIDENCE_LINE && lines[i - 1].include?("990060")
      }
      lines[evidence_idx] = bad_evidence

      error = assert_raises(OUTPUT_ERROR) { parse(lines) }
      assert_includes error.message, "Diabetes: Glycemic Control"
      assert_includes error.message, "unknown denominator code"
    end
  end

  def test_parse_accepts_a_community_name_containing_a_space
    lines = fixture_lines
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines[patient_idx] = lines[patient_idx].sub("SYNTHVLG      ", "SYNTH VLG     ")

    result = parse(lines)
    assert_includes result.dig("Diabetes: Glycemic Control", "denominator"), "990060"
  end

  def test_parse_raises_when_end_of_report_marker_is_missing
    lines = fixture_lines
    cut = lines.index { |l| l.to_s.strip == "END OF SECTION 2" }
    lines = lines[...(cut)]

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "END OF REPORT"
  end

  def test_parse_raises_when_truncated_mid_list_after_the_first_patient_pair
    lines = fixture_lines.dup
    poor_start = list_header_start(lines, poor_control_header)
    total_idx = lines.index.with_index { |l, i| i > poor_start && l.start_with?("Total # of patients on list: 0") }
    lines[total_idx] = "ZZROOKPARITY,PG         990060 SYNTHVLG      F   54  03/03/70 09/10/25  09/10/25"
    lines.insert(total_idx + 1, EVIDENCE_LINE)
    lines.insert(total_idx + 2, SECOND_PATIENT_LINE)
    lines.insert(total_idx + 3, EVIDENCE_LINE)

    first_second = lines.index(SECOND_PATIENT_LINE)
    lines = lines[...(first_second + 2)]

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "END OF REPORT"
  end

  def test_parse_raises_when_content_follows_end_of_report
    lines = lines_through_end_of_report(fixture_lines)
    lines << "unexpected trailing content"

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "after END OF REPORT"
  end

  def test_parse_raises_when_a_form_feed_is_glued_to_a_patient_line
    lines = fixture_lines
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines[patient_idx] = "\f#{lines[patient_idx]}"

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "page header"
  end

  def test_parse_raises_when_a_page_header_lacks_its_closing_rule_before_patients
    lines = fixture_lines.dup
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines.insert(patient_idx, SECOND_PATIENT_LINE)
    lines.insert(patient_idx + 1, EVIDENCE_LINE)
    insert_at = patient_idx + 2
    header = fixture_page_header_block_without_rule
    lines.insert(insert_at, *header)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "page header"
  end

  def test_parse_raises_when_a_patient_appears_on_both_denominator_lists
    lines = fixture_lines.dup
    doc_start = list_header_start(lines, documented_a1c_header)
    total_idx = lines.index.with_index { |l, i| i > doc_start && l.start_with?("Total # of patients on list: 0") }
    lines[total_idx] = "ZZROOKPARITY,PG         990060 SYNTHVLG      F   54  03/03/70 09/10/25  09/10/25"
    lines.insert(total_idx + 1, EVIDENCE_LINE)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "on both denominator lists"
  end

  def test_parse_raises_when_a_numerator_patient_is_not_in_the_denominator
    lines = fixture_lines.dup
    poor_start = list_header_start(lines, poor_control_header)
    total_idx = lines.index.with_index { |l, i| i > poor_start && l.start_with?("Total # of patients on list: 0") }
    lines[total_idx] = SECOND_PATIENT_LINE
    lines.insert(total_idx + 1, EVIDENCE_LINE)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "not on any denominator list"
  end

  def test_parse_raises_when_the_same_hrn_appears_twice_in_one_list
    lines = fixture_lines.dup
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines.insert(patient_idx + 2, lines[patient_idx], lines[patient_idx + 1])

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "more than once in list"
  end

  def test_parse_accepts_fixture_when_report_period_matches_requested_period
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
    assert parse(fixture_lines, period: period)
  end

  def test_parse_raises_when_report_period_does_not_match_requested_period
    period = Date.new(2024, 1, 1)..Date.new(2024, 12, 31)
    error = assert_raises(OUTPUT_ERROR) { parse(fixture_lines, period: period) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "Report Period"
  end

  def test_parse_raises_when_evidence_denominator_codes_are_malformed
    malformed = [
      "UPDM, AD, AAD",
      "AD, UPDM",
      "UPDM,,AD",
      "UPDM,AD,AAD,"
    ]
    malformed.each do |bad_evidence|
      lines = fixture_lines
      start_idx = list_header_start(lines, without_documented_a1c_header)
      evidence_idx = lines.index.with_index { |l, i|
        i > start_idx && l.strip == EVIDENCE_LINE && lines[i - 1].include?("990060")
      }
      lines[evidence_idx] = bad_evidence

      error = assert_raises(OUTPUT_ERROR) { parse(lines) }
      assert_includes error.message, "Diabetes: Glycemic Control"
      assert_includes error.message, "malformed denominator codes"
    end
  end

  def test_parse_list_3_across_two_pages_includes_both_patients_in_the_denominator
    lines = fixture_lines.dup
    insert_at = list3_evidence_insert_index(lines)
    lines.insert(insert_at, *fixture_list3_continuation_block(SECOND_PATIENT_LINE, EVIDENCE_LINE))

    result = parse(lines)
    denominator = result.dig("Diabetes: Glycemic Control", "denominator")

    assert_equal %w[990060 990061].sort, denominator.sort
  end

  def test_parse_list_3_across_three_pages_includes_all_three_patients_in_the_denominator
    lines = fixture_lines.dup
    insert_at = list3_evidence_insert_index(lines)
    lines.insert(
      insert_at,
      *fixture_list3_continuation_block(SECOND_PATIENT_LINE, EVIDENCE_LINE),
      *fixture_list3_continuation_block(THIRD_PATIENT_LINE, EVIDENCE_LINE)
    )

    result = parse(lines)
    denominator = result.dig("Diabetes: Glycemic Control", "denominator")

    assert_equal %w[990060 990061 990062].sort, denominator.sort
  end

  def test_parse_raises_when_list_3_description_reappears_without_a_page_header
    lines = fixture_lines.dup
    insert_at = list3_evidence_insert_index(lines)
    continuation_size = fixture_list3_continuation_block(SECOND_PATIENT_LINE, EVIDENCE_LINE).size
    lines.insert(insert_at, *fixture_list3_continuation_block(SECOND_PATIENT_LINE, EVIDENCE_LINE))
    lines.insert(insert_at + continuation_size, without_documented_a1c_header)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "more than once"
  end

  def test_parse_raises_cannot_classify_when_list_continues_after_page_break_without_list_description
    lines = fixture_lines.dup
    insert_at = list3_evidence_insert_index(lines)
    continuation = [
      *fixture_page_header_through_dashed_rule,
      *fixture_list_column_preamble_lines,
      SECOND_PATIENT_LINE,
      EVIDENCE_LINE
    ]
    lines.insert(insert_at, *continuation)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "cannot classify"
  end

  def test_parse_raises_cannot_classify_when_patient_line_has_blank_hrn
    lines = fixture_lines.dup
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines[patient_idx] = patient_line_with_blank_hrn

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "cannot classify"
  end

  def test_parse_accepts_list_3_patient_with_blank_last_medical_visit_date
    lines = fixture_lines.dup
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines[patient_idx] = blanked = blank_patient_line_columns(lines[patient_idx], [ [ 62, 69 ] ])
    assert blanked[62, 8].strip.empty?

    result = parse(lines)
    assert_includes result.dig("Diabetes: Glycemic Control", "denominator"), "990060"
  end

  def test_parse_accepts_list_3_patient_with_both_last_visit_columns_blank
    lines = fixture_lines.dup
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines[patient_idx] = blanked = blank_patient_line_columns(lines[patient_idx], [ [ 62, 69 ], [ 72, 79 ] ])
    assert blanked[62, 8].strip.empty?
    assert blanked[72, 8].strip.empty?

    result = parse(lines)
    assert_includes result.dig("Diabetes: Glycemic Control", "denominator"), "990060"
  end

  def test_parse_raises_cannot_classify_when_patient_line_has_blank_dob
    lines = fixture_lines.dup
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines[patient_idx] = blanked = blank_patient_line_columns(lines[patient_idx], [ [ 53, 60 ] ])
    assert blanked[53, 8].strip.empty?

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "cannot classify"
  end

  def test_parse_raises_cannot_classify_when_last_medical_visit_column_holds_lone_digit
    lines = fixture_lines.dup
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    partial = blank_patient_line_columns(lines[patient_idx], [ [ 62, 68 ] ])
    buf = partial.dup
    buf[69] = "5"
    lines[patient_idx] = buf
    refute buf[62, 8].strip.empty?

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "cannot classify"
  end

  def test_parse_accepts_list_description_split_across_three_lines_at_column_one
    lines = fixture_lines.dup
    poor_start = list_header_start(lines, poor_control_header)
    lines.delete_at(poor_start)
    lines.insert(poor_start, *poor_control_description_three_lines)

    result = parse(lines)
    measure = result.fetch("Diabetes: Glycemic Control")
    refute_nil measure.fetch("numerator").fetch("Poor Glycemic Control (GPRA)")
  end

  def test_parse_raises_when_numerator_patient_lacks_denominator_code_on_another_list
    lines = fixture_lines.dup
    list3_start = list_header_start(lines, without_documented_a1c_header)
    evidence_idx = lines.index.with_index { |l, i|
      i > list3_start && l.strip == EVIDENCE_LINE && lines[i - 1].include?("990060")
    }
    lines[evidence_idx] = "AD,AAD"

    poor_start = list_header_start(lines, poor_control_header)
    total_idx = lines.index.with_index { |l, i| i > poor_start && l.start_with?("Total # of patients on list: 0") }
    lines[total_idx] = "ZZROOKPARITY,PG         990060 SYNTHVLG      F   54  03/03/70 09/10/25  09/10/25"
    lines.insert(total_idx + 1, "UPDM,AD,AAD")

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "not in the denominator"
  end

  def test_parse_raises_when_numerator_evidence_lacks_updm_while_another_list_has_updm
    lines = fixture_lines.dup
    poor_start = list_header_start(lines, poor_control_header)
    total_idx = lines.index.with_index { |l, i| i > poor_start && l.start_with?("Total # of patients on list: 0") }
    lines[total_idx] = "ZZROOKPARITY,PG         990060 SYNTHVLG      F   54  03/03/70 09/10/25  09/10/25"
    lines.insert(total_idx + 1, "AD,AAD")

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "not in the denominator"
  end

  def test_parse_raises_cannot_classify_when_hrn_is_not_preceded_by_padding_after_name
    lines = fixture_lines
    start_idx = list_header_start(lines, without_documented_a1c_header)
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines[patient_idx] = lines[patient_idx].sub("         990060", "       990060")

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "cannot classify"
  end

  def test_parse_raises_output_error_when_report_period_dates_are_not_calendar_valid
    lines = fixture_lines.dup
    lines.map! do |line|
      if line.include?("Report Period:") && line.include?("Jan 01, 2025 to Dec 31, 2025")
        line.sub("Jan 01, 2025 to Dec 31, 2025", "Feb 31, 2025 to Dec 31, 2025")
      else
        line
      end
    end
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    error = assert_raises(OUTPUT_ERROR) { parse(lines, period: period) }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "Report Period"
    refute_kind_of Date::Error, error
    refute_kind_of Date::Error, error.cause if error.respond_to?(:cause)
  end

  # -- run: RPC errors and validation -------------------------------------------

  def test_run_re_raises_crs_errors_as_crs_report_error
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    [
      [ RpmsRpc::Crs::ServerError, :report_output, ->(*) { raise RpmsRpc::Crs::ServerError, "server blew up" } ],
      [ RpmsRpc::Crs::QueueRefusedError, :queue, ->(*) { raise RpmsRpc::Crs::QueueRefusedError, "queue refused" } ],
      [ RpmsRpc::Crs::TimeoutError, :wait, ->(*) { raise RpmsRpc::Crs::TimeoutError, "timed out" } ]
    ].each do |error_class, stub_key, stub_body|
      twin = FakeTwin.new
      report = REPORT.new(twin)
      stubs = { stub_key => stub_body }

      raised = assert_raises(REPORT::Error) do
        with_run_stubs(twin, **stubs) { report.run(period: period, measures: GLYCEMIC_MEASURES) }
      end
      assert_kind_of error_class, raised.cause
    end
  end

  def test_run_raises_not_configured_without_site_parameters_for_the_operator_division
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    assert_raises(REPORT::NotConfigured) do
      with_run_stubs(twin, site_parameters: []) { report.run(period: period, measures: GLYCEMIC_MEASURES) }
    end
  end

  def test_run_requires_a_one_year_period
    twin = FakeTwin.new
    report = REPORT.new(twin)

    assert_raises(ArgumentError) { report.run(period: Date.new(2025, 1, 1)..Date.new(2025, 6, 30)) }
  end

  def test_run_queues_glycemic_control_lists_as_the_operator
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    queued = nil
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
    report = REPORT.new(twin)

    with_run_stubs(twin, queue: lambda { |**kwargs|
      queued = kwargs
      { report_ien: 42, raw: "" }
    }) do
      report.run(period: period, measures: GLYCEMIC_MEASURES)
    end

    refute_nil queued, "queue_patient_lists must be called"
    assert_equal [ 4, 2, 3 ].sort, queued.fetch(:lists).fetch(3).sort
    assert_equal Date.new(2025, 12, 31), queued.dig(:period, :ends)
  end

  def test_run_calls_crs_apis_as_the_operator
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    with_run_stubs(twin) { report.run(period: period, measures: GLYCEMIC_MEASURES) }

    %i[site_parameters queue_patient_lists wait_for_report report_output].each do |api|
      assert_operator_persona(twin, api)
    end
  end

  def test_run_raises_output_error_when_report_output_is_empty
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    assert_raises(OUTPUT_ERROR) do
      with_run_stubs(twin, report_output: ->(*) { [] }) { report.run(period: period, measures: GLYCEMIC_MEASURES) }
    end
  end

  def test_run_parsed_result_matches_parse_of_fixture_descriptions
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    result = with_run_stubs(twin) { report.run(period: period, measures: GLYCEMIC_MEASURES) }
    expected = parse(fixture_lines)

    assert_equal expected, result
  end

  def test_run_raises_output_error_when_fixture_period_does_not_match_requested_period
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2024, 1, 1)..Date.new(2024, 12, 31)

    error = assert_raises(OUTPUT_ERROR) do
      with_run_stubs(twin) { report.run(period: period, measures: GLYCEMIC_MEASURES) }
    end
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "Report Period"
  end

  def test_run_wraps_ddr_rpc_error_from_description_lookup_as_crs_report_error
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"
    require "rpms_rpc/client"

    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    raised = assert_raises(REPORT::Error) do
      with_run_stubs(twin, gets: ->(*) { raise RpmsRpc::Client::RpcError, "DDR read failed" }) do
        report.run(period: period, measures: GLYCEMIC_MEASURES)
      end
    end
    assert_kind_of RpmsRpc::Client::RpcError, raised.cause
  end

  def test_run_wraps_connection_error_from_wait_for_report_as_crs_report_error
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"
    require "rpms_rpc/client"

    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    raised = assert_raises(REPORT::Error) do
      with_run_stubs(twin, wait: ->(*) { raise RpmsRpc::Client::ConnectionError, "broker down" }) do
        report.run(period: period, measures: GLYCEMIC_MEASURES)
      end
    end
    assert_kind_of RpmsRpc::Client::ConnectionError, raised.cause
  end

  def test_run_raises_crs_report_error_when_queue_reply_has_no_report_ien
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    error = assert_raises(REPORT::Error) do
      with_run_stubs(twin, queue: ->(**) { { report_ien: nil, raw: "" } }) {
        report.run(period: period, measures: GLYCEMIC_MEASURES)
      }
    end
    assert_includes error.message, "no report ien"
  end

  def test_run_raises_when_list_description_lookup_returns_nil
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    error = assert_raises(REPORT_ERROR) do
      with_run_stubs(twin, gets: ->(*) { nil }) { report.run(period: period, measures: GLYCEMIC_MEASURES) }
    end
    assert_match(/\b4\b/, error.message)
  end

  def test_run_raises_when_list_description_lookup_reports_error
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    error = assert_raises(REPORT_ERROR) do
      with_run_stubs(twin, gets: ->(*) { { fields: {}, error: true, malformed: false } }) {
        report.run(period: period, measures: GLYCEMIC_MEASURES)
      }
    end
    assert_match(/\b2\b|\b3\b|\b4\b/, error.message)
  end

  def test_run_raises_when_list_description_has_no_1101_text
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    error = assert_raises(REPORT_ERROR) do
      with_run_stubs(twin, gets: lambda { |*, **|
        { fields: { "1101" => { text: [] } }, error: false, malformed: false }
      }) { report.run(period: period, measures: GLYCEMIC_MEASURES) }
    end
    assert_match(/\b2\b|\b3\b|\b4\b/, error.message)
  end

  # -- hrn -----------------------------------------------------------------------

  def test_hrn_returns_hrn_at_the_operator_division
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    report = REPORT.new(twin)
    dfn = 101

    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "5", pieces: [ "5", "111" ] }, { ien: "2", pieces: [ "2", "990060" ] } ]
    end

    RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
      assert_equal "990060", report.hrn(dfn)
    end

    call = twin.calls_to(:list_all).first
    assert_equal :operator, call.persona
    assert_equal "9000001.41", call.kwargs.fetch(:file)
    assert_equal ",#{dfn},", call.kwargs.fetch(:iens)
  end

  def test_hrn_raises_when_the_operator_division_has_no_facility_entry
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    report = REPORT.new(twin)

    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "5", pieces: [ "5", "111" ] } ]
    end

    assert_raises(REPORT_ERROR) do
      RpmsRpc::DdrFileman.stub(:list_all, list_stub) { report.hrn(101) }
    end
  end

  def test_hrn_wraps_ddr_rpc_error_from_list_all_as_crs_report_error
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/client"

    twin = FakeTwin.new
    report = REPORT.new(twin)

    raised = assert_raises(REPORT::Error) do
      RpmsRpc::DdrFileman.stub(:list_all, ->(*) { raise RpmsRpc::Client::RpcError, "DDR list failed" }) do
        report.hrn(101)
      end
    end
    assert_kind_of RpmsRpc::Client::RpcError, raised.cause
  end

  # -- ensure_site! --------------------------------------------------------------

  def test_ensure_site_returns_existing_taxonomy_without_operator_writes
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/taxonomy"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    taxonomy = { ien: 88, name: "ZZROOK PARITY COMMUNITIES" }
    members_payload = {
      name: taxonomy.fetch(:name),
      kind: :code,
      file: "9999999.05",
      members: [ { low: "EXAMPLE TOWN", high: "", code_system: nil } ]
    }

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: taxonomy } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      members_payload
    end

    RpmsRpc::Crs.stub(:site_parameters, site_stub) do
      RpmsRpc::Taxonomy.stub(:members, members_stub) do
        assert_equal taxonomy, report.ensure_site!(community: "EXAMPLE TOWN")
      end
    end
    assert_empty recorder.writes
    call = twin.calls_to(:taxonomy_members).first
    refute_nil call
    assert_equal :operator, call.persona
    assert_equal taxonomy.fetch(:name), call.args.first
  end

  def test_ensure_site_raises_not_configured_when_site_entry_has_nil_community_taxonomy
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: nil } ]
    end

    assert_raises(REPORT::NotConfigured) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        report.ensure_site!(community: "EXAMPLE TOWN")
      end
    end
    assert_empty recorder.writes
  end

  def test_ensure_site_raises_when_read_back_taxonomy_members_use_wrong_file
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    reads = 0
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      reads += 1
      reads == 1 ? [] : [ { location: { ien: DIVISION.fetch(:ien) },
                           community_taxonomy: { ien: 3472, name: "ZZROOK PARITY COMMUNITIES" } } ]
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      { name: name, kind: :code, file: "9999999.01", members: [ { low: "EXAMPLE TOWN", high: "", code_system: nil } ] }
    end

    assert_raises(REPORT::Error) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          RpmsRpc::Taxonomy.stub(:members, members_stub) do
            report.ensure_site!(community: "EXAMPLE TOWN")
          end
        end
      end
    end
    assert_equal 2, recorder.writes.size
  end

  def test_ensure_site_raises_when_read_back_taxonomy_members_omit_community
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    reads = 0
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      reads += 1
      reads == 1 ? [] : [ { location: { ien: DIVISION.fetch(:ien) },
                           community_taxonomy: { ien: 3472, name: "ZZROOK PARITY COMMUNITIES" } } ]
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      {
        name: name,
        kind: :code,
        file: "9999999.05",
        members: [ { low: "OTHER TOWN", high: "", code_system: nil } ]
      }
    end

    assert_raises(REPORT::Error) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          RpmsRpc::Taxonomy.stub(:members, members_stub) do
            report.ensure_site!(community: "EXAMPLE TOWN")
          end
        end
      end
    end
    assert_equal 2, recorder.writes.size
  end

  def test_ensure_site_raises_when_read_back_taxonomy_members_lookup_fails
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/taxonomy"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    reads = 0
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      reads += 1
      reads == 1 ? [] : [ { location: { ien: DIVISION.fetch(:ien) },
                           community_taxonomy: { ien: 3472, name: "ZZROOK PARITY COMMUNITIES" } } ]
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      raise RpmsRpc::Taxonomy::NotFoundError, "no taxonomy is named #{name.inspect}"
    end

    assert_raises(REPORT::Error) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          RpmsRpc::Taxonomy.stub(:members, members_stub) do
            report.ensure_site!(community: "EXAMPLE TOWN")
          end
        end
      end
    end
    assert_equal 2, recorder.writes.size
  end

  def test_ensure_site_raises_not_configured_when_existing_taxonomy_lacks_community
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/taxonomy"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    taxonomy = { ien: 88, name: "ZZROOK PARITY COMMUNITIES" }
    members_payload = {
      name: taxonomy.fetch(:name),
      kind: :code,
      file: "9999999.05",
      members: [ { low: "OTHER TOWN", high: "", code_system: nil } ]
    }

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: taxonomy } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      members_payload
    end

    error = assert_raises(REPORT::NotConfigured) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::Taxonomy.stub(:members, members_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
    assert_includes error.message, taxonomy.fetch(:name)
    assert_includes error.message, "EXAMPLE TOWN"
    assert_empty recorder.writes
  end

  def test_ensure_site_raises_when_existing_taxonomy_members_lookup_fails
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/taxonomy"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    taxonomy = { ien: 88, name: "ZZROOK PARITY COMMUNITIES" }

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: taxonomy } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      raise RpmsRpc::Taxonomy::NotFoundError, "no taxonomy is named #{name.inspect}"
    end

    assert_raises(REPORT_ERROR) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::Taxonomy.stub(:members, members_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
    assert_empty recorder.writes
  end

  def test_ensure_site_wraps_taxonomy_members_rpc_error_on_existing_site_as_crs_report_error
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/client"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    taxonomy = { ien: 88, name: "ZZROOK PARITY COMMUNITIES" }
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: taxonomy } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      raise RpmsRpc::Client::RpcError, "taxonomy members RPC failed"
    end

    raised = assert_raises(REPORT::Error) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::Taxonomy.stub(:members, members_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
    assert_kind_of RpmsRpc::Client::RpcError, raised.cause
    assert_empty recorder.writes
  end

  def test_ensure_site_wraps_site_parameters_server_error_as_crs_report_error
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      raise RpmsRpc::Crs::ServerError, "CRS site parameters failed"
    end

    raised = assert_raises(REPORT::Error) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        report.ensure_site!(community: "EXAMPLE TOWN")
      end
    end
    assert_kind_of RpmsRpc::Crs::ServerError, raised.cause
    assert_empty recorder.writes
  end

  def test_ensure_site_wraps_community_list_all_rpc_error_as_crs_report_error
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/client"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      []
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      raise RpmsRpc::Client::RpcError, "community lookup RPC failed"
    end

    raised = assert_raises(REPORT::Error) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
    assert_kind_of RpmsRpc::Client::RpcError, raised.cause
    assert_empty recorder.writes
  end

  def test_ensure_site_wraps_taxonomy_members_rpc_error_after_writes_and_mentions_partial_site
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/client"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    reads = 0
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      reads += 1
      reads == 1 ? [] : [ { location: { ien: DIVISION.fetch(:ien) },
                          community_taxonomy: { ien: 3472, name: "ZZROOK PARITY COMMUNITIES" } } ]
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      raise RpmsRpc::Client::RpcError, "taxonomy members RPC failed after writes"
    end

    raised = assert_raises(REPORT::Error) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          RpmsRpc::Taxonomy.stub(:members, members_stub) do
            report.ensure_site!(community: "EXAMPLE TOWN")
          end
        end
      end
    end
    assert_kind_of RpmsRpc::Client::RpcError, raised.cause
    assert_includes raised.message, "partial"
    assert_equal 2, recorder.writes.size
  end

  def test_ensure_site_creates_taxonomy_and_parameters_when_the_division_has_none
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    reads = 0
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      reads += 1
      reads == 1 ? [] : [ { location: { ien: DIVISION.fetch(:ien) },
                          community_taxonomy: { ien: 3472, name: "ZZROOK PARITY COMMUNITIES" } } ]
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      {
        name: "ZZROOK PARITY COMMUNITIES",
        kind: :code,
        file: "9999999.05",
        members: [ { low: "EXAMPLE TOWN", high: "", code_system: nil } ]
      }
    end

    RpmsRpc::Crs.stub(:site_parameters, site_stub) do
      RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
        RpmsRpc::Taxonomy.stub(:members, members_stub) do
          result = report.ensure_site!(community: "EXAMPLE TOWN")
          assert_equal({ ien: 3472, name: "ZZROOK PARITY COMMUNITIES" }, result)
        end
      end
    end

    call = twin.calls_to(:taxonomy_members).first
    refute_nil call
    assert_equal :operator, call.persona
    assert_equal 2, recorder.writes.size
    assert_includes recorder.writes[0].flatten.join, "BQI UPDATE COMM TAXONOMY"
    assert_includes recorder.writes[0].flatten.join, "AMQQTNAR=ZZROOK PARITY COMMUNITIES"
    assert_equal "BQIRPC", recorder.contexts[0]
    assert_includes recorder.writes[1].flatten.join, "BGPG 25 SAVE SITE PARAMETERS"
    assert_includes recorder.writes[1].flatten.join, "2|3472|2|N"
    assert_equal "BGPGRPC", recorder.contexts[1]
  end

  def test_ensure_site_raises_not_configured_when_read_back_has_no_division_entry
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      []
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end

    assert_raises(REPORT::NotConfigured) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
  end

  def test_ensure_site_raises_when_bqi_result_is_not_success
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    attach_operator_rpc_recorder(twin,
                                 bqi_reply: "7\u0000I00010RESULT^T01024MSG^I00010CTXIEN\u001E0^name in use^\u001E")
    report = REPORT.new(twin)

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      []
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end

    assert_raises(REPORT_ERROR) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
  end

  def test_ensure_site_raises_for_unknown_community_before_any_write
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      []
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "13", pieces: [ "OTHER TOWN" ] } ]
    end

    assert_raises(REPORT_ERROR) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
    assert_empty recorder.writes
  end

  # -- harness lint --------------------------------------------------------------

  def test_crs_report_support_carries_no_direct_mode_m
    path = File.join(SUPPORT_DIR, "crs_report.rb")
    source = File.read(path).gsub(/^\s*#.*$/, "")
    M_SIGNS.each do |sign|
      refute_match sign, source, "crs_report.rb carries direct-mode M (#{sign.source})"
    end
  end

  private

  def evidence_line_with_numerator_in_column(denom_codes, numerator_text)
    denom_codes.ljust(NUMERATOR_COLUMN_INDEX) + numerator_text
  end

  def poor_control_description_three_lines = POOR_CONTROL_DESCRIPTION_THREE_LINES

  def patient_line_with_blank_hrn
    "ZZROOKPARITY,PG               SYNTHVLG      F   54  03/03/70 09/10/25  09/10/25"
  end

  def list3_evidence_insert_index(lines)
    list3_start = list_header_start(lines, without_documented_a1c_header)
    lines.index.with_index { |l, i|
      i > list3_start && l.strip == EVIDENCE_LINE && lines[i - 1].include?("990060")
    } + 1
  end

  def fixture_list3_description_and_preamble_lines
    [
      without_documented_a1c_header,
      "",
      *fixture_list_column_preamble_lines
    ]
  end

  def fixture_list3_continuation_block(patient_line, evidence_line)
    [
      *fixture_page_header_through_dashed_rule,
      *fixture_list3_description_and_preamble_lines,
      patient_line,
      evidence_line
    ]
  end

  def blank_patient_line_columns(line, column_ranges)
    buf = line.dup
    column_ranges.each do |first_col, last_col|
      (first_col..last_col).each { |col| buf[col] = " " }
    end
    buf
  end

  def fixture_page_header_through_dashed_rule
    all = fixture_lines
    feed_idx = all.index.with_index { |l, i|
      next unless l.include?("\f")

      (1..4).any? { |offset| all[i + offset].to_s.include?("Page 8") }
    }
    flunk("fixture has no form-feed page header with Page 8 within the next 4 lines") if feed_idx.nil?

    block = []
    all[feed_idx..].each do |line|
      block << line
      break if dashes_rule?(line)
    end
    flunk("fixture page 8 header has no dashed rule") unless dashes_rule?(block.last)

    block
  end

  def fixture_list_column_preamble_lines
    all = fixture_lines
    start_idx = list_header_start(all, without_documented_a1c_header)
    legend_idx = start_idx + 2
    dashed_idx = all.index.with_index { |l, i| i > legend_idx && dashes_rule?(l) }
    all[legend_idx..dashed_idx]
  end

  def dashes_rule?(line) = line.to_s.strip.match?(/\A-{5,}\z/)

  def fixture_page_header_block_without_rule
    all = fixture_lines
    start = all.index.with_index { |l, i|
      next unless l.include?("\f")

      (1..4).any? { |offset| all[i + offset].to_s.include?("Page 7") }
    }
    flunk("fixture has no form-feed page header with Page 7 within the next 4 lines") if start.nil?

    block = []
    all[start..].each do |line|
      block << line
      break if line.include?("All Patients")
    end
    flunk("fixture page header block is empty") if block.empty?
    unless block.last.to_s.include?("All Patients")
      flunk("fixture page header block does not end with All Patients")
    end

    block
  end

  def lines_without_poor_control_section(lines)
    out = lines.dup
    start_idx = out.index { |l| l.include?("poor Glycemic control") }
    return out if start_idx.nil?

    end_idx = out.index.with_index { |l, i| i > start_idx && l.start_with?("Total # of patients on list: 0") }
    out.slice!(start_idx..end_idx)
    out
  end

  def assert_operator_persona(twin, api)
    calls = twin.calls_to(api)
    refute_empty calls, "#{api} must be called"
    calls.each { |c| assert_equal :operator, c.persona, "#{api} must run as :operator" }
  end

  OperatorRpcRecorder = Struct.new(:writes, :contexts, keyword_init: true)

  def attach_operator_rpc_recorder(twin, bqi_reply: BQI_OK_REPLY)
    writes = []
    contexts = []
    twin.operator_cia.define_singleton_method(:call_rpc_global_array) do |*a|
      writes << a
      bqi_reply
    end
    twin.operator_cia.define_singleton_method(:with_context) do |ctx, &blk|
      contexts << ctx
      blk.call
    end
    OperatorRpcRecorder.new(writes: writes, contexts: contexts)
  end

  def with_run_stubs(twin, site_parameters: nil, queue: nil, wait: nil, report_output: nil, gets: nil)
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    site_parameters ||= [
      { location: { ien: DIVISION.fetch(:ien) },
        community_taxonomy: { ien: 7, name: "ZZROOK PARITY COMMUNITIES" } }
    ]
    queue ||= ->(**) { { report_ien: 1, raw: "" } }
    wait ||= ->(*) { { status: RpmsRpc::Crs::COMPLETED } }
    report_output ||= ->(*) { fixture_lines }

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
      text = GLYCEMIC_DESCRIPTIONS.fetch(ien) { raise "unexpected list ien #{ien}" }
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
