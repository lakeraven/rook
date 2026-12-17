# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "../../features/parity/support/crs_report"

# A Report Period header is a line that starts with "Report Period:". CRS 26.0's
# influenza definition page wraps prose onto a line where "Report Period:"
# follows other text; that line is not a header (rook#257).
class CrsReportPeriodProseTest < Minitest::Test
  REPORT = ParityHarness::CrsReport
  OUTPUT_ERROR = REPORT::OutputError
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  INFLUENZA = "Influenza"
  INFLUENZA_6MO_17 = "Influenza 6 months-17"
  PEDS_NUMERATOR = "Documented Influenza IZ 6 mos - 17 yrs (GPRA)"
  ADULT_NUMERATOR = "Documented Influenza IZ 18+ (GPRAMA)"

  INFLUENZA_DESCRIPTIONS = {
    419 => "List of patients 6 months to 17 yrs with influenza vaccination, contraindication, or NMI refusal.",
    420 => "List of patients 6 months to 17 yrs without influenza vaccination, contraindication, or NMI refusal.",
    421 => "List of patients 18+ yrs with influenza vaccination, contraindication, or NMI refusal.",
    422 => "List of patients 18+ yrs without influenza vaccination, contraindication, or NMI refusal."
  }.freeze

  HEADER_PERIOD = "                  Report Period: Jan 01, 2025 to Dec 31, 2025"
  OTHER_HEADER_PERIOD = "                  Report Period: Jan 01, 2024 to Dec 31, 2024"

  # Verbatim wrap from the CRS 26.0 influenza definition page, trailing spaces kept.
  PROSE = [
    "Contraindication: Any of the following documented any time before the end ",
    "of the Report Period: A) Contraindication in the Immunization Package of ",
    "\"Anaphylaxis\" or B) PCC NMI Refusal."
  ].freeze
  PROSE_PERIOD_LINE = PROSE[1]

  LEGEND = [
    "UP=User Pop; AC=Active Clinical; UPDM=User Pop Diabetic; AD=Active Diabetic;",
    "AAD=Active Adult Diabetic; PREG=Pregnant Female; IMM=Active IMM Pkg Pt; ",
    "CHD=Active Coronary Heart Disease; HR=High Risk Patient",
    "PATIENT NAME            HRN    COMMUNITY     SEX AGE DOB      LAST MEDI-  LAST ",
    " DENOMINATOR                  NUMERATOR                       CAL VISIT   VISIT",
    "-" * 80
  ].freeze
  NUMERATOR_COLUMN = LEGEND[4].index("NUMERATOR")

  def test_prose_naming_the_report_period_on_the_definition_page_parses
    result = parse(report)

    peds = result.fetch(INFLUENZA_6MO_17)
    assert_equal %w[990059], peds.fetch("denominator").sort
    assert_equal({ PEDS_NUMERATOR => %w[990059] }, peds.fetch("numerator"))

    adult = result.fetch(INFLUENZA)
    assert_equal %w[990060 990061 990062], adult.fetch("denominator").sort
    assert_equal({ ADULT_NUMERATOR => %w[990060 990061] }, adult.fetch("numerator").transform_values(&:sort))
  end

  def test_a_header_with_another_period_still_raises_beside_the_prose
    lines = report
    at = lines.rindex(HEADER_PERIOD)
    lines[at] = OTHER_HEADER_PERIOD

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_equal "#{INFLUENZA_6MO_17}, #{INFLUENZA}: Report Period does not match the requested period", error.message
  end

  def test_prose_alone_does_not_satisfy_the_report_period_check
    lines = report.reject { |line| line == HEADER_PERIOD }
    assert_equal 1, lines.count { |line| line.include?("Report Period:") }
    assert_includes lines, PROSE_PERIOD_LINE

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_equal "#{INFLUENZA_6MO_17}, #{INFLUENZA}: Report Period is not in the patient-list section", error.message
  end

  private

  def parse(lines)
    REPORT.parse(lines, measures: [ REPORT::INFLUENZA_6MO_17, REPORT::INFLUENZA ],
      descriptions: INFLUENZA_DESCRIPTIONS, period: PERIOD)
  end

  def report
    child = patient("ZZROOKPARITY,ZEST-ABCD", "990059", "F", 6, "04/01/19")
    adult_imm = patient("ZZROOKPARITY,ASH-ABCD", "990060", "M", 41, "03/01/84")
    adult_refusal = patient("ZZROOKPARITY,BIRCH", "990061", "F", 46, "05/01/79")
    adult_declined = patient("ZZROOKPARITY,CEDAR", "990062", "M", 34, "08/01/90")

    list_page(30, INFLUENZA_6MO_17, 419, [ [ child, evidence("UP", "10/15/25 Imm 150") ] ]) +
      list_page(31, nil, 420, []) +
      definition_page(32) +
      list_page(33, INFLUENZA, 421, [
        [ adult_imm, evidence("UP", "03/01/19 Contra Anaphylaxis") ],
        [ adult_refusal, evidence("UP", "10/01/25 NMI Refusal") ]
      ]) +
      list_page(34, nil, 422, [ [ adult_declined, evidence("UP") ] ]) +
      [ "", "END OF SECTION 2", "", "END OF REPORT" ]
  end

  def banner(number)
    [
      "", "", "", "\f", "",
      "                       ***** SENSITIVE INFORMATION *****",
      "   SM                              Dec 06, 2026   Section 2 of 2, Page #{number}",
      "",
      "                  ***  IHS 2025 GPRA/GPRAMA Patient List  ***",
      "                             CRS 2025, Version 25.1",
      "                                DEMO IHS CLINIC",
      HEADER_PERIOD
    ]
  end

  def list_page(number, heading, ien, rows)
    banner(number) + [ "                                  All Patients", "", "-" * 80 ] +
      (heading ? [ heading, "" ] : []) + [ INFLUENZA_DESCRIPTIONS.fetch(ien), "" ] + LEGEND +
      (rows.empty? ? [ "Total # of patients on list: 0" ] : rows.flatten)
  end

  def definition_page(number)
    banner(number) + [
      "              Previous Year Period:  Jan 01, 2024 to Dec 31, 2024",
      "                 Baseline Period:  Jan 01, 2010 to Dec 31, 2010",
      "-" * 80,
      INFLUENZA,
      "",
      "Denominator(s):",
      " - User Population patients ages 18 and older.",
      "",
      "Numerator(s):",
      " - Patients with influenza vaccine, contraindication or refusal.",
      "",
      "Logic:"
    ] + PROSE + [ "", "Performance Measure Description:", "", "" ]
  end

  def patient(name, hrn, sex, age, dob)
    "#{name.ljust(24)}#{hrn} ZZROOKPARITY  #{sex}   #{age.to_s.ljust(3)} #{dob} 10/15/25  10/15/25"
  end

  def evidence(codes, numerator = nil)
    numerator ? "#{codes.ljust(NUMERATOR_COLUMN)}#{numerator}" : codes.ljust(NUMERATOR_COLUMN)
  end
end
