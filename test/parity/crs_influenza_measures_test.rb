# frozen_string_literal: true

require "test_helper"
require "date"

# CRS 26.0 influenza GPRA measures (rook#256): §2.3.1 Influenza, GPRA
# denominators 3 (User Population ages 6 months through 17 years) and 4 (User
# Population ages 18 and older). Rules follow the CRS 26.0 M on the twin
# (;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18):
#
# - I12^BGP0D3: BGPAIM=$$AGE^BGP0D36(DFN,2,BGPBDATE) (completed calendar
#   months at the period start); BGPD13 is BGPAIM>5,BGPAGEB<18,BGPACTUP and
#   BGPD16 is BGPAGEB>17,BGPACTUP, where BGPAGEB is the CRS age at the period
#   start (PatientRecord#crs_age_on(period.start_date)).
# - AGE^BGP0D36 months: 12*(y2-y1) + (m2-m1) - (d2<d1 ? 1 : 0), integer
#   arithmetic on year/month/day; a date before birth gives no age.
# - FLU^BGP0D37: vaccine window BD=ED-365 to ED, inclusive; Rook uses its
#   intersection with the Report Period. CVX [BGP FLU IZ CVX CODES], POV
#   [BGP FLU IZ DXS] (ICD-9 V04.8, V04.81), CPT [BGP CPT FLU]. FLCONT: an
#   "Anaphylaxis" contraindication to an influenza CVX, dated birth through
#   period end. NMIREF^BGP0UTL1: an influenza refusal with reason N, dated
#   birth through period end.
#
# Code lists are the §2.3.1.5 text (not the twin taxonomy, which adds CVX 338).
# Every birthDate below is worked by hand against 2025-01-01; the comment
# beside each gives the day count or month count and the resulting age.
# Synthetic patients only.
class CrsInfluenzaMeasuresTest < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  CVX = "http://hl7.org/fhir/sid/cvx"
  CPT = "http://www.ama-assn.org/go/cpt"
  ICD9 = "http://hl7.org/fhir/sid/icd-9-cm"
  ICD10 = "http://hl7.org/fhir/sid/icd-10-cm"
  NDC = "http://hl7.org/fhir/sid/ndc"
  HCPCS = "https://www.cms.gov/Medicare/Coding/HCPCSReleaseCodeSets"
  CONTRAINDICATION = "https://terminology.lakeraven.com/CodeSystem/rpms-immunization-contraindication"
  REFUSAL_REASON = "https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason"
  CONDITION_VER = "http://terminology.hl7.org/CodeSystem/condition-ver-status"
  ALLERGY_VER = "http://terminology.hl7.org/CodeSystem/allergyintolerance-verification"
  ALLERGY_CLINICAL = "http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical"

  PEDS = "Influenza 6 months-17"
  ADULT = "Influenza 18+"
  FLU_LABELS = [ PEDS, ADULT ].freeze
  FLU_IDS = %w[crs-v26-influenza-6mo-17 crs-v26-influenza-18-plus].freeze
  # rook#274: denominator 5 (65+) joins INFLUENZA_MEASURES as the third label.
  # FLU_LABELS / FLU_IDS stay the GPRA pair the tests below index into.
  ALL_FLU_LABELS = [ PEDS, ADULT, "Influenza 65+" ].freeze
  ALL_FLU_IDS = (FLU_IDS + %w[crs-v26-influenza-65-plus]).freeze
  DENTAL_LABELS = [ "Dental Access", "Dental Sealants", "Topical Fluoride" ].freeze

  ABSENCE_TEXT = "No influenza vaccine, contraindication or NMI refusal documented"

  # §2.3.1.5 CVX list, expanded.
  FLU_CVX = %w[
    15 16 88 111 123 125 126 127 128 135 140 141 144 149 150 151 153 155
    158 160 161 166 168 171 185 186 194 197 200 201 202 205 231 320 333
  ].freeze

  # §2.3.1.5 [BGP CPT FLU], expanded.
  FLU_CPT = (
    %w[90630] + ("90653".."90664").to_a + %w[90666 90668] + ("90672".."90674").to_a +
    %w[90682] + ("90685".."90689").to_a + %w[90694 90724 90756 G0008 G8108] +
    ("Q2034".."Q2039").to_a
  ).freeze

  # 1984-06-01 -> 2025-01-01 is 14824 days; 14824*4/1461 = 40 (CRS age 40).
  ADULT_40 = Date.new(1984, 6, 1)
  # 2020-06-01 -> 2025-01-01 is 1675 days; CRS age 4; 55 months.
  CHILD_4 = Date.new(2020, 6, 1)
  # 2014-06-01 -> 2025-01-01 is 3867 days; CRS age 10.
  CHILD_10 = Date.new(2014, 6, 1)

  IN_PERIOD = Date.new(2025, 10, 15)

  # -- Terminology ---------------------------------------------------------------

  def test_terminology_names_the_influenza_systems
    assert_equal CVX, T::CVX
    assert_equal ICD9, T::ICD9
    assert_equal CONTRAINDICATION, T::IMMUNIZATION_CONTRAINDICATION_SYSTEM
    assert_equal REFUSAL_REASON, T::PCC_REFUSAL_REASON_SYSTEM
  end

  def test_influenza_code_lists_are_the_section_2_3_1_5_text_expanded_and_frozen
    assert_equal FLU_CVX.sort, T::INFLUENZA_CVX_CODES.sort
    assert_equal FLU_CPT.sort, T::INFLUENZA_CPT_CODES.sort
    assert_equal %w[V04.8 V04.81], T::INFLUENZA_ICD9_DXS.sort
    [ T::INFLUENZA_CVX_CODES, T::INFLUENZA_CPT_CODES, T::INFLUENZA_ICD9_DXS ].each do |list|
      assert_kind_of Array, list
      assert list.frozen?, "influenza code lists must be frozen"
      assert list.all?(String), "influenza codes must be Strings"
      assert_equal list.uniq.size, list.size, "influenza code lists hold no duplicates"
    end
    refute_includes T::INFLUENZA_CVX_CODES, "338", "Rook keeps the §2.3.1.5 text, not the twin taxonomy"
  end

  def test_influenza_predicates
    assert T.influenza_cvx?(CVX, "150")
    refute T.influenza_cvx?(CVX, "338")
    refute T.influenza_cvx?(CVX, "015")
    refute T.influenza_cvx?(CVX, 150), "a non-String code is never influenza"
    refute T.influenza_cvx?(NDC, "150")
    assert T.influenza_cpt?(CPT, "90630")
    assert T.influenza_cpt?(CPT, "Q2039")
    refute T.influenza_cpt?(CPT, "90665")
    refute T.influenza_cpt?(CPT, 90630), "a non-String code is never influenza"
    refute T.influenza_cpt?(HCPCS, "G0008")
    assert T.influenza_dx?(ICD9, "V04.8")
    assert T.influenza_dx?(ICD9, "V04.81")
    refute T.influenza_dx?(ICD10, "V04.81")
    refute T.influenza_dx?(ICD10, "Z23")
    refute T.influenza_dx?(ICD9, nil)
  end

  # -- Report API ----------------------------------------------------------------

  def test_influenza_measures_constant_names_the_three_labels_in_order
    measures = Rook::Crs::NationalGpraReport::INFLUENZA_MEASURES
    assert_equal ALL_FLU_LABELS, measures.keys
    built = measures.values.map(&:call)
    assert_equal ALL_FLU_IDS, built.map(&:id)
    built.each do |measure|
      assert_kind_of Rook::Crs::Measures::InfluenzaImmunization, measure
      assert_kind_of Rook::MeasureDefinition, measure
      assert_equal :increase, measure.improvement_notation
    end
  end

  def test_influenza_results_are_one_measure_result_per_label_in_order
    report = report_for(patient("ir-1", CHILD_4), immunization("ir-1", "150", IN_PERIOD))
    results = report.influenza_results
    assert_equal ALL_FLU_IDS, results.map { |r| r.measure.id }
    results.each { |r| assert_kind_of Rook::MeasureResult, r }
  end

  def test_influenza_stays_out_of_measures_results_and_memberships
    report = report_for(patient("ir-2", ADULT_40), immunization("ir-2", "150", IN_PERIOD))
    refute_empty report.results
    report.results.map { |r| r.measure.id }.each do |id|
      refute_includes ALL_FLU_IDS, id, "influenza must not enter #results until twin parity"
    end
    ALL_FLU_LABELS.each do |label|
      refute_includes report.memberships.keys, label, "influenza must not enter #memberships"
      refute_includes Rook::Crs::NationalGpraReport::MEASURES.keys, label
      refute_includes Rook::Crs::NationalGpraReport::DENTAL_MEASURES.keys, label
    end
  end

  def test_influenza_result_counts
    report = report_for(
      patient("rc-a", CHILD_4), immunization("rc-a", "150", IN_PERIOD),
      patient("rc-b", CHILD_10),
      patient("rc-c", ADULT_40), immunization("rc-c", "88", IN_PERIOD)
    )
    peds, adult = report.influenza_results
    assert_equal [ 2, 1 ], [ peds.denominator, peds.numerator ]
    assert_equal [ 1, 1 ], [ adult.denominator, adult.numerator ]
    assert_equal [ "rc-b" ], peds.care_gaps.map { |gap| gap.patient.id }
    assert_empty adult.care_gaps
  end

  # -- Done-when (rook#256) ----------------------------------------------------------

  def test_child_with_cvx_150_in_the_period_is_in_the_pediatric_numerator
    report = report_for(patient("FLU-CHILD", CHILD_4), immunization("FLU-CHILD", "150", Date.new(2025, 10, 15)))
    assert report.in_denominator?("FLU-CHILD", PEDS)
    assert report.in_numerator?("FLU-CHILD", PEDS)
    refute report.in_denominator?("FLU-CHILD", ADULT)
  end

  def test_adult_with_an_anaphylaxis_contraindication_is_in_the_adult_numerator
    report = report_for(patient("FLU-CONTRA", ADULT_40),
                        contraindication("FLU-CONTRA", "150", Date.new(2019, 3, 1)))
    assert report.in_denominator?("FLU-CONTRA", ADULT)
    assert report.in_numerator?("FLU-CONTRA", ADULT)
    refute report.in_denominator?("FLU-CONTRA", PEDS)
  end

  def test_adult_with_a_non_nmi_refusal_is_in_the_adult_denominator_only
    report = report_for(patient("FLU-REFUSED", ADULT_40),
                        refusal("FLU-REFUSED", "150", Date.new(2025, 10, 1), reason: "R"))
    assert report.in_denominator?("FLU-REFUSED", ADULT)
    refute report.in_numerator?("FLU-REFUSED", ADULT)
  end

  def test_adult_with_an_undated_influenza_immunization_is_undetermined
    # 1994-06-01 -> 2025-01-01 is 11172 days; CRS age 30.
    report = report_for(patient("FLU-UNDATED", Date.new(1994, 6, 1)), immunization("FLU-UNDATED", "150", nil))
    assert report.in_denominator?("FLU-UNDATED", ADULT)
    refute report.in_numerator?("FLU-UNDATED", ADULT)
    assert_equal 1, report.undetermined_influenza_records
  end

  def test_child_vaccinated_in_the_prior_season_is_not_in_the_numerator
    report = report_for(patient("FLU-PRIOR", CHILD_10), immunization("FLU-PRIOR", "150", Date.new(2024, 11, 1)))
    assert report.in_denominator?("FLU-PRIOR", PEDS)
    refute report.in_numerator?("FLU-PRIOR", PEDS)
  end

  # -- Codes -----------------------------------------------------------------------

  def test_every_influenza_cvx_counts
    FLU_CVX.each do |code|
      report = report_for(patient("cvx", ADULT_40), immunization("cvx", code, IN_PERIOD))
      assert_counts true, report, "cvx", ADULT, "completed Immunization CVX #{code}"
    end
  end

  def test_cvx_near_misses_do_not_count
    [ "338", "015", "115", " 150", "150 ", "1500", "" ].each do |code|
      report = report_for(patient("cvx-no", ADULT_40), immunization("cvx-no", code, IN_PERIOD))
      assert report.in_denominator?("cvx-no", ADULT)
      assert_counts false, report, "cvx-no", ADULT, "completed Immunization CVX #{code.inspect}"
    end
  end

  def test_integer_cvx_code_does_not_count
    report = report_for(patient("cvx-int", ADULT_40), immunization("cvx-int", 150, IN_PERIOD))
    assert_counts false, report, "cvx-int", ADULT, "CVX code given as Integer 150"
  end

  def test_flu_cvx_code_under_another_system_does_not_count
    report = report_for(patient("cvx-sys", ADULT_40), immunization("cvx-sys", "150", IN_PERIOD, system: NDC))
    assert_counts false, report, "cvx-sys", ADULT, "code 150 under the NDC system"
  end

  def test_every_influenza_cpt_counts
    FLU_CPT.each do |code|
      report = report_for(patient("cpt", ADULT_40), procedure("cpt", code, IN_PERIOD))
      assert_counts true, report, "cpt", ADULT, "completed Procedure CPT #{code}"
    end
  end

  def test_cpt_near_misses_do_not_count
    %w[90665 90667 90675 Q2040 90652 90690 90695 g0008 Q2033].each do |code|
      report = report_for(patient("cpt-no", ADULT_40), procedure("cpt-no", code, IN_PERIOD))
      assert_counts false, report, "cpt-no", ADULT, "completed Procedure CPT #{code}"
    end
  end

  def test_flu_hcpcs_under_a_hcpcs_system_does_not_count
    # RPMS stores HCPCS G/Q codes in its CPT file: the declared system is CPT.
    report = report_for(patient("hcpcs", ADULT_40), procedure("hcpcs", "G0008", IN_PERIOD, system: HCPCS))
    assert_counts false, report, "hcpcs", ADULT, "G0008 under a HCPCS system"
  end

  def test_old_influenza_povs_count
    %w[V04.8 V04.81].each do |code|
      report = report_for(patient("pov", ADULT_40), pov("pov", code, IN_PERIOD))
      assert_counts true, report, "pov", ADULT, "ICD-9 POV #{code}"
    end
  end

  def test_icd10_z23_and_flu_pov_in_the_wrong_system_do_not_count
    [ [ ICD10, "Z23" ], [ ICD10, "V04.81" ], [ ICD10, "V04.8" ], [ ICD9, "V04" ], [ ICD9, "V04.82" ] ].each do |system, code|
      report = report_for(patient("pov-no", ADULT_40), pov("pov-no", code, IN_PERIOD, system: system))
      assert_counts false, report, "pov-no", ADULT, "POV #{system} #{code}"
    end
  end

  def test_refuted_or_entered_in_error_flu_pov_does_not_count
    %w[refuted entered-in-error].each do |verification|
      report = report_for(patient("pov-ver", ADULT_40), pov("pov-ver", "V04.81", IN_PERIOD, verification: verification))
      assert_counts false, report, "pov-ver", ADULT, "V04.81 POV #{verification}"
    end
    report = report_for(patient("pov-ver2", ADULT_40),
                        pov("pov-ver2", "V04.81", IN_PERIOD, verification: %w[confirmed refuted]))
    assert_counts false, report, "pov-ver2", ADULT, "V04.81 POV with a refuted coding beside a confirmed one"
  end

  def test_problem_list_flu_code_is_not_a_pov
    condition = pov("pl", "V04.81", IN_PERIOD)
    condition["category"] = [ { "coding" => [ { "code" => "problem-list-item" } ] } ]
    report = report_for(patient("pl", ADULT_40), condition)
    assert_counts false, report, "pl", ADULT, "problem-list V04.81"
  end

  def test_flu_pov_is_dated_by_recorded_date_only
    condition = pov("pov-onset", "V04.81", nil)
    condition["onsetDateTime"] = IN_PERIOD.iso8601
    report = report_for(patient("pov-onset", ADULT_40), condition)
    assert_counts false, report, "pov-onset", ADULT, "V04.81 POV with only onsetDateTime"
    assert_equal 1, report.undetermined_influenza_records
  end

  # -- Age ---------------------------------------------------------------------------

  def test_crs_age_in_months_uses_integer_calendar_arithmetic
    {
      [ "2024-07-01", Date.new(2025, 1, 1) ] => 6,
      [ "2024-07-02", Date.new(2025, 1, 1) ] => 5,
      # Integer arithmetic, not Date#>> clamping: 12*1 + (2-8) - (28<31) = 5.
      [ "2024-08-31", Date.new(2025, 2, 28) ] => 5,
      [ "2024-08-31", Date.new(2025, 3, 31) ] => 7,
      [ "2000-02-29", Date.new(2001, 2, 28) ] => 11,
      [ "2000-02-29", Date.new(2001, 3, 1) ] => 12,
      [ "2024-08-31", Date.new(2024, 8, 31) ] => 0,
      [ "1984-06-01", Date.new(2025, 1, 1) ] => 487
    }.each do |(dob, on), months|
      record = Rook::Crs::PatientRecord.new("resourceType" => "Patient", "id" => "m", "birthDate" => dob)
      assert_equal months, record.crs_age_in_months_on(on), "months from #{dob} to #{on}"
    end
  end

  def test_crs_age_in_months_before_birth_is_nil
    record = Rook::Crs::PatientRecord.new("resourceType" => "Patient", "id" => "m", "birthDate" => "2024-08-31")
    assert_nil record.crs_age_in_months_on(Date.new(2024, 8, 30))
  end

  def test_pediatric_denominator_starts_at_six_completed_months
    report = report_for(
      # 2024-07-01 -> 2025-01-01: 12 + (1-7) - 0 = 6 months. In.
      patient("m6", Date.new(2024, 7, 1)),
      # 2024-07-02 -> 2025-01-01: 12 + (1-7) - 1 = 5 months. Out.
      patient("m5", Date.new(2024, 7, 2))
    )
    assert report.in_denominator?("m6", PEDS)
    refute report.in_denominator?("m5", PEDS)
    refute report.in_denominator?("m5", ADULT)
  end

  def test_patient_born_after_the_period_start_is_in_no_influenza_denominator
    report = report_for(patient("newborn", Date.new(2025, 3, 1)), immunization("newborn", "150", IN_PERIOD))
    FLU_LABELS.each do |label|
      refute report.in_denominator?("newborn", label), "born after period start: not in #{label}"
      refute report.in_numerator?("newborn", label)
    end
  end

  def test_crs_age_seventeen_at_start_is_pediatric_even_if_eighteen_by_the_end
    report = report_for(
      # 2007-06-01 -> 2025-01-01 is 6424 days: CRS age 17 (6788 days, 18, at period end).
      patient("age17", Date.new(2007, 6, 1)), immunization("age17", "150", IN_PERIOD),
      # 2007-01-01 -> 2025-01-01 is 6575 days: CRS age 18.
      patient("age18", Date.new(2007, 1, 1)), immunization("age18", "150", IN_PERIOD),
      # 2007-01-02 -> 2025-01-01 is 6574 days: CRS age 17.
      patient("age17b", Date.new(2007, 1, 2))
    )
    assert report.in_denominator?("age17", PEDS)
    assert report.in_numerator?("age17", PEDS)
    refute report.in_denominator?("age17", ADULT)
    refute report.in_numerator?("age17", ADULT)
    assert report.in_denominator?("age18", ADULT)
    assert report.in_numerator?("age18", ADULT)
    refute report.in_denominator?("age18", PEDS)
    assert report.in_denominator?("age17b", PEDS)
    refute report.in_denominator?("age17b", ADULT)
  end

  def test_non_user_population_patient_is_in_no_influenza_denominator
    report = report_for(patient("ben02", ADULT_40, beneficiary: "02"), immunization("ben02", "150", IN_PERIOD))
    FLU_LABELS.each do |label|
      refute report.in_denominator?("ben02", label)
      refute report.in_numerator?("ben02", label)
    end
  end

  def test_held_out_patient_is_in_no_influenza_population
    report = report_for(
      patient("held", ADULT_40, held_out: true), immunization("held", "150", IN_PERIOD),
      patient("kept", ADULT_40), immunization("kept", "150", IN_PERIOD)
    )
    FLU_LABELS.each do |label|
      refute report.in_denominator?("held", label)
      refute report.in_numerator?("held", label)
    end
    adult = report.influenza_results.fetch(FLU_LABELS.index(ADULT))
    assert_equal [ 1, 1 ], [ adult.denominator, adult.numerator ]
  end

  # -- Window --------------------------------------------------------------------------

  def test_vaccine_window_edges_in_a_one_year_period
    {
      Date.new(2025, 1, 1) => true, Date.new(2025, 12, 31) => true,
      Date.new(2024, 12, 31) => false, Date.new(2026, 1, 1) => false
    }.each do |day, counts|
      [
        immunization("win", "150", day), procedure("win", "90686", day), pov("win", "V04.81", day)
      ].each do |record|
        report = report_for(patient("win", ADULT_40), record)
        assert_counts counts, report, "win", ADULT, "#{record['resourceType']} dated #{day}"
      end
    end
  end

  def test_vaccine_window_in_a_two_year_period_opens_365_days_before_period_end
    period = Date.new(2024, 1, 1)..Date.new(2025, 12, 31)
    # 2025-12-31 - 365 = 2024-12-31: the window is [2024-12-31, 2025-12-31].
    {
      Date.new(2024, 12, 31) => true, Date.new(2025, 12, 31) => true,
      Date.new(2024, 12, 30) => false, Date.new(2024, 6, 1) => false, Date.new(2024, 1, 1) => false
    }.each do |day, counts|
      [ immunization("win2", "150", day), procedure("win2", "90686", day) ].each do |record|
        report = report_for(patient("win2", ADULT_40), record, period: period)
        assert report.in_denominator?("win2", ADULT)
        assert_counts counts, report, "win2", ADULT, "#{record['resourceType']} dated #{day} in a 2-year period"
      end
    end
  end

  def test_date_time_occurrence_counts
    record = immunization("dt", "150", nil)
    record["occurrenceDateTime"] = "2025-10-15T09:30:00-07:00"
    report = report_for(patient("dt", ADULT_40), record)
    assert_counts true, report, "dt", ADULT, "occurrenceDateTime with a time"
  end

  # -- Contraindication (FLCONT^BGP0D37) ---------------------------------------------------

  def test_anaphylaxis_contraindication_dates
    {
      Date.new(2019, 3, 1) => true,
      Date.new(2025, 12, 31) => true,
      ADULT_40 => true,
      Date.new(2026, 1, 1) => false,
      Date.new(1980, 1, 1) => false
    }.each do |day, counts|
      report = report_for(patient("ci", ADULT_40), contraindication("ci", "150", day))
      assert_counts counts, report, "ci", ADULT, "Anaphylaxis contraindication dated #{day}"
    end
  end

  def test_contraindication_counts_for_a_child_too
    report = report_for(patient("ci-kid", CHILD_4), contraindication("ci-kid", "88", Date.new(2022, 1, 5)))
    assert_counts true, report, "ci-kid", PEDS, "Anaphylaxis contraindication dated 2022-01-05"
  end

  def test_contraindications_that_do_not_count
    day = Date.new(2019, 3, 1)
    [
      [ contraindication("ci-no", "150", day, reason: "Anaphylactic Egg Allergy"), "reason Anaphylactic Egg Allergy" ],
      [ contraindication("ci-no", "150", day, reason: "anaphylaxis"), "reason anaphylaxis (case differs)" ],
      [ contraindication("ci-no", "150", day, reason_system: "http://snomed.info/sct"), "reason in another system" ],
      [ contraindication("ci-no", "115", day), "contraindicated vaccine CVX 115" ],
      [ contraindication("ci-no", "150", day, vaccine_system: NDC), "contraindicated vaccine not coded in CVX" ],
      [ contraindication("ci-no", "150", day, verification: [ "refuted" ]), "refuted" ],
      [ contraindication("ci-no", "150", day, verification: [ "entered-in-error" ]), "entered-in-error" ],
      [ contraindication("ci-no", "150", day, verification: %w[confirmed refuted]), "confirmed plus refuted" ]
    ].each do |record, what|
      report = report_for(patient("ci-no", ADULT_40), record)
      assert report.in_denominator?("ci-no", ADULT)
      assert_counts false, report, "ci-no", ADULT, "contraindication: #{what}"
    end
  end

  def test_undated_anaphylaxis_contraindication_is_undetermined
    report = report_for(patient("ci-und", ADULT_40), contraindication("ci-und", "150", nil))
    assert_counts false, report, "ci-und", ADULT, "undated Anaphylaxis contraindication"
    assert_equal 1, report.undetermined_influenza_records
  end

  # -- NMI refusal (NMIREF^BGP0UTL1) --------------------------------------------------------

  def test_nmi_refusal_dates
    {
      IN_PERIOD => true,
      Date.new(2010, 1, 1) => true,
      ADULT_40 => true,
      Date.new(2025, 12, 31) => true,
      Date.new(2026, 1, 1) => false,
      Date.new(1980, 1, 1) => false
    }.each do |day, counts|
      report = report_for(patient("nmi", ADULT_40), refusal("nmi", "150", day))
      assert_counts counts, report, "nmi", ADULT, "NMI refusal dated #{day}"
    end
  end

  def test_refusals_that_do_not_count
    day = IN_PERIOD
    [
      [ refusal("ref-no", "150", day, reason: "R"), "reason R" ],
      [ refusal("ref-no", "150", day, reason: nil), "no reason" ],
      [ refusal("ref-no", "150", day, reason: "n"), "reason n (case differs)" ],
      [ refusal("ref-no", "150", day, reason_system: "http://terminology.hl7.org/CodeSystem/v3-ActReason"),
        "reason N in another system" ],
      [ refusal("ref-no", "115", day), "non-influenza CVX 115" ],
      [ refusal("ref-no", "338", day), "CVX 338 (twin taxonomy only)" ]
    ].each do |record, what|
      report = report_for(patient("ref-no", ADULT_40), record)
      assert report.in_denominator?("ref-no", ADULT)
      assert_counts false, report, "ref-no", ADULT, "refusal: #{what}"
    end
  end

  def test_undated_nmi_refusal_is_undetermined
    report = report_for(patient("nmi-und", ADULT_40), refusal("nmi-und", "150", nil))
    assert_counts false, report, "nmi-und", ADULT, "undated NMI refusal"
    assert_equal 1, report.undetermined_influenza_records
  end

  # -- Status --------------------------------------------------------------------------

  def test_immunization_status_gate
    {
      "completed" => true,
      "not-done" => false,
      "entered-in-error" => false,
      "unknown" => false,
      "Completed" => false,
      OMIT => false
    }.each do |status, counts|
      report = report_for(patient("st", ADULT_40), immunization("st", "150", IN_PERIOD, status: status))
      what = status.equal?(OMIT) ? "absent" : status.inspect
      assert_counts counts, report, "st", ADULT, "Immunization CVX 150 with status #{what}"
    end
  end

  def test_entered_in_error_immunization_with_an_nmi_reason_does_not_count
    record = refusal("st-eie", "150", IN_PERIOD)
    record["status"] = "entered-in-error"
    report = report_for(patient("st-eie", ADULT_40), record)
    assert_counts false, report, "st-eie", ADULT, "entered-in-error Immunization carrying reason N"
  end

  def test_procedure_status_gate
    [ "in-progress", "not-done", "entered-in-error", "unknown", "Completed", OMIT ].each do |status|
      report = report_for(patient("pst", ADULT_40), procedure("pst", "90686", IN_PERIOD, status: status))
      what = status.equal?(OMIT) ? "absent" : status.inspect
      assert_counts false, report, "pst", ADULT, "Procedure CPT 90686 with status #{what}"
    end
  end

  # -- Undetermined ------------------------------------------------------------------------

  def test_missing_or_malformed_dates_on_a_flu_immunization_are_undetermined_without_raising
    [ nil, "2025-13-45", "10/15/2025", "2025-10", "", 20_251_015 ].each do |bad|
      record = immunization("und", "150", nil)
      record["occurrenceDateTime"] = bad unless bad.nil?
      # Must not raise: an unparseable date is undetermined, never an error.
      report = report_for(patient("und", ADULT_40), record)
      refute report.in_numerator?("und", ADULT), "occurrenceDateTime #{bad.inspect} must not count"
      assert report.in_denominator?("und", ADULT)
      assert_equal 1, report.undetermined_influenza_records, "occurrenceDateTime #{bad.inspect}"
    end
  end

  def test_undated_or_malformed_flu_procedure_and_pov_are_undetermined
    [ nil, "2025-13-45" ].each do |bad|
      cpt = procedure("und-p", "90686", nil)
      cpt["performedDateTime"] = bad unless bad.nil?
      report = report_for(patient("und-p", ADULT_40), cpt)
      assert_counts false, report, "und-p", ADULT, "CPT 90686 performedDateTime #{bad.inspect}"
      assert_equal 1, report.undetermined_influenza_records, "CPT 90686 performedDateTime #{bad.inspect}"

      condition = pov("und-c", "V04.81", nil)
      condition["recordedDate"] = bad unless bad.nil?
      report = report_for(patient("und-c", ADULT_40), condition)
      assert_counts false, report, "und-c", ADULT, "V04.81 recordedDate #{bad.inspect}"
      assert_equal 1, report.undetermined_influenza_records, "V04.81 recordedDate #{bad.inspect}"
    end
  end

  def test_undated_records_that_are_not_influenza_evidence_are_not_counted
    [
      [ immunization("nf", "115", nil), "completed Immunization CVX 115" ],
      [ procedure("nf", "27447", nil), "completed Procedure CPT 27447" ],
      [ pov("nf", "Z23", nil, system: ICD10), "ICD-10 POV Z23" ],
      [ immunization("nf", "150", nil, status: "entered-in-error"), "entered-in-error Immunization CVX 150" ],
      [ immunization("nf", "150", nil, status: "unknown"), "Immunization CVX 150 status unknown" ],
      [ refusal("nf", "150", nil, reason: "R"), "refusal reason R" ],
      [ procedure("nf", "90686", nil, status: "not-done"), "not-done Procedure CPT 90686" ],
      [ pov("nf", "V04.81", nil, verification: "refuted"), "refuted V04.81 POV" ],
      [ contraindication("nf", "150", nil, reason: "Anaphylactic Egg Allergy"), "egg-allergy contraindication" ],
      [ contraindication("nf", "150", nil, verification: [ "entered-in-error" ]), "entered-in-error contraindication" ]
    ].each do |record, what|
      report = report_for(patient("nf", ADULT_40), record)
      assert_equal 0, report.undetermined_influenza_records, "undated #{what} is not an influenza record"
    end
  end

  def test_malformed_dates_on_non_influenza_records_are_not_read
    knee = procedure("knee", "27447", nil)
    knee["performedDateTime"] = "2025-13-45"
    other = immunization("knee", "115", nil)
    other["occurrenceDateTime"] = "2019-03"
    report = report_for(patient("knee", ADULT_40), knee, other)
    count = begin
      report.undetermined_influenza_records
    rescue ArgumentError => e
      flunk "non-influenza records must not be read for the undated count: #{e.message}"
    end
    assert_equal 0, count
  end

  def test_undetermined_count_sums_records_across_patients
    report = report_for(
      patient("sum-a", ADULT_40), immunization("sum-a", "150", nil), procedure("sum-a", "90686", nil),
      patient("sum-b", CHILD_4), contraindication("sum-b", "88", nil),
      patient("sum-c", CHILD_10)
    )
    assert_equal 3, report.undetermined_influenza_records
  end

  def test_undetermined_count_includes_held_out_patients
    report = report_for(patient("held-und", ADULT_40, held_out: true), immunization("held-und", "150", nil))
    assert_includes report.undetermined_patients, "held-und"
    assert_equal 1, report.undetermined_influenza_records
  end

  def test_clean_run_has_no_undetermined_influenza_records
    report = report_for(patient("clean", ADULT_40), immunization("clean", "150", IN_PERIOD))
    assert_equal 0, report.undetermined_influenza_records
    assert_equal 0, report.unclassified_immunizations
  end

  # -- Unclassified Immunizations -----------------------------------------------------------

  def test_ndc_only_immunization_is_unclassified_and_never_counts
    report = report_for(patient("ndc", ADULT_40), immunization("ndc", "49281-0425-50", IN_PERIOD, system: NDC))
    assert_equal 1, report.unclassified_immunizations
    assert report.in_denominator?("ndc", ADULT)
    assert_counts false, report, "ndc", ADULT, "NDC-only Immunization"
    assert_includes gap_reason(report, "ndc", ADULT), "cannot determine"
  end

  def test_unclassified_immunization_forms
    [
      [ immunization("uc", "150", IN_PERIOD, system: NDC), 1, "code 150 under NDC only" ],
      [ immunization("uc", 150, IN_PERIOD), 1, "CVX coding with an Integer code" ],
      [ immunization("uc", nil, IN_PERIOD).tap { |r| r.delete("vaccineCode") }, 1, "no vaccineCode" ],
      [ immunization("uc", "150", IN_PERIOD, system: NDC, status: "not-done"), 1, "not-done, NDC only" ],
      [ immunization("uc", "150", IN_PERIOD, system: NDC, status: "entered-in-error"), 0, "entered-in-error, NDC only" ],
      [ immunization("uc", "115", IN_PERIOD), 0, "CVX 115 (classified, not influenza)" ],
      [ with_extra_coding(immunization("uc", "150", IN_PERIOD), NDC, "49281-0425-50"), 0, "CVX plus NDC" ]
    ].each do |record, expected, what|
      report = report_for(patient("uc", ADULT_40), record)
      assert_equal expected, report.unclassified_immunizations, what
    end
  end

  def test_unclassified_count_sums_across_patients_including_held_out
    report = report_for(
      patient("uc-a", ADULT_40), immunization("uc-a", "x", IN_PERIOD, system: NDC),
      patient("uc-b", ADULT_40, held_out: true), immunization("uc-b", "y", IN_PERIOD, system: NDC)
    )
    assert_equal 2, report.unclassified_immunizations
  end

  # -- Care gaps -----------------------------------------------------------------------------

  def test_gap_reason_states_absence_without_any_influenza_record
    report = report_for(patient("gap-none", ADULT_40), patient("gap-kid", CHILD_4))
    assert_equal ABSENCE_TEXT, gap_reason(report, "gap-none", ADULT)
    assert_equal ABSENCE_TEXT, gap_reason(report, "gap-kid", PEDS)
  end

  def test_gap_reason_keeps_absence_text_for_a_non_influenza_or_rejected_record
    [
      immunization("gap-no", "115", IN_PERIOD),
      refusal("gap-no", "150", IN_PERIOD, reason: "R"),
      immunization("gap-no", "150", Date.new(2024, 11, 1))
    ].each do |record|
      report = report_for(patient("gap-no", ADULT_40), record)
      assert_equal ABSENCE_TEXT, gap_reason(report, "gap-no", ADULT)
    end
  end

  def test_gap_reason_cannot_determine_for_undated_influenza_records
    [
      immunization("gap-und", "150", nil),
      immunization("gap-und", "150", "2025-13-45"),
      procedure("gap-und", "90686", nil),
      pov("gap-und", "V04.81", nil),
      contraindication("gap-und", "150", nil),
      refusal("gap-und", "150", nil)
    ].each do |record|
      report = report_for(patient("gap-und", ADULT_40), record)
      reason = gap_reason(report, "gap-und", ADULT)
      assert_includes reason, "cannot determine", "undated #{record['resourceType']}: #{reason.inspect}"
      refute_equal ABSENCE_TEXT, reason
    end
  end

  def test_no_gap_for_a_patient_in_the_numerator_with_an_undated_record_too
    report = report_for(patient("gap-hit", CHILD_4),
                        immunization("gap-hit", "150", IN_PERIOD),
                        procedure("gap-hit", "90686", nil))
    peds = report.influenza_results.first
    refute_includes peds.care_gaps.map { |gap| gap.patient.id }, "gap-hit"
  end

  # -- Independence from the trio and dental -------------------------------------------------

  def test_influenza_records_do_not_change_trio_or_dental_memberships
    base = [ patient("ind-a", ADULT_40), patient("ind-k", CHILD_10) ]
    flu = [
      immunization("ind-a", "150", IN_PERIOD), procedure("ind-a", "90686", IN_PERIOD),
      pov("ind-a", "V04.81", IN_PERIOD), contraindication("ind-a", "150", Date.new(2019, 3, 1)),
      refusal("ind-k", "150", IN_PERIOD), immunization("ind-k", "88", IN_PERIOD)
    ]
    without = report_for(base)
    with = report_for(base, flu)
    assert_equal without.memberships, with.memberships
    assert_equal without.results.map { |r| [ r.measure.id, r.denominator, r.numerator ] },
                 with.results.map { |r| [ r.measure.id, r.denominator, r.numerator ] }
    %w[ind-a ind-k].each do |id|
      DENTAL_LABELS.each do |label|
        assert_equal without.in_denominator?(id, label), with.in_denominator?(id, label), "#{id} #{label} denominator"
        assert_equal without.in_numerator?(id, label), with.in_numerator?(id, label), "#{id} #{label} numerator"
      end
    end
    assert with.in_numerator?("ind-a", ADULT)
    assert with.in_numerator?("ind-k", PEDS)
  end

  def test_unknown_labels_still_raise
    report = report_for(patient("lbl", ADULT_40))
    # "Influenza 65+" became a real label in rook#274; another stratum stays unknown.
    assert_raises(ArgumentError) { report.in_denominator?("lbl", "Influenza 50+") }
    assert_raises(ArgumentError) { report.in_numerator?("lbl", "Influenza") }
  end

  private

  # A sentinel for "leave this key out of the resource entirely".
  OMIT = Object.new.freeze

  def report_for(*groups, period: PERIOD)
    Rook::Crs::NationalGpraReport.new(resources: groups.flatten, period: period)
  end

  # User Population: beneficiary 01, GPRA community, one AMB visit
  # (enc-<id>, 2025-06-01). +held_out+ marks that visit with the site-profile
  # undetermined extension.
  def patient(id, dob, beneficiary: "01", held_out: false)
    visit = {
      "resourceType" => "Encounter", "id" => "enc-#{id}", "status" => "finished",
      "class" => { "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode", "code" => "AMB" },
      "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => "01" } ] } ],
      "subject" => { "reference" => "Patient/#{id}" },
      "period" => { "start" => "2025-06-01" }
    }
    visit["extension"] = [ { "url" => Rook::SiteProfile::UNDETERMINED_EXTENSION } ] if held_out
    [
      {
        "resourceType" => "Patient", "id" => id, "gender" => "female",
        "birthDate" => dob.iso8601,
        "extension" => [
          { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary },
          { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
        ]
      },
      visit
    ]
  end

  def next_seq
    @seq = (@seq || 0) + 1
  end

  def iso(date)
    date.respond_to?(:iso8601) ? date.iso8601 : date
  end

  # V IMMUNIZATION: Immunization, vaccineCode in +system+ (CVX by default).
  def immunization(patient_id, code, date, status: "completed", system: CVX)
    resource = {
      "resourceType" => "Immunization", "id" => "imm-#{patient_id}-#{next_seq}",
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "vaccineCode" => { "coding" => [ { "system" => system, "code" => code } ] }
    }
    resource["status"] = status unless status.equal?(OMIT)
    resource["occurrenceDateTime"] = iso(date) unless date.nil?
    resource
  end

  # PCC refusal of an influenza immunization: a not-done Immunization with a
  # pcc-refusal-reason statusReason (+reason+ nil leaves statusReason out).
  def refusal(patient_id, code, date, reason: "N", reason_system: REFUSAL_REASON)
    resource = immunization(patient_id, code, date, status: "not-done")
    resource["statusReason"] = { "coding" => [ { "system" => reason_system, "code" => reason } ] } if reason
    resource
  end

  # Immunization-package contraindication: AllergyIntolerance whose code is the
  # contraindicated vaccine and whose reaction manifestation is the reason.
  # Amended in round 4 (rook#256): only an active, confirmed contraindication
  # counts, so the default is clinicalStatus active and verificationStatus
  # confirmed; +clinical+ / +verification+ nil leaves that status out.
  def contraindication(patient_id, cvx, date, reason: "Anaphylaxis", reason_system: CONTRAINDICATION,
                       vaccine_system: CVX, clinical: %w[active], verification: %w[confirmed])
    resource = {
      "resourceType" => "AllergyIntolerance", "id" => "ai-#{patient_id}-#{next_seq}",
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "code" => { "coding" => [ { "system" => vaccine_system, "code" => cvx } ] },
      "reaction" => [ { "manifestation" => [ { "coding" => [ { "system" => reason_system, "code" => reason } ] } ] } ]
    }
    resource["recordedDate"] = iso(date) unless date.nil?
    if clinical
      resource["clinicalStatus"] = {
        "coding" => Array(clinical).map { |code| { "system" => ALLERGY_CLINICAL, "code" => code } }
      }
    end
    if verification
      resource["verificationStatus"] = {
        "coding" => Array(verification).map { |code| { "system" => ALLERGY_VER, "code" => code } }
      }
    end
    resource
  end

  # V CPT / V TRANSACTION: Procedure in the CPT system.
  def procedure(patient_id, code, date, status: "completed", system: CPT)
    resource = {
      "resourceType" => "Procedure", "id" => "proc-#{patient_id}-#{next_seq}",
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["status"] = status unless status.equal?(OMIT)
    resource["performedDateTime"] = iso(date) unless date.nil?
    resource
  end

  # V POV: encounter-diagnosis Condition dated by recordedDate.
  def pov(patient_id, code, date, system: ICD9, verification: nil)
    resource = {
      "resourceType" => "Condition", "id" => "cond-#{patient_id}-#{next_seq}",
      "category" => [ { "coding" => [ { "code" => "encounter-diagnosis" } ] } ],
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["recordedDate"] = iso(date) unless date.nil?
    if verification
      resource["verificationStatus"] = {
        "coding" => Array(verification).map { |code| { "system" => CONDITION_VER, "code" => code } }
      }
    end
    resource
  end

  def with_extra_coding(resource, system, code)
    resource["vaccineCode"]["coding"] << { "system" => system, "code" => code }
    resource
  end

  def gap_reason(report, patient_id, label)
    index = FLU_LABELS.index(label)
    result = report.influenza_results.fetch(index)
    gap = result.care_gaps.find { |g| g.patient.id == patient_id }
    refute_nil gap, "#{patient_id} must have a #{label} care gap"
    gap.reason
  end

  def assert_counts(expected, report, id, label, what)
    assert_equal expected, report.in_numerator?(id, label),
                 "#{what}: expected #{expected ? 'in' : 'NOT in'} the #{label} numerator"
  end
end
