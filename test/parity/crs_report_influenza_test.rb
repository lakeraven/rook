# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_report"

# CRS influenza measures in the patient-list report (rook#257).
class CrsReportInfluenzaTest < Minitest::Test
  include ParityHarness::RpcDoubles

  REPORT = ParityHarness::CrsReport
  OUTPUT_ERROR = REPORT::OutputError
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  FIVE_MEASURES_FIXTURE = File.expand_path("fixtures/crs_npl_five_measures.txt", __dir__)

  INFLUENZA = "Influenza"
  INFLUENZA_6MO_17 = "Influenza 6 months-17"

  INFLUENZA_DESCRIPTIONS = {
    419 => "List of patients 6 months to 17 yrs with influenza vaccination, contraindication, or NMI refusal.",
    420 => "List of patients 6 months to 17 yrs without influenza vaccination, contraindication, or NMI refusal.",
    421 => "List of patients 18+ yrs with influenza vaccination, contraindication, or NMI refusal.",
    422 => "List of patients 18+ yrs without influenza vaccination, contraindication, or NMI refusal."
  }.freeze

  EXPECTED_INFLUENZA = REPORT::Measure.new(
    name: INFLUENZA,
    indicator: 12,
    denominator_code: "UP",
    lists: {
      numerator: { 421 => "Documented Influenza IZ 18+ (GPRAMA)" },
      denominator: {
        421 => "Documented Influenza IZ 18+ (GPRAMA)",
        422 => "No Documented Influenza IZ 18+ (GPRAMA)"
      },
      exclusion: {}
    }
  )
  EXPECTED_INFLUENZA_6MO_17 = REPORT::Measure.new(
    name: INFLUENZA_6MO_17,
    indicator: 12,
    denominator_code: "UP",
    lists: {
      numerator: { 419 => "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" },
      denominator: {
        419 => "Documented Influenza IZ 6 mos - 17 yrs (GPRA)",
        420 => "No Documented Influenza IZ 6 mos - 17 yrs (GPRA)"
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

  def test_influenza_constant_matches_twin_lists
    assert_equal EXPECTED_INFLUENZA, REPORT::INFLUENZA
  end

  def test_influenza_6mo_17_constant_matches_twin_lists
    assert_equal EXPECTED_INFLUENZA_6MO_17, REPORT::INFLUENZA_6MO_17
  end

  def test_measures_append_influenza_after_topical_fluoride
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

  def test_parse_reads_influenza_lists_into_membership
    result = parse(influenza_report)

    peds = result.fetch(INFLUENZA_6MO_17)
    assert_equal %w[990059], peds.fetch("denominator").sort
    assert_equal({ "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" => %w[990059] }, peds.fetch("numerator"))

    adult = result.fetch(INFLUENZA)
    assert_equal %w[990060 990061 990062], adult.fetch("denominator").sort
    assert_equal({ "Documented Influenza IZ 18+ (GPRAMA)" => %w[990060 990061] },
      adult.fetch("numerator").transform_values(&:sort))
  end

  def test_parse_reads_immunization_contraindication_and_nmi_refusal_evidence
    result = parse(influenza_report)
    assert_includes result.dig(INFLUENZA_6MO_17, "numerator", "Documented Influenza IZ 6 mos - 17 yrs (GPRA)"), "990059"
    assert_includes result.dig(INFLUENZA, "numerator", "Documented Influenza IZ 18+ (GPRAMA)"), "990060"
    assert_includes result.dig(INFLUENZA, "numerator", "Documented Influenza IZ 18+ (GPRAMA)"), "990061"
    assert_includes result.dig(INFLUENZA, "denominator"), "990061"
    assert_includes result.dig(INFLUENZA, "denominator"), "990062"
    refute_includes result.dig(INFLUENZA, "numerator", "Documented Influenza IZ 18+ (GPRAMA)"), "990062"
  end

  def test_parse_accepts_wrapped_list_descriptions
    lines = influenza_report(wrap_descriptions: true)
    result = parse(lines)
    refute_empty result.fetch(INFLUENZA_6MO_17).fetch("denominator")
    refute_empty result.fetch(INFLUENZA).fetch("denominator")
  end

  private

  def parse(lines)
    REPORT.parse(lines, measures: [ REPORT::INFLUENZA_6MO_17, REPORT::INFLUENZA ],
      descriptions: INFLUENZA_DESCRIPTIONS, period: PERIOD)
  end

  def influenza_report(wrap_descriptions: false)
    influenza_pages(wrap_descriptions: wrap_descriptions) + [ "", "END OF SECTION 2", "", "END OF REPORT" ]
  end

  def influenza_pages(wrap_descriptions: false)
    child = patient("ZZROOKPARITY,ZEST-ABCD", "990059", "F", 6, "04/01/19")
    adult_imm = patient("ZZROOKPARITY,ASH-ABCD", "990060", "M", 41, "03/01/84")
    adult_refusal = patient("ZZROOKPARITY,BIRCH", "990061", "F", 46, "05/01/79")
    adult_declined = patient("ZZROOKPARITY,CEDAR", "990062", "M", 34, "08/01/90")
    pages = [
      [ INFLUENZA_6MO_17, 419, [ [ child, evidence("UP", "10/15/25 Imm 150") ] ] ],
      [ nil, 420, [] ],
      [ INFLUENZA, 421, [
        [ adult_imm, evidence("UP", "03/01/19 Contra Anaphylaxis") ],
        [ adult_refusal, evidence("UP", "10/01/25 NMI Refusal") ]
      ] ],
      [ nil, 422, [ [ adult_declined, evidence("UP") ] ] ]
    ]
    pages.each_with_index.flat_map do |(heading, ien, rows), index|
      page(30 + index, heading, description_for(ien, wrap_descriptions), rows)
    end
  end

  def description_for(ien, wrap)
    text = INFLUENZA_DESCRIPTIONS.fetch(ien)
    return text unless wrap

    words = text.split
    mid = words.size / 2
    [ words[0...mid].join(" "), words[mid..].join(" ") ]
  end

  def page(number, heading, description, rows)
    description_lines = Array(description)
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
    ] + (heading ? [ heading, "" ] : []) + description_lines + [ "" ] + LEGEND +
      (rows.empty? ? [ "Total # of patients on list: 0" ] : rows.flatten)
  end

  def patient(name, hrn, sex, age, dob)
    "#{name.ljust(24)}#{hrn} ZZROOKPARITY  #{sex}   #{age.to_s.ljust(3)} #{dob} 10/15/25  10/15/25"
  end

  def evidence(codes, numerator = nil)
    numerator ? "#{codes.ljust(NUMERATOR_COLUMN)}#{numerator}" : codes.ljust(NUMERATOR_COLUMN)
  end
end
