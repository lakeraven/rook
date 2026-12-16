# frozen_string_literal: true

require "test_helper"
require "date"

# CRS 26.0 dental GPRA measures (rook#121): Access to Dental Services
# (§2.2.1), Dental Sealants (§2.2.2) and Topical Fluoride (§2.2.3), each over
# the User Population. Rules follow the CRS 26.0 M (BGP0D1, BGP0D21,
# BGP0D211, BGP0D3, BGP0D3A; ;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18):
#
# - Age is CRS day-count age at the REPORT PERIOD START
#   (BGPAGEB=$$AGE^AUPNPAT(DFN,BGPBDATE), BGP0D1; §1.2.1):
#   whole days * 4 / 1461, i.e. PatientRecord#crs_age_on(period.start_date).
# - Access numerator DENTSRVD^BGP0D211; sealants I10/I101^BGP0D3 with
#   SEAL/SEALR/SEALDEV^BGP0D3A; fluoride TF^BGP0D3A.
#
# Every birthDate below is worked by hand from the CRS day-count rule against
# 2025-01-01 (and, where it matters, 2025-12-31); the comment beside each one
# gives the day count and the resulting age. Synthetic patients only.
class CrsDentalMeasuresTest < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  RPMS_DENTAL = "https://terminology.lakeraven.com/CodeSystem/rpms-dental-ada"
  PCC_EXAM = "https://terminology.lakeraven.com/CodeSystem/pcc-exam"
  CPT = "http://www.ama-assn.org/go/cpt"
  ICD10 = "http://hl7.org/fhir/sid/icd-10-cm"

  ACCESS = "Dental Access"
  SEALANTS = "Dental Sealants"
  FLUORIDE = "Topical Fluoride"
  DENTAL_LABELS = [ ACCESS, SEALANTS, FLUORIDE ].freeze
  DENTAL_IDS = %w[crs-v26-dental-access crs-v26-dental-sealants crs-v26-topical-fluoride].freeze

  # 2015-06-01 -> 2025-01-01 is 3502 days; 3502*4/1461 = 9 (CRS age 9 at
  # period start; 10 at period end). Inside every dental denominator.
  AGE_9 = Date.new(2015, 6, 1)

  # -- Terminology and API -----------------------------------------------------

  def test_terminology_names_the_rpms_dental_and_pcc_exam_systems
    assert_equal RPMS_DENTAL, T::RPMS_DENTAL_SYSTEM
    assert_equal PCC_EXAM, T::PCC_EXAM_SYSTEM
  end

  def test_dental_measure_classes_have_ids_and_are_higher_is_better
    {
      Rook::Crs::Measures::DentalAccess => "crs-v26-dental-access",
      Rook::Crs::Measures::DentalSealants => "crs-v26-dental-sealants",
      Rook::Crs::Measures::TopicalFluoride => "crs-v26-topical-fluoride"
    }.each do |klass, id|
      measure = klass.new
      assert_kind_of Rook::MeasureDefinition, measure
      assert_equal id, measure.id
      assert_equal :increase, measure.improvement_notation
    end
  end

  def test_dental_measures_constant_names_the_three_labels_in_order
    measures = Rook::Crs::NationalGpraReport::DENTAL_MEASURES
    assert_equal DENTAL_LABELS, measures.keys
    assert_equal DENTAL_IDS, measures.values.map { |build| build.call.id }
  end

  def test_dental_results_are_one_measure_result_per_dental_measure_in_label_order
    report = report_for(patient("dr-1", AGE_9), dental("dr-1", "0000", Date.new(2025, 6, 10)))
    results = report.dental_results
    assert_equal DENTAL_IDS, results.map { |r| r.measure.id }
    results.each { |r| assert_kind_of Rook::MeasureResult, r }
  end

  def test_results_and_memberships_stay_the_trio_without_dental
    report = report_for(patient("dr-2", AGE_9), dental("dr-2", "0000", Date.new(2025, 6, 10)))
    refute_empty report.results
    report.results.map { |r| r.measure.id }.each do |id|
      refute_includes DENTAL_IDS, id, "dental must not enter #results until twin parity (rook#150)"
    end
    DENTAL_LABELS.each do |label|
      refute_includes report.memberships.keys, label, "dental must not enter #memberships (rook#150)"
      refute_includes Rook::Crs::NationalGpraReport::MEASURES.keys, label
    end
  end

  # -- Access to Dental Services (§2.2.1; DENTSRVD^BGP0D211) -------------------

  def test_access_arm_one_v_dental_0000_and_0190_count
    %w[0000 0190].each do |code|
      report = report_for(patient("acc", AGE_9), dental("acc", code, Date.new(2025, 6, 10)))
      assert report.in_denominator?("acc", ACCESS)
      assert report.in_numerator?("acc", ACCESS), "V DENTAL #{code} must count toward access"
    end
  end

  def test_access_arm_two_cpt_dental_visit_code_counts
    report = report_for(patient("acc-cpt", AGE_9), cpt("acc-cpt", "D0120", Date.new(2025, 3, 3)))
    assert report.in_numerator?("acc-cpt", ACCESS)
  end

  def test_access_arm_two_cpt_gap_code_d9960_does_not_count
    # [BGP DENTAL VISIT CPT CODES] runs D0415–D9952 then D9970–D9974: D9960 is in the gap.
    report = report_for(patient("acc-gap", AGE_9), cpt("acc-gap", "D9960", Date.new(2025, 3, 3)))
    assert report.in_denominator?("acc-gap", ACCESS)
    refute report.in_numerator?("acc-gap", ACCESS)
  end

  def test_access_d_code_under_rpms_dental_system_is_not_a_cpt
    # CPT D0110 counts (arm 2); the same code as V DENTAL is neither 0000/0190
    # nor in the DVADA D-ranges (D0120–D0389 ...), so it does not count.
    cpt_report = report_for(patient("acc-d-cpt", AGE_9), cpt("acc-d-cpt", "D0110", Date.new(2025, 3, 3)))
    assert cpt_report.in_numerator?("acc-d-cpt", ACCESS)

    # The V DENTAL D0110 sits on a same-date AMB visit, so it fails for the
    # DVADA D-range (D0120–D0389), not for a missing visit link.
    dental_report = report_for(patient("acc-d-ada", AGE_9),
                               dental("acc-d-ada", "D0110", Date.new(2025, 6, 1), encounter: "Encounter/enc-acc-d-ada"))
    refute dental_report.in_numerator?("acc-d-ada", ACCESS)
  end

  def test_access_arm_three_pcc_exam_30_counts
    report = report_for(patient("acc-exam", AGE_9), exam30("acc-exam", Date.new(2025, 8, 8)))
    assert report.in_numerator?("acc-exam", ACCESS)
  end

  def test_access_arm_four_dental_visit_povs_count
    %w[Z01.20 Z29.3].each do |code|
      report = report_for(patient("acc-pov", AGE_9), pov("acc-pov", code, Date.new(2025, 9, 9)))
      assert report.in_numerator?("acc-pov", ACCESS), "POV #{code} must count toward access"
    end
  end

  def test_access_arm_five_dvada_code_on_an_ambulatory_visit_counts
    report = report_for(patient("acc-5", AGE_9),
                        dental("acc-5", "D2391", Date.new(2025, 6, 1), encounter: "Encounter/enc-acc-5"))
    assert report.in_numerator?("acc-5", ACCESS)
  end

  def test_access_arm_five_fails_closed_without_an_encounter_reference
    report = report_for(patient("acc-5n", AGE_9), dental("acc-5n", "D2391", Date.new(2025, 6, 1)))
    refute report.in_numerator?("acc-5n", ACCESS)
  end

  def test_access_arm_five_fails_closed_on_an_unresolvable_encounter_reference
    report = report_for(patient("acc-5u", AGE_9),
                        dental("acc-5u", "D2391", Date.new(2025, 6, 1), encounter: "Encounter/no-such-visit"))
    refute report.in_numerator?("acc-5u", ACCESS)
  end

  def test_access_arm_five_fails_closed_on_a_non_qualifying_encounter_class
    home = encounter("acc-5h", "enc-acc-5h-home", Date.new(2025, 6, 2), klass: "HH")
    report = report_for(patient("acc-5h", AGE_9), home,
                        dental("acc-5h", "D2391", Date.new(2025, 6, 2), encounter: "Encounter/enc-acc-5h-home"))
    refute report.in_numerator?("acc-5h", ACCESS)
  end

  def test_access_arm_five_fails_closed_on_another_patients_encounter
    report = report_for(patient("acc-5o", AGE_9), patient("acc-5p", AGE_9),
                        dental("acc-5o", "D2391", Date.new(2025, 6, 1), encounter: "Encounter/enc-acc-5p"))
    refute report.in_numerator?("acc-5o", ACCESS)
  end

  def test_access_arm_five_numeric_ranges
    { "0110" => true, "0472" => false, "0007" => false }.each do |code, counts|
      report = report_for(patient("acc-num", AGE_9),
                          dental("acc-num", code, Date.new(2025, 6, 1), encounter: "Encounter/enc-acc-num"))
      assert_equal counts, report.in_numerator?("acc-num", ACCESS),
                   "V DENTAL #{code} on an ambulatory visit: expected #{counts ? 'counted' : 'not counted'}"
    end
  end

  def test_access_visit_before_the_period_does_not_count
    report = report_for(patient("acc-old", AGE_9), dental("acc-old", "0000", Date.new(2024, 12, 31)))
    assert report.in_denominator?("acc-old", ACCESS)
    refute report.in_numerator?("acc-old", ACCESS)
  end

  def test_access_has_no_age_limit
    # 1944-06-01 -> 2025-01-01 is 29434 days; 29434*4/1461 = 80.
    report = report_for(patient("acc-80", Date.new(1944, 6, 1)), dental("acc-80", "0190", Date.new(2025, 2, 2)))
    assert report.in_denominator?("acc-80", ACCESS)
    assert report.in_numerator?("acc-80", ACCESS)
    refute report.in_denominator?("acc-80", SEALANTS)
    refute report.in_denominator?("acc-80", FLUORIDE)
  end

  def test_non_user_population_patient_is_in_no_dental_denominator
    report = report_for(patient("acc-02", AGE_9, beneficiary: "02"), dental("acc-02", "0000", Date.new(2025, 6, 10)))
    DENTAL_LABELS.each do |label|
      refute report.in_denominator?("acc-02", label), "beneficiary 02 must not be in #{label}"
      refute report.in_numerator?("acc-02", label)
    end
  end

  # -- Dental Sealants (§2.2.2; I10^BGP0D3, SEAL^BGP0D3A) ----------------------

  def test_sealants_denominator_is_crs_age_two_through_fifteen_at_period_start
    report = report_for(
      # 2023-01-02 -> 2025-01-01 is 730 days; 730*4/1461 = 1 (2 at period end). Out.
      patient("seal-1", Date.new(2023, 1, 2)),
      # 2023-01-01 -> 2025-01-01 is 731 days; 731*4/1461 = 2. In.
      patient("seal-2", Date.new(2023, 1, 1)),
      # 2009-01-02 -> 2025-01-01 is 5843 days; 5843*4/1461 = 15. In.
      patient("seal-15", Date.new(2009, 1, 2)),
      # 2009-01-01 -> 2025-01-01 is 5844 days; 5844*4/1461 = 16. Out.
      patient("seal-16", Date.new(2009, 1, 1))
    )
    refute report.in_denominator?("seal-1", SEALANTS)
    assert report.in_denominator?("seal-2", SEALANTS)
    assert report.in_denominator?("seal-15", SEALANTS)
    refute report.in_denominator?("seal-16", SEALANTS)
  end

  def test_sealants_age_is_taken_at_period_start_not_period_end
    # 2009-06-01 -> 2025-01-01 is 5693 days; *4/1461 = 15 at period start.
    # 2009-06-01 -> 2025-12-31 is 6057 days; *4/1461 = 16 at period end. IN.
    report = report_for(patient("seal-15-16", Date.new(2009, 6, 1)))
    assert report.in_denominator?("seal-15-16", SEALANTS)
  end

  def test_sealants_codes_in_the_period_count
    [
      dental("seal-x", "D1351", Date.new(2025, 4, 4)),
      cpt("seal-x", "D1352", Date.new(2025, 4, 4)),
      dental("seal-x", "1353", Date.new(2025, 4, 4))
    ].each do |evidence|
      report = report_for(patient("seal-x", AGE_9), evidence)
      code = evidence.dig("code", "coding", 0, "code")
      assert report.in_numerator?("seal-x", SEALANTS), "#{code} must count as an intact sealant"
    end
  end

  def test_sealants_tracking_code_0007_three_years_back_counts
    report = report_for(patient("seal-7", AGE_9), dental("seal-7", "0007", Date.new(2023, 4, 1)))
    assert report.in_numerator?("seal-7", SEALANTS)
  end

  def test_sealants_tracking_code_0007_window_edges
    # $$FMADD^XLFDT(BGPEDATE,-1096): 2025-12-31 - 1096 days = 2022-12-31.
    assert_equal Date.new(2022, 12, 31), PERIOD.last - 1096
    { Date.new(2022, 12, 31) => true, Date.new(2022, 12, 30) => false, Date.new(2026, 1, 1) => false }
      .each do |date, counts|
        report = report_for(patient("seal-edge", AGE_9), dental("seal-edge", "0007", date))
        assert_equal counts, report.in_numerator?("seal-edge", SEALANTS),
                     "0007 dated #{date}: expected #{counts ? 'counted' : 'not counted'}"
      end
  end

  def test_sealant_code_before_the_period_does_not_count
    report = report_for(patient("seal-old", AGE_9), dental("seal-old", "D1351", Date.new(2024, 12, 31)))
    refute report.in_numerator?("seal-old", SEALANTS)
  end

  # -- Topical Fluoride (§2.2.3; I11^BGP0D3, TF^BGP0D3A) -----------------------

  def test_fluoride_denominator_is_crs_age_one_through_fifteen_at_period_start
    report = report_for(
      # 2024-06-01 -> 2025-01-01 is 214 days; 214*4/1461 = 0 (1 at period end). Out.
      patient("tf-0", Date.new(2024, 6, 1)),
      # 2024-01-01 -> 2025-01-01 is 366 days; 366*4/1461 = 1. In.
      patient("tf-1", Date.new(2024, 1, 1)),
      # 2009-01-02 -> 2025-01-01 is 5843 days; 5843*4/1461 = 15. In.
      patient("tf-15", Date.new(2009, 1, 2)),
      # 2008-06-01 -> 2025-01-01 is 6058 days; 6058*4/1461 = 16. Out.
      patient("tf-16", Date.new(2008, 6, 1))
    )
    refute report.in_denominator?("tf-0", FLUORIDE)
    assert report.in_denominator?("tf-1", FLUORIDE)
    assert report.in_denominator?("tf-15", FLUORIDE)
    refute report.in_denominator?("tf-16", FLUORIDE)
  end

  def test_fluoride_codes_in_the_period_count
    [
      dental("tf-x", "D1206", Date.new(2025, 5, 5)),
      dental("tf-x", "1201", Date.new(2025, 5, 5)),
      cpt("tf-x", "99188", Date.new(2025, 5, 5)),
      cpt("tf-x", "0792T", Date.new(2025, 5, 5)),
      pov("tf-x", "Z29.3", Date.new(2025, 5, 5))
    ].each do |evidence|
      report = report_for(patient("tf-x", AGE_9), evidence)
      code = evidence.dig("code", "coding", 0, "code")
      assert report.in_numerator?("tf-x", FLUORIDE), "#{code} must count as a topical fluoride application"
    end
  end

  def test_fluoride_v_dental_1354_alone_does_not_count
    # TF^BGP0D3A hard-codes 1354 but looks it up by the wrong record number;
    # the worker fails closed.
    report = report_for(patient("tf-1354", AGE_9), dental("tf-1354", "1354", Date.new(2025, 5, 5)))
    assert report.in_denominator?("tf-1354", FLUORIDE)
    refute report.in_numerator?("tf-1354", FLUORIDE)
  end

  def test_fluoride_application_before_the_period_does_not_count
    report = report_for(patient("tf-old", AGE_9), dental("tf-old", "D1206", Date.new(2024, 12, 31)))
    refute report.in_numerator?("tf-old", FLUORIDE)
  end

  # -- Undetermined dental records ---------------------------------------------

  def test_undated_fluoride_application_is_undetermined_not_absent
    report = report_for(patient("und-tf", AGE_9), dental("und-tf", "D1206", nil))
    assert report.in_denominator?("und-tf", FLUORIDE)
    refute report.in_numerator?("und-tf", FLUORIDE)
    assert_equal 1, report.undetermined_dental_records
  end

  def test_undated_dental_cpt_is_undetermined
    report = report_for(patient("und-cpt", AGE_9), cpt("und-cpt", "D0120", nil))
    refute report.in_numerator?("und-cpt", ACCESS)
    assert_equal 1, report.undetermined_dental_records
  end

  def test_undated_exam_30_is_undetermined
    report = report_for(patient("und-exam", AGE_9), exam30("und-exam", nil))
    refute report.in_numerator?("und-exam", ACCESS)
    assert_equal 1, report.undetermined_dental_records
  end

  def test_undated_dental_pov_is_undetermined
    report = report_for(patient("und-pov", AGE_9), pov("und-pov", "Z29.3", nil))
    refute report.in_numerator?("und-pov", FLUORIDE)
    assert_equal 1, report.undetermined_dental_records
  end

  def test_undated_non_dental_cpt_is_not_counted
    report = report_for(patient("und-g", AGE_9), cpt("und-g", "G0444", nil))
    assert_equal 0, report.undetermined_dental_records
  end

  def test_clean_patient_has_no_undetermined_dental_records
    report = report_for(patient("clean", AGE_9), dental("clean", "D1206", Date.new(2025, 5, 5)))
    assert_equal 0, report.undetermined_dental_records
  end

  # == Amendment 1 (gate round 1) ==============================================
  #
  # A. New fail-closed rules.

  # -- A1. Status ---------------------------------------------------------------

  def test_procedures_that_are_not_completed_are_not_evidence
    [
      [ dental("st", "D1206", Date.new(2025, 5, 5), status: "not-done"), FLUORIDE, "V DENTAL D1206 not-done" ],
      [ dental("st", "0000", Date.new(2025, 5, 5), status: "entered-in-error"), ACCESS, "V DENTAL 0000 entered-in-error" ],
      [ cpt("st", "D1351", Date.new(2025, 5, 5), status: "not-done"), SEALANTS, "CPT D1351 not-done" ],
      [ cpt("st", "D0120", Date.new(2025, 5, 5), status: OMIT), ACCESS, "CPT D0120 with no status" ]
    ].each do |evidence, label, what|
      report = report_for(patient("st", AGE_9), evidence)
      assert report.in_denominator?("st", label), what
      assert_counts false, report, "st", label, what
    end
  end

  def test_exam_30_counts_only_when_final_amended_or_corrected
    { "entered-in-error" => false, "preliminary" => false, "amended" => true,
      "corrected" => true, "final" => true }.each do |status, counts|
      report = report_for(patient("st-exam", AGE_9), exam30("st-exam", Date.new(2025, 8, 8), status: status))
      assert_counts counts, report, "st-exam", ACCESS, "exam 30 status #{status}"
    end
  end

  def test_pov_entered_in_error_or_refuted_is_not_evidence
    %w[entered-in-error refuted].each do |verification|
      report = report_for(patient("st-pov", AGE_9),
                          pov("st-pov", "Z29.3", Date.new(2025, 5, 5), verification: verification))
      assert_counts false, report, "st-pov", FLUORIDE, "Z29.3 POV #{verification}"
      assert_counts false, report, "st-pov", ACCESS, "Z29.3 POV #{verification}"
    end
    confirmed = report_for(patient("st-pov", AGE_9),
                           pov("st-pov", "Z29.3", Date.new(2025, 5, 5), verification: "confirmed"))
    assert_counts true, confirmed, "st-pov", FLUORIDE, "Z29.3 POV confirmed"
  end

  def test_records_rejected_by_status_are_not_undetermined_when_undated
    report = report_for(patient("st-und", AGE_9), dental("st-und", "D1206", nil, status: "not-done"))
    assert_equal 0, report.undetermined_dental_records
  end

  # -- A2. DVADA arm encounter: an Encounter reference, same date ---------------

  def test_dvada_reference_must_name_an_encounter
    report = report_for(patient("a5-cond", AGE_9),
                        dental("a5-cond", "D2391", Date.new(2025, 6, 1), encounter: "Condition/enc-a5-cond"))
    assert_counts false, report, "a5-cond", ACCESS, "D2391 referencing Condition/<encounter id>"
  end

  def test_dvada_reference_forms_that_name_an_encounter_count
    [ "Encounter/enc-a5-url", "https://x.example/fhir/Encounter/enc-a5-url",
      "Encounter/enc-a5-url/_history/2" ].each do |reference|
      report = report_for(patient("a5-url", AGE_9),
                          dental("a5-url", "D2391", Date.new(2025, 6, 1), encounter: reference))
      assert_counts true, report, "a5-url", ACCESS, "D2391 referencing #{reference}"
    end
  end

  def test_dvada_encounter_date_must_equal_the_procedure_date
    old_visit = encounter("a5-date", "enc-a5-2019", Date.new(2019, 1, 1))
    report = report_for(patient("a5-date", AGE_9), old_visit,
                        dental("a5-date", "D2391", Date.new(2025, 3, 3), encounter: "Encounter/enc-a5-2019"))
    assert_counts false, report, "a5-date", ACCESS, "D2391 2025-03-03 on a 2019-01-01 visit"

    same_day = encounter("a5-same", "enc-a5-same-day", Date.new(2025, 3, 3))
    report = report_for(patient("a5-same", AGE_9), same_day,
                        dental("a5-same", "D2391", Date.new(2025, 3, 3), encounter: "Encounter/enc-a5-same-day"))
    assert_counts true, report, "a5-same", ACCESS, "D2391 2025-03-03 on a 2025-03-03 visit"
  end

  def test_dvada_numeric_code_without_an_encounter_reference_does_not_count
    report = report_for(patient("a5-0415", AGE_9), dental("a5-0415", "0415", Date.new(2025, 6, 1)))
    assert_counts false, report, "a5-0415", ACCESS, "V DENTAL 0415 with no encounter"
  end

  def test_dvada_counts_on_every_qualifying_encounter_class
    %w[SS OBSENC IMP VR].each do |klass|
      visit = encounter("a5-class", "enc-a5-#{klass}", Date.new(2025, 7, 7), klass: klass)
      report = report_for(patient("a5-class", AGE_9), visit,
                          dental("a5-class", "D2391", Date.new(2025, 7, 7), encounter: "Encounter/enc-a5-#{klass}"))
      assert_counts true, report, "a5-class", ACCESS, "D2391 on a #{klass} visit"
    end
  end

  # -- A3. Codes must be Strings -------------------------------------------------

  def test_integer_code_is_not_evidence_nor_undetermined
    report = report_for(patient("int", AGE_9), dental("int", 1206, Date.new(2025, 5, 5)))
    assert_counts false, report, "int", FLUORIDE, "V DENTAL Integer 1206"

    undated = report_for(patient("int-u", AGE_9), dental("int-u", 1206, nil))
    assert_equal 0, undated.undetermined_dental_records
  end

  # -- A4. A POV the engine cannot date is undetermined --------------------------

  def test_pov_with_empty_recorded_date_and_an_onset_is_undetermined
    condition = pov("pov-empty", "Z29.3", nil)
    condition["recordedDate"] = ""
    condition["onsetDateTime"] = "2025-05-05"
    report = report_for(patient("pov-empty", AGE_9), condition)
    assert_counts false, report, "pov-empty", FLUORIDE, "Z29.3 with recordedDate \"\""
    assert_counts false, report, "pov-empty", ACCESS, "Z29.3 with recordedDate \"\""
    assert_equal 1, report.undetermined_dental_records
  end

  # B. Strengthening.

  # -- Every code in every set, on its own ----------------------------------------

  def test_every_code_in_every_set_counts_on_its_own
    day = Date.new(2025, 5, 5)
    cases =
      %w[0000 0190].map { |c| [ dental("set", c, day), ACCESS, "V DENTAL #{c}" ] } +
      %w[Z01.20 Z01.21 Z13.84 Z29.3].map { |c| [ pov("set", c, day), ACCESS, "POV #{c}" ] } +
      %w[1351 1352 1353 D1351 D1352 D1353].map { |c| [ dental("set", c, day), SEALANTS, "V DENTAL #{c}" ] } +
      %w[D1351 D1352 D1353].map { |c| [ cpt("set", c, day), SEALANTS, "CPT #{c}" ] } +
      %w[1201 1203 1204 1205 1206 1208 5986 D1206 D1208 D1354 D5986]
        .map { |c| [ dental("set", c, day), FLUORIDE, "V DENTAL #{c}" ] } +
      %w[D1201 D1203 D1204 D1205 D1206 D1208 D5986 99188 0792T]
        .map { |c| [ cpt("set", c, day), FLUORIDE, "CPT #{c}" ] }
    cases.each do |evidence, label, what|
      assert_counts true, report_for(patient("set", AGE_9), evidence), "set", label, what
    end
  end

  def test_v_dental_old_fluoride_d_codes_do_not_count
    %w[D1201 D1203 D1204 D1205 1354].each do |code|
      report = report_for(patient("tf-old-d", AGE_9), dental("tf-old-d", code, Date.new(2025, 5, 5)))
      assert_counts false, report, "tf-old-d", FLUORIDE, "V DENTAL #{code}"
    end
  end

  # -- Range boundaries -------------------------------------------------------------

  def test_dental_visit_cpt_range_boundaries
    {
      "D0109" => false, "D0110" => true, "D0390" => true, "D0391" => false,
      "D0414" => false, "D0415" => true, "D9952" => true, "D9953" => false,
      "D9969" => false, "D9970" => true, "D9974" => true, "D9975" => false,
      "D9994" => false, "D9995" => true, "D9996" => true, "D9997" => false,
      "D9998" => false, "D9999" => true
    }.each do |code, counts|
      report = report_for(patient("cpt-b", AGE_9), cpt("cpt-b", code, Date.new(2025, 3, 3)))
      assert_counts counts, report, "cpt-b", ACCESS, "CPT #{code}"
    end
  end

  def test_dvada_range_boundaries_on_a_same_date_ambulatory_visit
    {
      "0109" => false, "0110" => true, "0390" => true, "0391" => false,
      "0414" => false, "0415" => true, "0471" => true, "0472" => false,
      "0600" => false, "0601" => true, "0603" => true, "0604" => false,
      "0998" => false, "0999" => true, "9974" => true, "9975" => false,
      "9995" => true, "9996" => true, "9999" => true, "9997" => false,
      "D0119" => false, "D0120" => true, "D0389" => true, "D0390" => false,
      "D0414" => false, "D0415" => true, "D0470" => true, "D0471" => false,
      "D0700" => false, "D0701" => true, "D0804" => true, "D0805" => false,
      "D0998" => false, "D0999" => true, "D9974" => true, "D9975" => false,
      "D9995" => true, "D9996" => true, "D9999" => true, "D9997" => false
    }.each do |code, counts|
      report = report_for(patient("dv-b", AGE_9),
                          dental("dv-b", code, Date.new(2025, 6, 1), encounter: "Encounter/enc-dv-b"))
      assert_counts counts, report, "dv-b", ACCESS, "V DENTAL #{code} on a same-date AMB visit"
    end
  end

  def test_malformed_codes_do_not_count
    %w[D12 D01200 d0120 0120A].each do |code|
      as_cpt = report_for(patient("bad", AGE_9), cpt("bad", code, Date.new(2025, 6, 1)))
      assert_counts false, as_cpt, "bad", ACCESS, "CPT #{code.inspect}"
      as_dental = report_for(patient("bad", AGE_9),
                             dental("bad", code, Date.new(2025, 6, 1), encounter: "Encounter/enc-bad"))
      assert_counts false, as_dental, "bad", ACCESS, "V DENTAL #{code.inspect}"
    end
  end

  # -- System crossing ------------------------------------------------------------

  def test_codes_under_the_wrong_system_do_not_count
    day = Date.new(2025, 5, 5)
    [
      [ cpt("sys", "0007", day), SEALANTS, "CPT 0007" ],
      [ exam30("sys", day, system: T::BH_EXAM_SYSTEM), ACCESS, "exam 30 under bh-exam" ],
      [ pov("sys", "Z29.3", day, system: "http://snomed.info/sct"), FLUORIDE, "Z29.3 under SNOMED" ],
      [ pov("sys", "Z29.3", day, system: "http://snomed.info/sct"), ACCESS, "Z29.3 under SNOMED" ],
      [ cpt("sys", "1206", day), FLUORIDE, "CPT 1206" ],
      [ dental("sys", "99188", day), FLUORIDE, "V DENTAL 99188" ]
    ].each do |evidence, label, what|
      assert_counts false, report_for(patient("sys", AGE_9), evidence), "sys", label, what
    end
  end

  # -- Dates after the period -----------------------------------------------------

  def test_records_dated_after_the_period_do_not_count
    after = Date.new(2026, 1, 1)
    [
      [ dental("late", "0000", after), ACCESS ],
      [ dental("late", "D1351", after), SEALANTS ],
      [ dental("late", "D1206", after), FLUORIDE ]
    ].each do |evidence, label|
      report = report_for(patient("late", AGE_9), evidence)
      assert_counts false, report, "late", label, "#{evidence.dig('code', 'coding', 0, 'code')} dated 2026-01-01"
    end
  end

  # -- Undetermined CPT ----------------------------------------------------------------

  def test_undated_sealant_and_fluoride_cpts_are_undetermined
    %w[D1351 99188].each do |code|
      report = report_for(patient("und-c", AGE_9), cpt("und-c", code, nil))
      assert_equal 1, report.undetermined_dental_records, "undated CPT #{code}"
    end
  end

  # -- 1,096 days, not three calendar years ------------------------------------------

  def test_tracking_window_is_1096_days_not_three_calendar_years
    period = Date.new(2027, 1, 1)..Date.new(2027, 12, 31)
    assert_equal Date.new(2024, 12, 30), period.last - 1096
    # 2017-06-01 -> 2027-01-01 is 3502 days; 3502*4/1461 = 9 (CRS age 9).
    dob = Date.new(2017, 6, 1)
    { Date.new(2024, 12, 30) => true, Date.new(2024, 12, 29) => false }.each do |date, counts|
      report = report_for(patient("win", dob), dental("win", "0007", date), period: period)
      assert report.in_denominator?("win", SEALANTS)
      assert_counts counts, report, "win", SEALANTS, "0007 dated #{date} (2027 period)"
    end
  end

  # -- CRS age, not calendar age ----------------------------------------------------

  def test_crs_age_not_calendar_age_for_fluoride
    period = Date.new(2026, 1, 1)..Date.new(2026, 12, 31)
    report = report_for(
      # 2025-01-01 -> 2026-01-01 is 365 days; 365*4/1461 = 0 (calendar age 1). Out.
      patient("crs-0", Date.new(2025, 1, 1)),
      # 2024-12-31 -> 2026-01-01 is 366 days; 366*4/1461 = 1. In.
      patient("crs-1", Date.new(2024, 12, 31)),
      period: period
    )
    refute report.in_denominator?("crs-0", FLUORIDE)
    assert report.in_denominator?("crs-1", FLUORIDE)
  end

  # -- Held-out patients ---------------------------------------------------------------

  def test_held_out_patient_is_in_no_dental_population
    report = report_for(
      patient("held", AGE_9, held_out: true), dental("held", "D1206", Date.new(2025, 5, 5)),
      patient("kept", AGE_9), dental("kept", "D1206", Date.new(2025, 5, 5))
    )
    DENTAL_LABELS.each do |label|
      refute report.in_denominator?("held", label), "held-out patient in the #{label} denominator"
      refute report.in_numerator?("held", label), "held-out patient in the #{label} numerator"
    end
    report.dental_results.each do |result|
      assert_equal 1, result.denominator, "#{result.measure.id} denominator"
      refute_includes result.care_gaps.map { |gap| gap.patient.id }, "held"
    end
    fluoride = report.dental_results.find { |r| r.measure.id == "crs-v26-topical-fluoride" }
    assert_equal 1, fluoride.numerator
  end

  # == Amendment 2 (gate round 2) ==============================================
  #
  # A. New rules.

  # -- A1. The undated count never reads a non-dental record ----------------------

  def test_undetermined_count_ignores_non_dental_records_with_partial_or_bad_dates
    %w[2019-03 2025-13-45].each do |bad|
      knee = cpt("knee", "27447", nil)
      knee["performedDateTime"] = bad
      report = report_for(patient("knee", AGE_9), knee)
      count = begin
        report.undetermined_dental_records
      rescue ArgumentError => e
        flunk "a non-dental CPT 27447 with performedDateTime #{bad.inspect} must not be read: #{e.message}"
      end
      assert_equal 0, count, "CPT 27447 with performedDateTime #{bad.inspect}"
    end
  end

  def test_dental_record_with_a_partial_date_still_raises
    fluoride = dental("bad-date", "D1206", nil)
    fluoride["performedDateTime"] = "2019-03"
    report = report_for(patient("bad-date", AGE_9), fluoride)
    assert_raises(ArgumentError) { report.undetermined_dental_records }
  end

  # -- A2. Care-gap text for undated evidence ------------------------------------------

  ABSENCE_TEXT = {
    ACCESS => "No documented dental visit in the measurement period",
    SEALANTS => "No intact dental sealant documented",
    FLUORIDE => "No topical fluoride application in the measurement period"
  }.freeze

  MEASURE_CLASSES = {
    ACCESS => Rook::Crs::Measures::DentalAccess,
    SEALANTS => Rook::Crs::Measures::DentalSealants,
    FLUORIDE => Rook::Crs::Measures::TopicalFluoride
  }.freeze

  def test_gap_reason_names_an_undated_dental_record_instead_of_absence
    { ACCESS => "0000", SEALANTS => "D1351", FLUORIDE => "D1206" }.each do |label, code|
      report = report_for(patient("gap-und", AGE_9), dental("gap-und", code, nil))
      assert report.in_denominator?("gap-und", label), "#{label} denominator"
      refute report.in_numerator?("gap-und", label), "#{label} numerator"
      record = report.patient_records.find { |r| r.id == "gap-und" }
      reason = MEASURE_CLASSES.fetch(label).new.gap_reason(record, PERIOD)
      assert_includes reason, "no date", "#{label} gap reason for an undated V DENTAL #{code}: #{reason.inspect}"
      refute_equal ABSENCE_TEXT.fetch(label), reason, "#{label} gap reason must not claim absence"
      refute reason.start_with?("No topical fluoride"), reason if label == FLUORIDE

      result = report.dental_results.find { |r| r.measure.class == MEASURE_CLASSES.fetch(label) }
      gap = result.care_gaps.find { |g| g.patient.id == "gap-und" }
      refute_nil gap, "#{label} care gap for gap-und"
      assert_includes gap.reason, "no date"
    end
  end

  def test_gap_reason_keeps_absence_text_without_any_dental_record
    report = report_for(patient("gap-none", AGE_9))
    record = report.patient_records.find { |r| r.id == "gap-none" }
    MEASURE_CLASSES.each do |label, klass|
      assert_equal ABSENCE_TEXT.fetch(label), klass.new.gap_reason(record, PERIOD), "#{label} absence text"
    end
  end

  # -- A3. Dental POVs are dated by recordedDate only ------------------------------

  def test_onset_only_dental_pov_is_undetermined_not_evidence
    condition = pov("pov-onset", "Z29.3", nil)
    condition["onsetDateTime"] = "2025-05-05"
    report = report_for(patient("pov-onset", AGE_9), condition)
    assert_counts false, report, "pov-onset", FLUORIDE, "Z29.3 with only onsetDateTime"
    assert_counts false, report, "pov-onset", ACCESS, "Z29.3 with only onsetDateTime"
    assert_equal 1, report.undetermined_dental_records
  end

  # -- A4. The DVADA visit must have happened ---------------------------------------

  def test_dvada_visit_must_be_finished
    { "planned" => false, "in-progress" => false, "arrived" => false, "finished" => true }.each do |status, counts|
      visit = encounter("a5-st", "enc-a5-st-visit", Date.new(2025, 7, 7), status: status)
      report = report_for(patient("a5-st", AGE_9), visit,
                          dental("a5-st", "D2391", Date.new(2025, 7, 7), encounter: "Encounter/enc-a5-st-visit"))
      assert_counts counts, report, "a5-st", ACCESS, "D2391 on a same-date AMB visit with status #{status}"
    end
  end

  # B. Strengthening.

  def test_cross_measure_negatives
    day = Date.new(2025, 5, 5)
    [
      [ dental("x", "0000", day), [ SEALANTS, FLUORIDE ] ],
      [ cpt("x", "D0120", day), [ SEALANTS, FLUORIDE ] ],
      [ pov("x", "Z01.20", day), [ FLUORIDE, SEALANTS ] ],
      [ dental("x", "D1206", day), [ SEALANTS ] ],
      [ dental("x", "D1351", day), [ FLUORIDE ] ],
      [ cpt("x", "99188", day), [ SEALANTS ] ],
      [ dental("x", "0007", day), [ ACCESS, FLUORIDE ] ]
    ].each do |evidence, labels|
      report = report_for(patient("x", AGE_9), evidence)
      what = "only #{evidence['resourceType']} #{evidence.dig('code', 'coding', 0, 'code')}"
      labels.each { |label| assert_counts false, report, "x", label, what }
    end
  end

  def test_crs_age_not_calendar_age_for_sealants
    period = Date.new(2027, 1, 1)..Date.new(2027, 12, 31)
    # 2025-01-01 -> 2027-01-01 is 730 days; 730*4/1461 = 1 (calendar age 2). Out.
    # Visit on 2027-06-01 keeps the patient in the User Population.
    report = report_for(patient("seal-crs", Date.new(2025, 1, 1)),
                        encounter("seal-crs", "enc-seal-crs-2027", Date.new(2027, 6, 1)), period: period)
    assert report.in_denominator?("seal-crs", ACCESS)
    refute report.in_denominator?("seal-crs", SEALANTS)
  end

  def test_problem_list_z29_3_is_not_dental_evidence
    problem = pov("pl", "Z29.3", Date.new(2025, 5, 5))
    problem["category"] = [ { "coding" => [ { "code" => "problem-list-item" } ] } ]
    problem["clinicalStatus"] = { "coding" => [ { "code" => "active" } ] }
    report = report_for(patient("pl", AGE_9), problem)
    assert_counts false, report, "pl", FLUORIDE, "problem-list Z29.3"
    assert_counts false, report, "pl", ACCESS, "problem-list Z29.3"
  end

  def test_undetermined_count_includes_held_out_patients
    report = report_for(patient("held-und", AGE_9, held_out: true), dental("held-und", "D1206", nil))
    assert_includes report.undetermined_patients, "held-und"
    assert_equal 1, report.undetermined_dental_records
  end

  # == Amendment 3 (gate round 3) ==============================================
  #
  # A. New rules.

  # -- A1. "Cannot determine" is per measure -----------------------------------------

  def gap_reasons_for(report, id)
    record = report.patient_records.find { |r| r.id == id }
    MEASURE_CLASSES.transform_values { |klass| klass.new.gap_reason(record, PERIOD) }
  end

  def assert_gap_reasons(report, id, cannot_determine:, absent:, case_name:)
    reasons = gap_reasons_for(report, id)
    cannot_determine.each do |label|
      refute report.in_numerator?(id, label), "#{case_name}: #{label} numerator"
      assert_includes reasons.fetch(label), "cannot determine",
                      "#{case_name}: #{label} gap must say it cannot determine, got #{reasons.fetch(label).inspect}"
    end
    absent.each do |label|
      assert_equal ABSENCE_TEXT.fetch(label), reasons.fetch(label),
                   "#{case_name}: #{label} gap must keep the absence text"
    end
  end

  def test_cannot_determine_is_per_measure_for_undated_records
    [
      [ dental("pm", "0000", nil), [ ACCESS ], [ SEALANTS, FLUORIDE ], "undated V DENTAL 0000" ],
      [ cpt("pm", "99188", nil), [ FLUORIDE ], [ ACCESS, SEALANTS ], "undated CPT 99188" ],
      [ dental("pm", "0007", nil), [ SEALANTS ], [ ACCESS, FLUORIDE ], "undated V DENTAL 0007" ]
    ].each do |evidence, cannot, absent, case_name|
      report = report_for(patient("pm", AGE_9), evidence)
      assert_gap_reasons(report, "pm", cannot_determine: cannot, absent: absent, case_name: case_name)
    end
  end

  def test_undated_code_no_measure_accepts_keeps_absence_text_everywhere
    report = report_for(patient("pm-0472", AGE_9), dental("pm-0472", "0472", nil))
    assert_gap_reasons(report, "pm-0472", cannot_determine: [], absent: DENTAL_LABELS,
                                          case_name: "undated V DENTAL 0472")
    assert_equal 1, report.undetermined_dental_records, "the undated count's definition is unchanged"
  end

  def test_dvada_code_with_a_failed_visit_link_cannot_be_determined_for_access
    report = report_for(patient("pm-link", AGE_9), dental("pm-link", "D2391", Date.new(2025, 6, 1)))
    assert_gap_reasons(report, "pm-link", cannot_determine: [ ACCESS ], absent: [ SEALANTS, FLUORIDE ],
                                          case_name: "D2391 with no encounter reference")
  end

  def test_dated_sealant_hit_with_undated_fluoride_record
    report = report_for(patient("pm-mix", AGE_9),
                        dental("pm-mix", "0007", Date.new(2024, 6, 1)),
                        dental("pm-mix", "D1206", nil))
    assert report.in_numerator?("pm-mix", SEALANTS), "0007 on 2024-06-01 is an intact sealant"
    sealants = report.dental_results.find { |r| r.measure.id == "crs-v26-dental-sealants" }
    refute_includes sealants.care_gaps.map { |g| g.patient.id }, "pm-mix", "Sealants must not be a gap"
    # Amendment 4: the undated V DENTAL D1206 is a DVADA code, so Access cannot
    # be determined either (it was locked in as absent in Amendment 3).
    assert_gap_reasons(report, "pm-mix", cannot_determine: [ FLUORIDE, ACCESS ], absent: [],
                                         case_name: "dated 0007 plus undated D1206")
  end

  # -- A2. Any refuting verificationStatus coding rejects the POV --------------------

  def test_pov_rejected_when_any_verification_coding_is_entered_in_error
    condition = pov("pov-ver", "Z29.3", Date.new(2025, 5, 5))
    condition["verificationStatus"] = {
      "coding" => [
        { "system" => "urn:example:local", "code" => "x" },
        { "system" => "http://terminology.hl7.org/CodeSystem/condition-ver-status", "code" => "entered-in-error" }
      ]
    }
    report = report_for(patient("pov-ver", AGE_9), condition)
    assert_counts false, report, "pov-ver", FLUORIDE, "Z29.3 with a second, entered-in-error verification coding"
    assert_counts false, report, "pov-ver", ACCESS, "Z29.3 with a second, entered-in-error verification coding"
  end

  # B. Strengthening.

  def test_other_procedure_statuses_are_not_evidence
    %w[in-progress preparation on-hold stopped unknown].each do |status|
      fluoride = report_for(patient("pst", AGE_9), dental("pst", "D1206", Date.new(2025, 5, 5), status: status))
      assert_counts false, fluoride, "pst", FLUORIDE, "V DENTAL D1206 #{status}"
      access = report_for(patient("pst", AGE_9), cpt("pst", "D0120", Date.new(2025, 5, 5), status: status))
      assert_counts false, access, "pst", ACCESS, "CPT D0120 #{status}"
    end
  end

  def test_dvada_visit_class_must_qualify
    [ "EMER", "FLD", "PRENC", nil ].each do |klass|
      visit = encounter("dv-cls", "enc-dv-cls-visit", Date.new(2025, 7, 7), klass: klass || "AMB")
      visit.delete("class") if klass.nil?
      report = report_for(patient("dv-cls", AGE_9), visit,
                          dental("dv-cls", "D2391", Date.new(2025, 7, 7), encounter: "Encounter/enc-dv-cls-visit"))
      assert_counts false, report, "dv-cls", ACCESS, "D2391 on a finished visit of class #{klass.inspect}"
    end
  end

  def test_dvada_visit_the_day_after_does_not_count
    visit = encounter("dv-next", "enc-dv-next-visit", Date.new(2025, 7, 8))
    report = report_for(patient("dv-next", AGE_9), visit,
                        dental("dv-next", "D2391", Date.new(2025, 7, 7), encounter: "Encounter/enc-dv-next-visit"))
    assert_counts false, report, "dv-next", ACCESS, "D2391 on 2025-07-07 linked to a 2025-07-08 visit"
  end

  def test_dvada_visit_status_triaged_or_unknown_does_not_count
    %w[triaged unknown].each do |status|
      visit = encounter("dv-tri", "enc-dv-tri-visit", Date.new(2025, 7, 7), status: status)
      report = report_for(patient("dv-tri", AGE_9), visit,
                          dental("dv-tri", "D2391", Date.new(2025, 7, 7), encounter: "Encounter/enc-dv-tri-visit"))
      assert_counts false, report, "dv-tri", ACCESS, "D2391 on a same-date AMB visit with status #{status}"
    end
  end

  def test_dvada_before_the_period_does_not_count
    visit = encounter("dv-early", "enc-dv-early-visit", Date.new(2024, 6, 1))
    report = report_for(patient("dv-early", AGE_9), visit,
                        dental("dv-early", "D2391", Date.new(2024, 6, 1), encounter: "Encounter/enc-dv-early-visit"))
    assert_counts false, report, "dv-early", ACCESS, "D2391 on 2024-06-01 (2025 period)"
  end

  def test_tracking_code_0007_inside_the_period_counts
    [ Date.new(2025, 1, 1), Date.new(2025, 6, 1), Date.new(2025, 12, 31) ].each do |date|
      report = report_for(patient("seal-in", AGE_9), dental("seal-in", "0007", date))
      assert_counts true, report, "seal-in", SEALANTS, "0007 dated #{date}"
    end
  end

  # == Amendment 4 (continue round) ============================================
  #
  # A. New rules.

  # -- A1. An undated V DENTAL code DVADA accepts cannot be determined for Access ---
  #
  # In RPMS a V DENTAL entry is dated by its visit, so an undated V DENTAL code in
  # the DVADA ranges (DVADA^BGP0D211) is not evidence of absence. Fail closed: it
  # never enters the Access numerator, but the gap says "cannot determine".

  def test_undated_dvada_only_code_cannot_be_determined_for_access
    {
      "D2391" => [ [ ACCESS ], [ SEALANTS, FLUORIDE ] ],
      "D1206" => [ [ ACCESS, FLUORIDE ], [ SEALANTS ] ],
      "2391" => [ [ ACCESS ], [ SEALANTS, FLUORIDE ] ]
    }.each do |code, (cannot, absent)|
      assert T.dvada_code?(code), "#{code} must be a DVADA code for this case to mean anything"
      report = report_for(patient("pm-dv", AGE_9), dental("pm-dv", code, nil))
      assert_gap_reasons(report, "pm-dv", cannot_determine: cannot, absent: absent,
                                          case_name: "undated V DENTAL #{code} with no encounter")
    end
  end

  def test_undated_dvada_code_linked_to_a_dated_visit_still_does_not_count
    visit = encounter("pm-dv", "enc-pm-dv-visit", Date.new(2025, 7, 7))
    report = report_for(patient("pm-dv", AGE_9), visit,
                        dental("pm-dv", "D2391", nil, encounter: "Encounter/enc-pm-dv-visit"))
    assert_counts false, report, "pm-dv", ACCESS, "undated D2391 linked to a finished 2025-07-07 AMB visit"
    assert_gap_reasons(report, "pm-dv", cannot_determine: [ ACCESS ], absent: [],
                                        case_name: "undated D2391 linked to a dated visit")
  end

  # B. Guards.

  def test_undetermined_count_ignores_undated_non_dental_observations_and_povs
    exam31 = exam30("und-x", nil, system: T::PCC_EXAM_SYSTEM)
    exam31["code"]["coding"][0]["code"] = "31"
    [
      [ exam31, "PCC exam 31" ],
      [ exam30("und-x", nil, system: T::BH_EXAM_SYSTEM), "exam 30 under the BH exam system" ],
      [ exam30("und-x", nil, status: "preliminary"), "preliminary PCC exam 30" ],
      [ pov("und-x", "E11.9", nil), "POV E11.9" ],
      [ pov("und-x", "Z29.3", nil, system: "http://snomed.info/sct"), "Z29.3 under SNOMED" ]
    ].each do |record, what|
      report = report_for(patient("und-x", AGE_9), record)
      assert_equal 0, report.undetermined_dental_records, "undated #{what} is not a dental record"
    end
    report = report_for(patient("und-x", AGE_9), exam30("und-x", nil))
    assert_equal 1, report.undetermined_dental_records, "undated final PCC exam 30 is undetermined"
  end

  def test_undetermined_count_ignores_undated_refuted_or_entered_in_error_dental_povs
    { "Z29.3" => [ ACCESS, FLUORIDE ], "Z01.20" => [ ACCESS ] }.each do |code, absent|
      %w[refuted entered-in-error].each do |verification|
        report = report_for(patient("pov-rej", AGE_9), pov("pov-rej", code, nil, verification: verification))
        case_name = "undated #{verification} POV #{code}"
        assert_equal 0, report.undetermined_dental_records, case_name
        assert_gap_reasons(report, "pov-rej", cannot_determine: [], absent: absent, case_name: case_name)
      end
    end
    report = report_for(patient("pov-rej", AGE_9), pov("pov-rej", "Z29.3", nil, verification: "confirmed"))
    assert_equal 1, report.undetermined_dental_records, "undated confirmed POV Z29.3"
  end

  def test_cpt_d1354_is_not_a_fluoride_application
    report = report_for(patient("cpt-1354", AGE_9), cpt("cpt-1354", "D1354", Date.new(2025, 5, 5)))
    assert_counts false, report, "cpt-1354", FLUORIDE, "CPT D1354 on 2025-05-05"
    assert_counts false, report, "cpt-1354", SEALANTS, "CPT D1354 on 2025-05-05"
    assert_counts true, report, "cpt-1354", ACCESS, "CPT D1354 on 2025-05-05"

    undated = report_for(patient("cpt-1354", AGE_9), cpt("cpt-1354", "D1354", nil))
    assert_gap_reasons(undated, "cpt-1354", cannot_determine: [ ACCESS ], absent: [ FLUORIDE, SEALANTS ],
                                            case_name: "undated CPT D1354")
  end

  # == Amendment 5 (continue round 2) ==========================================
  #
  # A. New rules.

  # -- A1. A dental record whose status is unknown cannot be determined -------------
  #
  # A Procedure with status "unknown" or no status, or a PCC exam 30 Observation
  # with status "unknown" or no status, is neither evidence nor proof of absence.
  # It never enters a numerator, but each measure that would accept its code gets
  # a "cannot determine" reason that names the status. The undated count is
  # unchanged (undated records only), so these dated records give 0.

  def test_unknown_or_missing_status_cannot_be_determined
    day = Date.new(2025, 6, 1)
    exam_no_status = exam30("st-unk", day)
    exam_no_status.delete("status")
    [
      [ dental("st-unk", "0000", day, status: "unknown"), [ ACCESS ], [ SEALANTS, FLUORIDE ],
        "V DENTAL 0000 status unknown" ],
      [ dental("st-unk", "0000", day, status: OMIT), [ ACCESS ], [ SEALANTS, FLUORIDE ],
        "V DENTAL 0000 with no status" ],
      [ cpt("st-unk", "99188", day, status: "unknown"), [ FLUORIDE ], [ ACCESS, SEALANTS ],
        "CPT 99188 status unknown" ],
      [ dental("st-unk", "D1351", day, status: OMIT), [ SEALANTS, ACCESS ], [ FLUORIDE ],
        "V DENTAL D1351 with no status" ],
      [ exam30("st-unk", day, status: "unknown"), [ ACCESS ], [ SEALANTS, FLUORIDE ],
        "exam 30 status unknown" ],
      [ exam_no_status, [ ACCESS ], [ SEALANTS, FLUORIDE ], "exam 30 with no status key" ]
    ].each do |evidence, cannot, absent, case_name|
      report = report_for(patient("st-unk", AGE_9), evidence)
      DENTAL_LABELS.each { |label| assert_counts false, report, "st-unk", label, case_name }
      assert_equal 0, report.undetermined_dental_records, "#{case_name}: the undated count is unchanged"
      assert_gap_reasons(report, "st-unk", cannot_determine: cannot, absent: absent, case_name: case_name)
      reasons = gap_reasons_for(report, "st-unk")
      cannot.each do |label|
        assert_includes reasons.fetch(label), "status",
                        "#{case_name}: #{label} gap must name the status, got #{reasons.fetch(label).inspect}"
      end
    end
  end

  def test_known_non_evidence_statuses_keep_the_absence_text
    day = Date.new(2025, 6, 1)
    %w[not-done entered-in-error preparation in-progress on-hold stopped].each do |status|
      report = report_for(patient("st-known", AGE_9), dental("st-known", "0000", day, status: status))
      assert_gap_reasons(report, "st-known", cannot_determine: [], absent: DENTAL_LABELS,
                                             case_name: "V DENTAL 0000 status #{status}")
    end
    %w[entered-in-error preliminary registered cancelled].each do |status|
      report = report_for(patient("st-known", AGE_9), exam30("st-known", day, status: status))
      assert_gap_reasons(report, "st-known", cannot_determine: [], absent: DENTAL_LABELS,
                                             case_name: "exam 30 status #{status}")
    end
  end

  # B. Guards.

  def test_undated_exam_30_and_dental_povs_are_per_measure_undetermined
    [
      [ exam30("und-pm", nil), [ ACCESS ], [ SEALANTS, FLUORIDE ], "undated final exam 30" ],
      [ pov("und-pm", "Z01.20", nil, verification: "confirmed"), [ ACCESS ], [ SEALANTS, FLUORIDE ],
        "undated confirmed POV Z01.20" ],
      [ pov("und-pm", "Z29.3", nil), [ ACCESS, FLUORIDE ], [ SEALANTS ], "undated POV Z29.3" ]
    ].each do |evidence, cannot, absent, case_name|
      report = report_for(patient("und-pm", AGE_9), evidence)
      assert_gap_reasons(report, "und-pm", cannot_determine: cannot, absent: absent, case_name: case_name)
    end
  end

  def test_unlinked_dvada_reason_is_only_for_codes_in_the_period
    [ Date.new(2024, 6, 1), Date.new(2026, 2, 1) ].each do |date|
      report = report_for(patient("dv-out", AGE_9), dental("dv-out", "D2391", date))
      assert_gap_reasons(report, "dv-out", cannot_determine: [], absent: DENTAL_LABELS,
                                           case_name: "unlinked V DENTAL D2391 dated #{date} (2025 period)")
    end
    report = report_for(patient("dv-out", AGE_9), dental("dv-out", "D2391", Date.new(2025, 6, 1)))
    assert_gap_reasons(report, "dv-out", cannot_determine: [ ACCESS ], absent: [ SEALANTS, FLUORIDE ],
                                         case_name: "unlinked V DENTAL D2391 dated 2025-06-01")
  end

  # == Amendment 6 (owner continue) ============================================
  #
  # A. New rules.

  # -- A1. Statuses are an allow-list; anything else cannot be determined -----------
  #
  # A dental record's status is known only when it is a String in its resource's
  # FHIR R4 value set (Procedure.status or Observation.status), matched exactly.
  # Any other value (a different case, a near miss, an empty String, a status
  # from the other resource's value set, or a non-String) is status unknown: it is
  # never evidence, and each measure that accepts its code gets the exact
  # "status is unknown" reason. The absence text stays for a recognised
  # non-evidence status only. No normalisation beyond the allow-list.

  STATUS_TEXT = {
    ACCESS => "A dental record's status is unknown; cannot determine whether a dental visit was " \
              "documented in the measurement period",
    SEALANTS => "A dental record's status is unknown; cannot determine whether an intact dental sealant " \
                "was documented in the measurement period",
    FLUORIDE => "A dental record's status is unknown; cannot determine whether a topical fluoride " \
                "application was received in the measurement period"
  }.freeze

  ACCESS_UNDATED_TEXT = "A dental record has no date; cannot determine whether a dental visit was " \
                        "documented in the measurement period"
  ACCESS_UNLINKED_TEXT = "A dental code's visit could not be confirmed; cannot determine whether a dental " \
                         "visit was documented in the measurement period"

  def assert_exact_status_reasons(report, id, status_unknown:, case_name:)
    reasons = gap_reasons_for(report, id)
    DENTAL_LABELS.each do |label|
      assert_counts false, report, id, label, case_name
      expected = status_unknown.include?(label) ? STATUS_TEXT.fetch(label) : ABSENCE_TEXT.fetch(label)
      assert_equal expected, reasons.fetch(label), "#{case_name}: #{label} gap reason"
    end
    assert_equal 0, report.undetermined_dental_records, "#{case_name}: the undated count is unchanged"
  end

  def test_unrecognised_string_statuses_cannot_be_determined
    day = Date.new(2025, 6, 1)
    # " completed", "completed " and "completed\n" (and exam 30 "final ") pin that
    # whitespace is never folded: a `status.strip` before the allow-list match fails.
    cases = %w[Completed COMPLETED complete done].push("", " completed", "completed ", "completed\n").map do |status|
      [ dental("st-unrec", "0000", day, status: status), [ ACCESS ], "V DENTAL 0000 status #{status.inspect}" ]
    end
    cases << [ cpt("st-unrec", "99188", day, status: "Completed"), [ FLUORIDE ], "CPT 99188 status \"Completed\"" ]
    %w[FINAL Final completed].push("", "final ").each do |status|
      cases << [ exam30("st-unrec", day, status: status), [ ACCESS ], "exam 30 status #{status.inspect}" ]
    end
    cases.each do |evidence, status_unknown, case_name|
      report = report_for(patient("st-unrec", AGE_9), evidence)
      assert_exact_status_reasons(report, "st-unrec", status_unknown: status_unknown, case_name: case_name)
    end
  end

  def test_a_status_from_the_other_resource_value_set_is_unrecognised
    day = Date.new(2025, 6, 1)
    [
      [ dental("st-cross", "0000", day, status: "final"), "V DENTAL 0000 (Procedure) status \"final\"" ],
      [ exam30("st-cross", day, status: "completed"), "exam 30 (Observation) status \"completed\"" ]
    ].each do |evidence, case_name|
      report = report_for(patient("st-cross", AGE_9), evidence)
      assert_exact_status_reasons(report, "st-cross", status_unknown: [ ACCESS ], case_name: case_name)
    end
  end

  # Pins that a non-String status (Integer, true, Array, Hash, Symbol) is never a
  # known status. The exact-match allow-list already rejects every non-String, so
  # this does not single out the `is_a?(String)` guard; it fails if a non-String is
  # accepted some other way, e.g. matched via `status.to_s` (the Symbol :final case).
  def test_non_string_status_cannot_be_determined
    day = Date.new(2025, 6, 1)
    cases = [ 1, true, [ "completed" ], { "code" => "completed" } ].map do |status|
      [ dental("st-nonstr", "0000", day, status: status), "V DENTAL 0000 status #{status.inspect}" ]
    end
    cases << [ exam30("st-nonstr", day, status: :final), "exam 30 status :final (Symbol)" ]
    cases.each do |evidence, case_name|
      report = report_for(patient("st-nonstr", AGE_9), evidence)
      assert_exact_status_reasons(report, "st-nonstr", status_unknown: [ ACCESS ], case_name: case_name)
    end
  end

  # -- A2. Reason precedence: undated, then status unknown, then unlinked ------------

  def precedence_records(undated:, status_unknown:)
    id = "prec"
    records = []
    if undated
      record = dental(id, "0000", nil)
      record["id"] = "proc-prec-0000-undated"
      records << record
    end
    if status_unknown
      record = dental(id, "0000", Date.new(2025, 6, 1), status: "unknown")
      record["id"] = "proc-prec-0000-unknown"
      records << record
    end
    # Dated in the period, but its encounter reference resolves to nothing, as in
    # test_access_arm_five_fails_closed_on_an_unresolvable_encounter_reference.
    records << dental(id, "D2391", Date.new(2025, 6, 1), encounter: "Encounter/no-such-visit")
    records
  end

  def test_access_reason_precedence_when_several_gaps_apply
    [
      [ true, true, ACCESS_UNDATED_TEXT, "undated + status unknown + unlinked DVADA" ],
      [ false, true, STATUS_TEXT.fetch(ACCESS), "status unknown + unlinked DVADA" ],
      [ false, false, ACCESS_UNLINKED_TEXT, "unlinked DVADA only" ]
    ].each do |undated, status_unknown, expected, case_name|
      report = report_for(patient("prec", AGE_9), precedence_records(undated: undated, status_unknown: status_unknown))
      assert report.in_denominator?("prec", ACCESS), "#{case_name}: Access denominator"
      assert_counts false, report, "prec", ACCESS, case_name
      assert_equal expected, gap_reasons_for(report, "prec").fetch(ACCESS), "#{case_name}: Access gap reason"
    end
  end

  private

  # A sentinel for "leave this key out of the resource entirely".
  OMIT = Object.new.freeze

  def report_for(*groups, period: PERIOD)
    Rook::Crs::NationalGpraReport.new(resources: groups.flatten, period: period)
  end

  # User Population: beneficiary 01, GPRA community, one AMB visit
  # (enc-<id>, 2025-06-01) inside the three-year window. +held_out+ marks that
  # visit with the site-profile undetermined extension.
  def patient(id, dob, beneficiary: "01", held_out: false)
    visit = encounter(id, "enc-#{id}", Date.new(2025, 6, 1))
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

  def encounter(patient_id, encounter_id, date, klass: "AMB", status: "finished")
    {
      "resourceType" => "Encounter", "id" => encounter_id, "status" => status,
      "class" => { "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode", "code" => klass },
      "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => "56" } ] } ],
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "period" => { "start" => date.iso8601 }
    }
  end

  def procedure(patient_id, system, code, date, encounter: nil, status: "completed")
    resource = {
      "resourceType" => "Procedure", "id" => "proc-#{patient_id}-#{code}",
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["status"] = status unless status.equal?(OMIT)
    resource["performedDateTime"] = date.iso8601 if date
    resource["encounter"] = { "reference" => encounter } if encounter
    resource
  end

  # V DENTAL: Procedure in the rpms-dental-ada system.
  def dental(patient_id, code, date, encounter: nil, status: "completed")
    procedure(patient_id, RPMS_DENTAL, code, date, encounter: encounter, status: status)
  end

  def cpt(patient_id, code, date, status: "completed")
    procedure(patient_id, CPT, code, date, status: status)
  end

  # PCC V EXAM 30 (dental exam).
  def exam30(patient_id, date, status: "final", system: PCC_EXAM)
    resource = {
      "resourceType" => "Observation", "id" => "obs-#{patient_id}-exam30", "status" => status,
      "code" => { "coding" => [ { "system" => system, "code" => "30" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["effectiveDateTime"] = date.iso8601 if date
    resource
  end

  def pov(patient_id, code, date, system: ICD10, verification: nil)
    resource = {
      "resourceType" => "Condition", "id" => "cond-#{patient_id}-#{code}",
      "category" => [ { "coding" => [ { "code" => "encounter-diagnosis" } ] } ],
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["recordedDate"] = date.iso8601 if date
    if verification
      resource["verificationStatus"] = {
        "coding" => [ { "system" => "http://terminology.hl7.org/CodeSystem/condition-ver-status",
                        "code" => verification } ]
      }
    end
    resource
  end

  def assert_counts(expected, report, id, label, what)
    assert_equal expected, report.in_numerator?(id, label),
                 "#{what}: expected #{expected ? 'in' : 'NOT in'} the #{label} numerator"
  end
end
