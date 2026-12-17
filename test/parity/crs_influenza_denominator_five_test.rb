# frozen_string_literal: true

require "test_helper"
require "date"

# CRS 26.0 influenza denominator 5 (rook#274, first slice): §2.3.1.3
# "User Population patients ages 65 years and older", and the influenza
# handling of a missing or unparseable birth date. Rules follow the CRS 26.0 M
# on the twin (BGP0D3.m, ;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18):
#
# - I12^BGP0D3 line 67: I BGPAGEB>64,BGPACTUP S BGPD7=1. BGPAGEB is the CRS
#   age at the period start (§1.2.1; PatientRecord#crs_age_on(period.start_date):
#   day count * 4 / 1461, integer), so denominator 5 is User Population with a
#   CRS age of 65 or more on the first day of the Report Period.
# - Denominator 4 (BGPAGEB>17,BGPACTUP) is already encoded; a 65+ patient is in
#   both. The numerator is FLU^BGP0D37 for every denominator.
# - Denominators 1 and 2 (Active Clinical, ACTCL^BGP0D1) are out of this slice:
#   Rook pins no ^BGPCTRL clinic lists. No test here names them.
#
# A patient whose birth date is missing or unparseable has no CRS age: Rook
# cannot place them in any influenza stratum, so they are in no influenza
# denominator or numerator and are listed by
# NationalGpraReport#influenza_undetermined_age_patients (determined User
# Population patients only).
#
# Every birthDate below is worked by hand against the period start; the comment
# beside each gives the day count and the resulting CRS age. Synthetic patients
# only.
class CrsInfluenzaDenominatorFiveTest < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  CVX = "http://hl7.org/fhir/sid/cvx"

  PEDS = "Influenza 6 months-17"
  ADULT = "Influenza 18+"
  ELDER = "Influenza 65+"
  FLU_LABELS = [ PEDS, ADULT, ELDER ].freeze
  FLU_IDS = %w[crs-v26-influenza-6mo-17 crs-v26-influenza-18-plus crs-v26-influenza-65-plus].freeze

  ABSENCE_TEXT = "No influenza vaccine, contraindication or NMI refusal documented"

  # 1960-01-01 -> 2025-01-01 is 23742 days; 23742*4/1461 = 65 (CRS age 65,
  # the 65th birthday falls on the period start).
  AGE_65_EXACT = Date.new(1960, 1, 1)
  # 1960-01-02 -> 2025-01-01 is 23741 days; 23741*4/1461 = 64 (CRS age 64).
  AGE_64_DAY_SHORT = Date.new(1960, 1, 2)
  # 1960-06-15 -> 2025-01-01 is 23576 days; CRS age 64 at the start, 65 on
  # 2025-06-15 (mid-period).
  AGE_64_TURNS_65 = Date.new(1960, 6, 15)
  # 1955-01-01 -> 2025-01-01 is 25568 days; CRS age 70.
  AGE_70 = Date.new(1955, 1, 1)
  # 1984-06-01 -> 2025-01-01 is 14824 days; CRS age 40.
  AGE_40 = Date.new(1984, 6, 1)
  # 2014-06-01 -> 2025-01-01 is 3867 days; CRS age 10.
  AGE_10 = Date.new(2014, 6, 1)

  IN_PERIOD = Date.new(2025, 10, 15)

  BAD_BIRTH_DATES = {
    "absent key" => :omit,
    "nil" => nil,
    "empty" => "",
    "impossible day" => "2025-02-30",
    "year only" => "1960"
  }.freeze

  # -- Report API ----------------------------------------------------------------

  def test_influenza_measures_constant_adds_the_65_plus_label_third
    measures = Rook::Crs::NationalGpraReport::INFLUENZA_MEASURES
    assert_equal FLU_LABELS, measures.keys
    elder = measures.fetch(ELDER).call
    assert_kind_of Rook::Crs::Measures::InfluenzaImmunization, elder
    assert_equal :elderly, elder.stratum
    assert_equal "crs-v26-influenza-65-plus", elder.id
    assert_equal "Influenza Immunization (65+)", elder.title
    assert_equal :increase, elder.improvement_notation
  end

  def test_elderly_stratum_builds_directly
    measure = Rook::Crs::Measures::InfluenzaImmunization.new(stratum: :elderly)
    assert_equal "crs-v26-influenza-65-plus", measure.id
    assert_equal "Influenza Immunization (65+)", measure.title
  end

  def test_influenza_results_are_three_in_label_order
    report = report_for(patient("r3", AGE_70), immunization("r3", "150", IN_PERIOD))
    results = report.influenza_results
    assert_equal FLU_IDS, results.map { |r| r.measure.id }
    results.each { |r| assert_kind_of Rook::MeasureResult, r }
  end

  def test_influenza_class_declares_denominator_5_against_26_0
    declared = Rook::Crs::Measures::InfluenzaImmunization.citations.map { |c| [ c.clause_id, c.release ] }
    assert_includes declared, [ "influenza#denominator-5", "26.0" ]
    refute(declared.any? { |id, _| %w[influenza#denominator-1 influenza#denominator-2].include?(id) },
           "Active Clinical denominators 1 and 2 are not in this slice")
  end

  def test_65_plus_stays_out_of_results_memberships_and_measures
    report = report_for(patient("out", AGE_70), immunization("out", "150", IN_PERIOD))
    refute_includes report.results.map { |r| r.measure.id }, "crs-v26-influenza-65-plus"
    refute_includes report.memberships.keys, ELDER
    refute_includes Rook::Crs::NationalGpraReport::MEASURES.keys, ELDER
    refute_includes Rook::Crs::NationalGpraReport::DENTAL_MEASURES.keys, ELDER
  end

  # -- Denominator 5: age at the period start --------------------------------------

  def test_user_population_patient_aged_70_is_in_denominators_4_and_5
    report = report_for(patient("FLU-70", AGE_70))
    assert report.in_denominator?("FLU-70", ADULT)
    assert report.in_denominator?("FLU-70", ELDER)
    refute report.in_denominator?("FLU-70", PEDS)
  end

  def test_crs_age_65_exactly_at_period_start_is_in_65_plus_and_18_plus
    report = report_for(patient("FLU-65", AGE_65_EXACT))
    assert report.in_denominator?("FLU-65", ELDER), "23742 days is CRS age 65"
    assert report.in_denominator?("FLU-65", ADULT)
  end

  def test_one_day_short_of_the_365_25_day_boundary_is_not_65_plus
    report = report_for(patient("FLU-64", AGE_64_DAY_SHORT))
    refute report.in_denominator?("FLU-64", ELDER), "23741 days is CRS age 64"
    assert report.in_denominator?("FLU-64", ADULT)
  end

  def test_65th_birthday_during_the_period_does_not_count
    report = report_for(patient("FLU-MID", AGE_64_TURNS_65))
    refute report.in_denominator?("FLU-MID", ELDER), "age is taken at the period start, not the end"
    assert report.in_denominator?("FLU-MID", ADULT)
  end

  def test_the_day_count_rule_not_the_calendar_birthday_decides
    # Period 2025-07-01..2026-06-30. 1960-07-01 -> 2025-07-01 spans only 16
    # leap days: 23741 days, CRS age 64, though the calendar 65th birthday is
    # the period start. 1960-06-30 -> 2025-07-01 is 23742 days, CRS age 65.
    period = Date.new(2025, 7, 1)..Date.new(2026, 6, 30)
    report = report_for(patient("FLU-CAL", Date.new(1960, 7, 1)), patient("FLU-DAY", Date.new(1960, 6, 30)),
                        period: period)
    refute report.in_denominator?("FLU-CAL", ELDER), "23741 days is CRS age 64"
    assert report.in_denominator?("FLU-CAL", ADULT)
    assert report.in_denominator?("FLU-DAY", ELDER), "23742 days is CRS age 65"
  end

  def test_younger_patients_are_not_in_65_plus
    report = report_for(patient("FLU-40", AGE_40), patient("FLU-10", AGE_10))
    refute report.in_denominator?("FLU-40", ELDER)
    refute report.in_denominator?("FLU-10", ELDER)
  end

  def test_patient_aged_70_outside_the_user_population_is_in_no_influenza_denominator
    report = report_for(patient("FLU-NOVISIT", AGE_70, visit: false),
                        patient("FLU-NONBEN", AGE_70, beneficiary: "07"))
    %w[FLU-NOVISIT FLU-NONBEN].each do |id|
      FLU_LABELS.each { |label| refute report.in_denominator?(id, label), "#{id} must not be in #{label}" }
    end
  end

  # -- Numerator ---------------------------------------------------------------------

  def test_65_plus_patient_with_an_in_period_cvx_150_is_in_the_65_plus_numerator
    report = report_for(patient("FLU-ELDER-VAX", AGE_70), immunization("FLU-ELDER-VAX", "150", IN_PERIOD))
    assert report.in_numerator?("FLU-ELDER-VAX", ELDER)
    assert report.in_numerator?("FLU-ELDER-VAX", ADULT)
  end

  def test_65_plus_patient_with_no_vaccine_has_a_care_gap
    report = report_for(patient("FLU-ELDER-GAP", AGE_70))
    refute report.in_numerator?("FLU-ELDER-GAP", ELDER)
    elder = report.influenza_results.fetch(2)
    gap = elder.care_gaps.find { |g| g.patient.id == "FLU-ELDER-GAP" }
    refute_nil gap, "FLU-ELDER-GAP must have an Influenza 65+ care gap"
    assert_equal ABSENCE_TEXT, gap.reason
  end

  def test_65_plus_result_counts
    report = report_for(
      patient("c-a", AGE_70), immunization("c-a", "150", IN_PERIOD),
      patient("c-b", AGE_65_EXACT),
      patient("c-c", AGE_64_DAY_SHORT), immunization("c-c", "150", IN_PERIOD),
      patient("c-d", AGE_40)
    )
    _peds, adult, elder = report.influenza_results
    assert_equal [ 4, 2 ], [ adult.denominator, adult.numerator ]
    assert_equal [ 2, 1 ], [ elder.denominator, elder.numerator ]
    assert_equal [ "c-b" ], elder.care_gaps.map { |g| g.patient.id }
  end

  # -- Missing or unparseable birth date -------------------------------------------

  def test_missing_or_unparseable_birth_date_is_in_no_influenza_population_and_does_not_raise
    BAD_BIRTH_DATES.each do |what, dob|
      report = report_for(patient("FLU-NODOB", dob), immunization("FLU-NODOB", "150", IN_PERIOD))
      results = report.influenza_results
      assert_equal FLU_IDS, results.map { |r| r.measure.id }, what
      results.each { |r| assert_equal 0, r.denominator, "#{what}: #{r.measure.id} denominator" }
      FLU_LABELS.each do |label|
        refute report.in_denominator?("FLU-NODOB", label), "#{what}: not in the #{label} denominator"
        refute report.in_numerator?("FLU-NODOB", label), "#{what}: not in the #{label} numerator"
      end
      assert_equal [ "FLU-NODOB" ], report.influenza_undetermined_age_patients, what
    end
  end

  def test_missing_birth_date_does_not_disturb_other_patients
    report = report_for(patient("ok-70", AGE_70), immunization("ok-70", "150", IN_PERIOD),
                        patient("no-dob", nil),
                        patient("ok-10", AGE_10))
    peds, adult, elder = report.influenza_results
    assert_equal [ 1, 0 ], [ peds.denominator, peds.numerator ]
    assert_equal [ 1, 1 ], [ adult.denominator, adult.numerator ]
    assert_equal [ 1, 1 ], [ elder.denominator, elder.numerator ]
    assert_equal [ "no-dob" ], report.influenza_undetermined_age_patients
  end

  def test_undetermined_age_patients_are_listed_in_resource_order_as_strings
    report = report_for(patient("zz-nodob", nil), patient("mm-ok", AGE_40), patient("aa-nodob", "2025-02-30"))
    listed = report.influenza_undetermined_age_patients
    assert_equal %w[zz-nodob aa-nodob], listed
    assert(listed.all?(String))
  end

  def test_good_birth_dates_are_never_listed
    report = report_for(patient("g-70", AGE_70), patient("g-40", AGE_40), patient("g-10", AGE_10))
    assert_equal [], report.influenza_undetermined_age_patients
  end

  def test_missing_birth_date_outside_the_user_population_is_not_listed
    report = report_for(patient("np-novisit", nil, visit: false), patient("np-nonben", nil, beneficiary: "07"))
    assert_equal [], report.influenza_undetermined_age_patients
    %w[np-novisit np-nonben].each do |id|
      FLU_LABELS.each { |label| refute report.in_denominator?(id, label) }
    end
  end

  def test_missing_birth_date_held_out_for_an_undetermined_encounter_is_not_listed
    report = report_for(patient("held", nil, held_out: true), patient("kept", nil))
    assert_includes report.undetermined_patients, "held"
    assert_equal [ "kept" ], report.influenza_undetermined_age_patients
  end

  private

  def report_for(*groups, period: PERIOD)
    Rook::Crs::NationalGpraReport.new(resources: groups.flatten, period: period)
  end

  # User Population (unless +visit+ is false or +beneficiary+ is not 01):
  # beneficiary 01, GPRA community, one AMB visit (enc-<id>, 2025-06-01).
  # +dob+ is a Date, a raw birthDate value (String or nil), or :omit to leave
  # the key out. +held_out+ marks the visit with the site-profile undetermined
  # extension.
  def patient(id, dob, beneficiary: "01", visit: true, held_out: false)
    resource = {
      "resourceType" => "Patient", "id" => id, "gender" => "female",
      "extension" => [
        { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary },
        { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
      ]
    }
    resource["birthDate"] = dob.respond_to?(:iso8601) ? dob.iso8601 : dob unless dob == :omit
    return [ resource ] unless visit

    encounter = {
      "resourceType" => "Encounter", "id" => "enc-#{id}", "status" => "finished",
      "class" => { "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode", "code" => "AMB" },
      "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => "01" } ] } ],
      "subject" => { "reference" => "Patient/#{id}" },
      "period" => { "start" => "2025-06-01" }
    }
    encounter["extension"] = [ { "url" => Rook::SiteProfile::UNDETERMINED_EXTENSION } ] if held_out
    [ resource, encounter ]
  end

  def next_seq
    @seq = (@seq || 0) + 1
  end

  def immunization(patient_id, code, date)
    {
      "resourceType" => "Immunization", "id" => "imm-#{patient_id}-#{next_seq}", "status" => "completed",
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "vaccineCode" => { "coding" => [ { "system" => CVX, "code" => code } ] },
      "occurrenceDateTime" => date.iso8601
    }
  end
end
