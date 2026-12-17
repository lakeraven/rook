# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_report"

# CRS dental measures in the patient-list report (rook#150). Lists on the
# twin's CRS patient-list file (90569.06): Access to Dental Service is
# indicator 9 (18 numerator, 18+19 denominator), Dental Sealants indicator 10
# (362, 362+363), Topical Fluoride indicator 11 (191, 191+192). Every row
# carries the denominator code UP. On the Sealants and Fluoride lists CRS
# also prints DV (the GPRA Dev "with dental visit" sub-denominator), which
# is accepted there and nowhere else.
#
# The report fragments below are built in the shape of the committed CRS
# fixtures (test/parity/fixtures/crs_npl_*.txt): synthetic names, HRNs and
# list descriptions only.
class CrsReportDentalTest < Minitest::Test
  include ParityHarness::RpcDoubles

  REPORT = ParityHarness::CrsReport
  OUTPUT_ERROR = REPORT::OutputError
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  FIVE_MEASURES_FIXTURE = File.expand_path("fixtures/crs_npl_five_measures.txt", __dir__)
  GLYCEMIC_FIXTURE = File.expand_path("fixtures/crs_npl_glycemic_control.txt", __dir__)

  ACCESS = "Access to Dental Service"
  SEALANTS = "Dental Sealants"
  FLUORIDE = "Topical Fluoride"

  # Synthetic list descriptions (field 1101), one per list ien.
  DENTAL_DESCRIPTIONS = {
    18 => "List of User Population patients with a documented dental visit.",
    19 => "List of User Population patients without a documented dental visit.",
    362 => "List of User Population patients 2-15 with intact dental sealants.",
    363 => "List of User Population patients 2-15 without intact dental sealants.",
    191 => "List of User Population patients 1-15 with topical fluoride application.",
    192 => "List of User Population patients 1-15 without topical fluoride application."
  }.freeze

  FIVE_MEASURES_DESCRIPTIONS = {
    2 => "List of diabetic patients with a documented A1c.",
    3 => "List of diabetic patients without a documented A1c.",
    4 => "List of diabetic patients with poor Glycemic control (A1c than (>) 9).",
    555 => "List of diabetic patients with good Glycemic control (A1c less than (<) 8).",
    364 => "List of hypertensive patients with BP <140/90.",
    365 => "List of hypertensive patients with BP >=140/90 or no BP documented.",
    40 => "List of User Population patients 18+ screened for depression/diagnosed with mood disorder.",
    41 => "List of User Population patients 18+ not screened for depression/diagnosed with mood disorder.",
    238 => "List of User Population patients 12-17 screened for depression/diagnosed with mood disorder.",
    244 => "List of User Population patients 12-17 not screened for depression/diagnosed with mood disorder."
  }.freeze

  # The influenza lists (rook#257) are in CrsReport::MEASURES, so a default
  # run reads their descriptions too.
  INFLUENZA_DESCRIPTIONS = {
    419 => "List of patients 6 months to 17 yrs with influenza vaccination, contraindication, or NMI refusal.",
    420 => "List of patients 6 months to 17 yrs without influenza vaccination, contraindication, or NMI refusal.",
    421 => "List of patients 18+ yrs with influenza vaccination, contraindication, or NMI refusal.",
    422 => "List of patients 18+ yrs without influenza vaccination, contraindication, or NMI refusal."
  }.freeze

  EXPECTED_DENTAL_ACCESS = REPORT::Measure.new(
    name: ACCESS,
    indicator: 9,
    denominator_code: "UP",
    lists: {
      numerator: { 18 => "Documented Dental Visit (GPRA)" },
      denominator: { 18 => "Documented Dental Visit (GPRA)", 19 => "No Documented Dental Visit (GPRA)" },
      exclusion: {}
    }
  )
  EXPECTED_DENTAL_SEALANTS = REPORT::Measure.new(
    name: SEALANTS,
    indicator: 10,
    denominator_code: "UP",
    lists: {
      numerator: { 362 => "With intact dental sealants (GPRA)" },
      denominator: { 362 => "With intact dental sealants (GPRA)", 363 => "No intact dental sealant (GPRA)" },
      exclusion: {}
    }
  )
  EXPECTED_TOPICAL_FLUORIDE = REPORT::Measure.new(
    name: FLUORIDE,
    indicator: 11,
    denominator_code: "UP",
    lists: {
      numerator: { 191 => "With topical fluoride application (GPRA)" },
      denominator: {
        191 => "With topical fluoride application (GPRA)",
        192 => "No topical fluoride application (GPRA)"
      },
      exclusion: {}
    }
  )

  LEGEND = [
    "UP=User Pop; AC=Active Clinical; UPDM=User Pop Diabetic; AD=Active Diabetic;",
    "AAD=Active Adult Diabetic; PREG=Pregnant Female; IMM=Active IMM Pkg Pt; ",
    "CHD=Active Coronary Heart Disease; HR=High Risk Patient",
    "PATIENT NAME            HRN    COMMUNITY     SEX AGE DOB      LAST MEDI-  LAST ",
    " DENOMINATOR                  NUMERATOR                       CAL VISIT   VISIT",
    "-" * 80
  ].freeze
  NUMERATOR_COLUMN = LEGEND[4].index("NUMERATOR")

  # -- constants -------------------------------------------------------------------

  def test_dental_access_constant_matches_twin_lists
    assert_equal EXPECTED_DENTAL_ACCESS, REPORT::DENTAL_ACCESS
  end

  def test_dental_sealants_constant_matches_twin_lists
    assert_equal EXPECTED_DENTAL_SEALANTS, REPORT::DENTAL_SEALANTS
  end

  def test_topical_fluoride_constant_matches_twin_lists_with_one_space_in_the_list_name
    assert_equal EXPECTED_TOPICAL_FLUORIDE, REPORT::TOPICAL_FLUORIDE
  end

  def test_measures_append_the_three_dental_measures_after_the_five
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

  # -- parse -----------------------------------------------------------------------

  def test_parse_reads_dental_lists_into_denominator_and_numerator
    result = parse(dental_report)

    access = result.fetch(ACCESS)
    assert_equal %w[990101 990102 990103], access.fetch("denominator").sort
    assert_equal({ "Documented Dental Visit (GPRA)" => %w[990101 990102] }, access.fetch("numerator"))
    assert_equal({}, access.fetch("exclusion"))

    sealants = result.fetch(SEALANTS)
    assert_equal %w[990101 990103], sealants.fetch("denominator").sort
    assert_equal({ "With intact dental sealants (GPRA)" => %w[990101] }, sealants.fetch("numerator"))

    fluoride = result.fetch(FLUORIDE)
    assert_equal %w[990101 990103], fluoride.fetch("denominator").sort
    assert_equal({ "With topical fluoride application (GPRA)" => [] }, fluoride.fetch("numerator"))
  end

  def test_parse_reads_patient_rows_for_each_dental_measure
    result = parse(dental_report)
    assert_equal "ZZROOKPARITY,DENTA", result.dig(ACCESS, "patients", "990101", "name")
    assert_equal %w[UP], result.dig(ACCESS, "patients", "990102", "denominators")
    assert_equal "ZZROOKPARITY,DENTC", result.dig(SEALANTS, "patients", "990103", "name")
  end

  def test_parse_reads_an_access_numerator_row_whose_numerator_column_carries_exam_evidence
    result = parse(dental_report(access_numerator_evidence: "04/15/25 DENTAL EXAM"))
    numerator = result.dig(ACCESS, "numerator", "Documented Dental Visit (GPRA)")
    assert_includes numerator, "990102"
    assert_includes result.dig(ACCESS, "denominator"), "990102"
  end

  # Amendment from a live twin run: CRS prints UP,DV on the sealant lists for
  # a 2-15 patient with a documented dental visit.
  def test_parse_accepts_dv_beside_up_on_a_dental_sealants_list
    result = parse(dental_report(sealant_no_codes: "UP,DV"))
    assert_includes result.dig(SEALANTS, "denominator"), "990103"
    assert_equal %w[UP DV], result.dig(SEALANTS, "patients", "990103", "denominators")
  end

  def test_parse_accepts_dv_beside_up_on_a_topical_fluoride_list
    result = parse(dental_report(fluoride_no_codes: "UP,DV"))
    assert_includes result.dig(FLUORIDE, "denominator"), "990103"
  end

  def test_parse_accepts_dv_on_a_sealants_numerator_row
    result = parse(dental_report(sealant_numerator_codes: "UP,DV"))
    assert_equal %w[990101], result.dig(SEALANTS, "numerator", "With intact dental sealants (GPRA)")
  end

  def test_parse_still_requires_up_when_dv_is_printed_on_a_sealants_list
    result = parse(dental_report(sealant_no_codes: "DV"))
    refute_includes result.dig(SEALANTS, "denominator"), "990103"
  end

  def test_parse_rejects_dv_on_a_dental_access_list
    error = assert_raises(OUTPUT_ERROR) { parse(dental_report(access_no_codes: "UP,DV")) }
    assert_match(/unknown denominator code DV/, error.message)
  end

  def test_parse_rejects_dv_on_a_depression_screening_list
    lines = five_measures_lines
    index = evidence_index(lines, "List of User Population patients 18+ not screened for")
    assert_match(/\AUP\s*\z/, lines[index])
    lines[index] = "UP,DV"
    error = assert_raises(OUTPUT_ERROR) do
      REPORT.parse(lines, measures: five_measures, descriptions: FIVE_MEASURES_DESCRIPTIONS, period: PERIOD)
    end
    assert_match(/unknown denominator code DV/, error.message)
  end

  def test_parse_rejects_dv_on_a_glycemic_control_list
    lines = File.readlines(GLYCEMIC_FIXTURE, chomp: true)
    index = evidence_index(lines, FIVE_MEASURES_DESCRIPTIONS.fetch(3))
    assert_match(/\AUPDM,AD,AAD\s*\z/, lines[index])
    lines[index] = "UPDM,DV,AD,AAD"
    error = assert_raises(OUTPUT_ERROR) do
      REPORT.parse(lines, measures: [ REPORT::GLYCEMIC_CONTROL ],
        descriptions: FIVE_MEASURES_DESCRIPTIONS.slice(2, 3, 4), period: PERIOD)
    end
    assert_match(/unknown denominator code DV/, error.message)
  end

  def test_parse_rejects_dv_on_the_dental_access_numerator_list
    error = assert_raises(OUTPUT_ERROR) { parse(dental_report(access_numerator_codes: "UP,DV")) }
    assert_match(/unknown denominator code DV/, error.message)
  end

  # -- run -------------------------------------------------------------------------

  def test_run_with_default_measures_queues_the_dental_indicator_lists
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    queued = nil
    lines = five_measures_lines
    lines.insert(lines.rindex { |line| line.strip == "END OF SECTION 2" },
      *dental_pages(page_start: 90), *influenza_pages(page_start: 96))
    result = with_run_stubs(twin, lines, ->(**kwargs) { queued = kwargs }) do
      REPORT.new(twin).run(period: PERIOD)
    end

    lists = queued.fetch(:lists)
    assert_equal [ 362, 363 ], lists.fetch(10).sort
    assert_equal [ 191, 192 ], lists.fetch(11).sort
    assert_equal [ 18, 19 ], lists.fetch(9).sort
    assert_equal %w[990101 990102], result.dig(ACCESS, "numerator", "Documented Dental Visit (GPRA)")
  end

  private

  def five_measures = REPORT::MEASURES.first(5)

  def five_measures_lines = File.readlines(FIVE_MEASURES_FIXTURE, chomp: true)

  def parse(lines)
    REPORT.parse(lines, measures: [ REPORT::DENTAL_ACCESS, REPORT::DENTAL_SEALANTS, REPORT::TOPICAL_FLUORIDE ],
      descriptions: DENTAL_DESCRIPTIONS, period: PERIOD)
  end

  # The evidence line under the first patient row of the list whose
  # description starts with +description+.
  def evidence_index(lines, description)
    start = lines.index { |line| line.start_with?(description) } or flunk("no list #{description}")
    row = lines.index.with_index { |line, i| i > start && line.match?(/\AZZ\S+\s+\d{6} /) } or
      flunk("no patient on #{description}")
    row + 1
  end

  # Three synthetic patients: A (990101, age 9) has a dental visit and
  # intact sealants; B (990102, age 36) has a dental visit; C (990103, age
  # 15) has neither, nor topical fluoride.
  def dental_report(access_numerator_evidence: nil, access_numerator_codes: "UP", access_no_codes: "UP",
    sealant_numerator_codes: "UP", sealant_no_codes: "UP", fluoride_no_codes: "UP")
    dental_pages(
      access_numerator_evidence: access_numerator_evidence, access_numerator_codes: access_numerator_codes,
      access_no_codes: access_no_codes, sealant_numerator_codes: sealant_numerator_codes,
      sealant_no_codes: sealant_no_codes, fluoride_no_codes: fluoride_no_codes
    ) + [ "", "END OF SECTION 2", "", "END OF REPORT" ]
  end

  def dental_pages(page_start: 1, access_numerator_evidence: nil, access_numerator_codes: "UP", access_no_codes: "UP",
    sealant_numerator_codes: "UP", sealant_no_codes: "UP", fluoride_no_codes: "UP")
    a = patient("ZZROOKPARITY,DENTA", "990101", "F", 9, "06/01/15")
    b = patient("ZZROOKPARITY,DENTB", "990102", "M", 36, "07/01/88")
    c = patient("ZZROOKPARITY,DENTC", "990103", "F", 15, "06/01/09")
    pages = [
      [ ACCESS, 18, [ [ a, evidence(access_numerator_codes, "05/20/25 ADA 0180") ],
        [ b, evidence(access_numerator_codes, access_numerator_evidence) ] ] ],
      [ nil, 19, [ [ c, evidence(access_no_codes) ] ] ],
      [ SEALANTS, 362, [ [ a, evidence(sealant_numerator_codes, "05/20/25 ADA 1351") ] ] ],
      [ nil, 363, [ [ c, evidence(sealant_no_codes) ] ] ],
      [ FLUORIDE, 191, [] ],
      [ nil, 192, [ [ a, evidence("UP") ], [ c, evidence(fluoride_no_codes) ] ] ]
    ]
    pages.each_with_index.flat_map do |(heading, ien, rows), index|
      page(page_start + index, heading, DENTAL_DESCRIPTIONS.fetch(ien), rows)
    end
  end

  # Empty influenza lists (rook#257): a default run queues them, so the
  # output carries their pages; this test checks only the dental lists.
  def influenza_pages(page_start:)
    pages = [
      [ "Influenza 6 months-17", 419 ], [ nil, 420 ], [ "Influenza", 421 ], [ nil, 422 ]
    ]
    pages.each_with_index.flat_map do |(heading, ien), index|
      page(page_start + index, heading, INFLUENZA_DESCRIPTIONS.fetch(ien), [])
    end
  end

  def page(number, heading, description, rows)
    [
      "", "", "", "\f", "",
      "                       ***** SENSITIVE INFORMATION *****",
      "   SM                              Dec 06, 2026   Section 2 of 2, Page #{number}",
      "",
      "                  ***  IHS 2025 GPRA/GPRAMA Patient List  ***",
      "                             CRS 2025, Version 25.1",
      "                                DEMO IHS CLINIC",
      "                  Report Period: Jan 01, 2025 to Dec 31, 2025",
      "                                  All Patients",
      "",
      "-" * 80
    ] + (heading ? [ heading, "" ] : []) + [ description, "" ] + LEGEND +
      (rows.empty? ? [ "Total # of patients on list: 0" ] : rows.flatten)
  end

  def patient(name, hrn, sex, age, dob)
    "#{name.ljust(24)}#{hrn} SYNTHVLG      #{sex}   #{age.to_s.ljust(3)} #{dob} 05/20/25  05/20/25"
  end

  def evidence(codes, numerator = nil)
    numerator ? "#{codes.ljust(NUMERATOR_COLUMN)}#{numerator}" : codes.ljust(NUMERATOR_COLUMN)
  end

  def with_run_stubs(twin, lines, on_queue, &block)
    descriptions = FIVE_MEASURES_DESCRIPTIONS.merge(DENTAL_DESCRIPTIONS).merge(INFLUENZA_DESCRIPTIONS)
    site = [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: { ien: 7, name: "ZZROOK PARITY COMMUNITIES" } } ]
    gets = lambda do |*, **kwargs|
      twin.record(:gets_entry, [], kwargs)
      ien = kwargs.fetch(:iens).to_s.delete_suffix(",").to_i
      text = descriptions.fetch(ien) { raise "unexpected list ien #{ien}" }
      { fields: { "1101" => { internal: text, external: text, text: [ text ] } }, error: false, malformed: false }
    end
    RpmsRpc::Crs.stub(:site_parameters, ->(*, **) { site }) do
      RpmsRpc::Crs.stub(:queue_patient_lists, lambda { |*, **kwargs|
        on_queue.call(**kwargs)
        { report_ien: 42, raw: "" }
      }) do
        RpmsRpc::Crs.stub(:wait_for_report, ->(*, **) { { status: RpmsRpc::Crs::COMPLETED } }) do
          RpmsRpc::Crs.stub(:report_output, ->(*, **) { lines }) do
            RpmsRpc::DdrFileman.stub(:gets_entry, gets, &block)
          end
        end
      end
    end
  end
end
