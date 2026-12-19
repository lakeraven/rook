# frozen_string_literal: true

require "test_helper"
require "date"

# rook#275: the four CRS 26.0 §2.3.1.7 influenza patient lists, built from
# the same membership the influenza rates use, with an undetermined section
# for patients whose answer Rook cannot determine.
#
# Ages follow the CRS rule (docs/measures/influenza.md, "Age"): age at the
# report period START. Synthetic patients only.
class InfluenzaPatientListsTest < Minitest::Test
  T = Rook::Crs::Terminology
  REPORT = Rook::Crs::NationalGpraReport
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  CVX = "http://hl7.org/fhir/sid/cvx"
  NDC = "http://hl7.org/fhir/sid/ndc"
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  CPT = "http://www.ama-assn.org/go/cpt"
  ICD9 = "http://hl7.org/fhir/sid/icd-9-cm"
  REFUSAL_REASON = "https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason"

  PEDS = "Influenza 6 months-17"
  ADULT = "Influenza 18+"
  PEDS_WITH = "influenza 6 months-17 with vaccination, contraindication or NMI refusal"
  PEDS_WITHOUT = "influenza 6 months-17 without vaccination, contraindication or NMI refusal"
  ADULT_WITH = "influenza 18+ with vaccination, contraindication or NMI refusal"
  ADULT_WITHOUT = "influenza 18+ without vaccination, contraindication or NMI refusal"
  LISTS = [ PEDS_WITH, PEDS_WITHOUT, ADULT_WITH, ADULT_WITHOUT ].freeze
  STRATA = { PEDS => [ 0, PEDS_WITH, PEDS_WITHOUT ], ADULT => [ 1, ADULT_WITH, ADULT_WITHOUT ] }.freeze
  NO_A1C_LIST = "diabetic patients without a documented A1c"
  CANNOT_DETERMINE = "cannot determine whether an influenza vaccine, contraindication or NMI refusal was documented"

  # CRS age at 2025-01-01 (days * 4 / 1461).
  ADULT_40 = Date.new(1984, 6, 1)
  AGE_9 = Date.new(2015, 6, 1)
  # 2007-06-01 -> 2025-01-01: CRS age 17; turns 18 on 2025-06-01, inside the period.
  AGE_17 = Date.new(2007, 6, 1)
  # 2006-06-01 -> 2025-01-01: CRS age 18.
  AGE_18 = Date.new(2006, 6, 1)
  # 17 at period start, 18 from 2025-03-15.
  TURNS_18 = Date.new(2007, 3, 15)
  # 2024-09-01 -> 2025-01-01: 4 completed months.
  FOUR_MONTHS = Date.new(2024, 9, 1)

  IN_PERIOD = Date.new(2025, 10, 15)

  # -- 1. List names -----------------------------------------------------------

  def test_influenza_patient_lists_constant_names_the_four_lists_in_order
    assert REPORT.const_defined?(:INFLUENZA_PATIENT_LISTS, false),
           "NationalGpraReport::INFLUENZA_PATIENT_LISTS must be defined"
    lists = REPORT::INFLUENZA_PATIENT_LISTS
    assert_kind_of Array, lists
    assert lists.frozen?, "INFLUENZA_PATIENT_LISTS must be frozen"
    assert_equal LISTS, lists
  end

  # -- 2. Each list is PatientRecords, agreeing with on_patient_list? -----------

  def test_each_list_returns_patient_records_in_resource_order_and_agrees_with_on_patient_list
    report = mixed_report
    order = report.patient_records.map(&:id)
    LISTS.each do |name|
      list = report.patient_list(name)
      assert_kind_of Array, list, name
      list.each { |record| assert_kind_of Rook::Crs::PatientRecord, record, name }
      ids = list.map(&:id)
      assert_equal order & ids, ids, "#{name}: resource order"
      report.patient_records.each do |record|
        assert_equal ids.include?(record.id), report.on_patient_list?(record.id, name),
                     "#{name}: on_patient_list?(#{record.id}) must agree with patient_list"
      end
    end
  end

  # -- 3. Membership from the rates' membership ---------------------------------

  def test_with_list_is_exactly_the_strata_numerator
    report = mixed_report
    STRATA.each do |label, (index, with_name, _without)|
      numerator = numerator_ids(report, label)
      assert_equal numerator, report.patient_list(with_name).map(&:id), "#{with_name} vs #{label} numerator"
      assert_equal report.influenza_results[index].numerator, report.patient_list(with_name).size
    end
  end

  def test_with_without_and_undetermined_partition_each_denominator
    report = mixed_report
    STRATA.each do |label, (index, with_name, without_name)|
      result = report.influenza_results[index]
      denominator = denominator_ids(report, label)
      with = report.patient_list(with_name).map(&:id)
      without = report.patient_list(without_name).map(&:id)
      undetermined = report.influenza_undetermined_list(label).map { |gap| gap.patient.id }

      assert_equal result.numerator, with.size, "#{label}: with.size == numerator"
      assert_equal result.denominator - result.numerator, without.size + undetermined.size,
                   "#{label}: without + undetermined == denominator - numerator"
      assert_empty with & without, "#{label}: with and without overlap"
      assert_empty with & undetermined, "#{label}: with and undetermined overlap"
      assert_empty without & undetermined, "#{label}: without and undetermined overlap"
      assert_equal denominator.sort, (with + without + undetermined).sort, "#{label}: union is the denominator"
      refute_empty undetermined, "precondition: #{label} has an undetermined patient"
      refute_empty without, "precondition: #{label} has a without patient"
    end
  end

  def test_without_list_is_denominator_minus_numerator_when_nothing_is_undetermined
    report = report_for(
      patient("flu-list-ped-w", AGE_9), immunization("flu-list-ped-w", "150", IN_PERIOD),
      patient("flu-list-ped-n", AGE_9),
      patient("flu-list-adl-w", ADULT_40), immunization("flu-list-adl-w", "150", IN_PERIOD),
      patient("flu-list-adl-n", ADULT_40)
    )
    STRATA.each do |label, (index, _with, without_name)|
      result = report.influenza_results[index]
      assert_empty report.influenza_undetermined_list(label), label
      assert_equal denominator_ids(report, label) - numerator_ids(report, label),
                   report.patient_list(without_name).map(&:id), label
      assert_equal result.denominator - result.numerator, report.patient_list(without_name).size, label
    end
  end

  def test_undetermined_adult_with_undated_vaccine_is_marked_not_without
    assert_undetermined_adult("flu-list-adl-undated", immunization("flu-list-adl-undated", "150", nil))
  end

  def test_undetermined_adult_with_immunization_not_coded_in_cvx_is_marked_not_without
    assert_undetermined_adult("flu-list-adl-ndc", immunization("flu-list-adl-ndc", "49281-0123-10", IN_PERIOD, system: NDC))
  end

  def test_undetermined_child_is_marked_not_without
    pid = "flu-list-ped-undated"
    report = report_for(patient(pid, AGE_9), immunization(pid, "150", nil))
    refute report.on_patient_list?(pid, PEDS_WITHOUT)
    refute report.on_patient_list?(pid, PEDS_WITH)
    gaps = report.influenza_undetermined_list(PEDS)
    assert_equal [ pid ], gaps.map { |gap| gap.patient.id }
    assert_includes gaps.first.reason, CANNOT_DETERMINE
    assert_empty report.influenza_undetermined_list(ADULT)
  end

  def test_numerator_patient_with_extra_undated_record_stays_with_and_not_undetermined
    pid = "flu-list-adl-both"
    report = report_for(patient(pid, ADULT_40),
                        immunization(pid, "150", IN_PERIOD), immunization(pid, "150", nil))
    assert report.in_numerator?(pid, ADULT), "precondition: in the 18+ numerator"
    assert report.on_patient_list?(pid, ADULT_WITH)
    refute report.on_patient_list?(pid, ADULT_WITHOUT)
    refute_includes report.influenza_undetermined_list(ADULT).map { |gap| gap.patient.id }, pid
  end

  def test_undetermined_list_entries_are_care_gaps_in_resource_order
    report = report_for(
      patient("flu-list-adl-u2", ADULT_40), immunization("flu-list-adl-u2", "150", nil),
      patient("flu-list-adl-plain", ADULT_40),
      patient("flu-list-adl-u1", ADULT_40), immunization("flu-list-adl-u1", "150", nil, system: NDC)
    )
    gaps = report.influenza_undetermined_list(ADULT)
    assert_equal %w[flu-list-adl-u2 flu-list-adl-u1], gaps.map { |gap| gap.patient.id }
    gaps.each do |gap|
      assert_kind_of Rook::MeasureResult::CareGap, gap
      assert_kind_of Rook::Crs::PatientRecord, gap.patient
    end
  end

  # -- 4. Age split by the CRS rule ---------------------------------------------

  def test_seventeen_at_period_start_is_pediatric_and_eighteen_is_adult
    report = report_for(
      patient("flu-list-ped-17", AGE_17), immunization("flu-list-ped-17", "150", IN_PERIOD),
      patient("flu-list-adl-18", AGE_18), immunization("flu-list-adl-18", "150", IN_PERIOD),
      patient("flu-list-ped-17n", AGE_17),
      patient("flu-list-adl-18n", AGE_18)
    )
    assert_equal [ PEDS_WITH ], on_lists(report, "flu-list-ped-17")
    assert_equal [ ADULT_WITH ], on_lists(report, "flu-list-adl-18")
    assert_equal [ PEDS_WITHOUT ], on_lists(report, "flu-list-ped-17n")
    assert_equal [ ADULT_WITHOUT ], on_lists(report, "flu-list-adl-18n")
  end

  def test_seventeen_turning_eighteen_during_the_period_stays_pediatric
    report = report_for(
      patient("flu-list-ped-turns", TURNS_18), immunization("flu-list-ped-turns", "150", IN_PERIOD),
      patient("flu-list-ped-turns-n", TURNS_18)
    )
    assert_equal [ PEDS_WITH ], on_lists(report, "flu-list-ped-turns")
    assert_equal [ PEDS_WITHOUT ], on_lists(report, "flu-list-ped-turns-n")
  end

  def test_child_under_six_months_at_period_start_is_on_no_list
    report = report_for(
      patient("flu-list-infant", FOUR_MONTHS), immunization("flu-list-infant", "150", IN_PERIOD),
      patient("flu-list-infant-n", FOUR_MONTHS),
      patient("flu-list-infant-u", FOUR_MONTHS), immunization("flu-list-infant-u", "150", nil)
    )
    %w[flu-list-infant flu-list-infant-n flu-list-infant-u].each do |pid|
      assert_empty on_lists(report, pid), "#{pid} must be on no influenza list"
      refute undetermined_ids(report).include?(pid), "#{pid} must be in no undetermined section"
    end
  end

  # -- 5. Fail closed ----------------------------------------------------------

  def test_held_out_patient_is_on_no_list_and_in_no_undetermined_section
    report = report_for(
      held_out_patient("flu-list-held-v", ADULT_40), immunization("flu-list-held-v", "150", IN_PERIOD),
      held_out_patient("flu-list-held-n", AGE_9),
      held_out_patient("flu-list-held-u", ADULT_40), immunization("flu-list-held-u", "150", nil),
      patient("flu-list-adl-ok", ADULT_40)
    )
    assert_equal %w[flu-list-held-v flu-list-held-n flu-list-held-u], report.undetermined_patients,
                 "precondition: three held-out patients"
    %w[flu-list-held-v flu-list-held-n flu-list-held-u].each do |pid|
      assert_empty on_lists(report, pid), "held-out #{pid} must be on no influenza list"
      refute undetermined_ids(report).include?(pid), "held-out #{pid} must be in no undetermined section"
    end
    assert_equal [ ADULT_WITHOUT ], on_lists(report, "flu-list-adl-ok")
  end

  def test_demo_patient_is_on_no_list_and_in_no_undetermined_section
    report = report_for(
      demo_patient("flu-list-demo-v", ADULT_40), immunization("flu-list-demo-v", "150", IN_PERIOD),
      demo_patient("flu-list-demo-n", AGE_9),
      demo_patient("flu-list-demo-u", ADULT_40), immunization("flu-list-demo-u", "150", nil),
      patient("flu-list-ped-ok", AGE_9)
    )
    refute report.in_denominator?("flu-list-demo-n", PEDS), "precondition: DEMO patients are left out"
    %w[flu-list-demo-v flu-list-demo-n flu-list-demo-u].each do |pid|
      assert_empty on_lists(report, pid), "DEMO #{pid} must be on no influenza list"
      refute undetermined_ids(report).include?(pid), "DEMO #{pid} must be in no undetermined section"
    end
    assert_equal [ PEDS_WITHOUT ], on_lists(report, "flu-list-ped-ok")
  end

  def test_every_list_is_empty_while_an_undetermined_encounter_is_unattributed
    stray = visit("flu-list-nobody", "enc-flu-list-stray", Date.new(2025, 7, 1))
    stray["extension"] = [ { "url" => Rook::SiteProfile::UNDETERMINED_EXTENSION } ]
    report = report_for(mixed_resources, stray)
    assert_equal 1, report.unattributed_undetermined_encounters, "precondition: one unattributed Encounter"
    LISTS.each { |name| assert_empty report.patient_list(name), name }
    STRATA.each_key { |label| assert_empty report.influenza_undetermined_list(label), label }
  end

  # -- 6. Lists stay apart -----------------------------------------------------

  def test_influenza_records_and_lists_leave_trio_outputs_unchanged
    base = [ diabetic_without_a1c("flu-list-trio"), patient("flu-list-adl-x", ADULT_40) ]
    flu = [
      immunization("flu-list-trio", "150", IN_PERIOD),
      immunization("flu-list-adl-x", "150", nil),
      patient("flu-list-ped-x", AGE_9), immunization("flu-list-ped-x", "150", IN_PERIOD)
    ]
    without = report_for(base)
    with = report_for(base, flu)
    assert_equal [ "flu-list-trio" ], without.patient_list(NO_A1C_LIST).map(&:id), "precondition: the no-A1c list"
    LISTS.each { |name| with.patient_list(name) }
    STRATA.each_key { |label| with.influenza_undetermined_list(label) }

    assert_equal without.memberships, with.memberships
    assert_equal trio_counts(without), trio_counts(with)
    assert_equal without.patient_list(NO_A1C_LIST).map(&:id), with.patient_list(NO_A1C_LIST).map(&:id)
    assert with.on_patient_list?("flu-list-trio", ADULT_WITH)
  end

  # -- 7. Amendment round 1: an undated unknown-status record is undetermined --
  #
  # An influenza-coded Immunization (CVX 150) or Procedure (CPT 90686) whose
  # status is unknown and whose date is missing or unparseable fails closed:
  # the patient is undetermined, never on a "without" list. Rates and
  # undetermined_influenza_records are unchanged.

  UNKNOWN_STATUSES = { "unknown" => "unknown", "absent" => :absent }.freeze
  BAD_DATES = { "undated" => nil, "malformed date" => "10/15/2025" }.freeze

  def test_undated_immunization_with_unknown_status_is_undetermined_not_without
    each_unknown_undated do |status, date, what|
      pid = "flu-list-adl-imm-unk"
      assert_undetermined_unknown_status(pid, with_status(immunization(pid, "150", date), status), "Immunization #{what}")
    end
  end

  def test_undated_procedure_with_unknown_status_is_undetermined_not_without
    each_unknown_undated do |status, date, what|
      pid = "flu-list-adl-proc-unk"
      assert_undetermined_unknown_status(pid, with_status(procedure(pid, "90686", date), status), "Procedure #{what}")
    end
  end

  def test_undated_n_reason_immunization_refusal_with_unknown_status_is_undetermined_not_without
    each_unknown_undated do |status, date, what|
      pid = "flu-list-adl-imm-nref"
      record = with_status(refusal_reason(immunization(pid, "150", date), "N"), status)
      assert_undetermined_unknown_status(pid, record, "Immunization N refusal #{what}")
    end
  end

  def test_undated_n_reason_procedure_refusal_with_unknown_status_is_undetermined_not_without
    each_unknown_undated do |status, date, what|
      pid = "flu-list-adl-proc-nref"
      record = with_status(refusal_reason(procedure(pid, "90686", date), "N"), status)
      assert_undetermined_unknown_status(pid, record, "Procedure N refusal #{what}")
    end
  end

  def test_dated_unknown_status_immunization_outside_its_window_stays_without
    pid = "flu-list-adl-unk-old"
    report = report_for(patient(pid, ADULT_40), with_status(immunization(pid, "150", Date.new(2023, 10, 15)), "unknown"))
    refute report.in_numerator?(pid, ADULT), "precondition: not in the 18+ numerator"
    assert report.on_patient_list?(pid, ADULT_WITHOUT), "a dated unknown-status record outside its window is a plain no"
    refute_includes undetermined_ids(report), pid
    assert_equal 0, report.undetermined_influenza_records
  end

  # -- 8. Amendment round 1: returned lists cannot be changed by callers --------

  def test_mutating_a_returned_influenza_patient_list_leaves_later_calls_unchanged
    report = mixed_report
    LISTS.each do |name|
      original = report.patient_list(name).map(&:id)
      outsider = report.patient_records.find { |record| !original.include?(record.id) }
      refute_nil outsider, "precondition: #{name} leaves someone out"

      list = report.patient_list(name)
      begin
        list << outsider
      rescue FrozenError
        nil
      end
      assert_equal original, report.patient_list(name).map(&:id), "#{name}: << changed a later call"
      refute report.on_patient_list?(outsider.id, name), "#{name}: << changed on_patient_list?"

      list = report.patient_list(name)
      begin
        list.clear
      rescue FrozenError
        nil
      end
      assert_equal original, report.patient_list(name).map(&:id), "#{name}: clear changed a later call"
      original.each { |id| assert report.on_patient_list?(id, name), "#{name}: clear changed on_patient_list?(#{id})" }
    end
  end

  def test_mutating_a_returned_influenza_undetermined_list_leaves_later_calls_unchanged
    report = mixed_report
    STRATA.each_key do |label|
      original = report.influenza_undetermined_list(label).map { |gap| gap.patient.id }
      refute_empty original, "precondition: #{label} has an undetermined patient"

      list = report.influenza_undetermined_list(label)
      begin
        list << list.first
      rescue FrozenError
        nil
      end
      assert_equal original, report.influenza_undetermined_list(label).map { |gap| gap.patient.id }, "#{label}: <<"

      list = report.influenza_undetermined_list(label)
      begin
        list.clear
      rescue FrozenError
        nil
      end
      assert_equal original, report.influenza_undetermined_list(label).map { |gap| gap.patient.id }, "#{label}: clear"
    end
  end

  # -- 9. Amendment round 1: other "cannot determine" causes on the lists ------

  def test_conflicting_cvx_codings_in_one_record_are_undetermined_not_without
    pid = "flu-list-adl-cvx-conflict"
    record = with_codings(immunization(pid, "150", IN_PERIOD), CVX, %w[150 115])
    assert_undetermined_adult(pid, record)
  end

  def test_malformed_pov_verification_status_is_undetermined_not_without
    pid = "flu-list-adl-pov-ver"
    record = pov(pid, "V04.81", IN_PERIOD)
    record["verificationStatus"] = "confirmed"
    assert_undetermined_adult(pid, record)
  end

  def test_same_day_cpt_refusal_conflict_is_undetermined_not_without
    pid = "flu-list-adl-cpt-ref"
    report = report_for(
      patient(pid, ADULT_40),
      refusal_reason(with_status(procedure(pid, "90686", IN_PERIOD), "not-done"), "N"),
      refusal_reason(with_status(procedure(pid, "90686", IN_PERIOD), "not-done"), "R"),
      patient("flu-list-adl-plain", ADULT_40)
    )
    refute report.in_numerator?(pid, ADULT), "precondition: not in the 18+ numerator"
    assert_empty on_lists(report, pid), "#{pid} must be on no influenza list"
    gaps = report.influenza_undetermined_list(ADULT)
    assert_equal [ pid ], gaps.map { |gap| gap.patient.id }
    assert_includes gaps.first.reason, CANNOT_DETERMINE
  end

  # -- Merge with rook#274: denominator 5 and "cannot determine age" ------------

  # CRS age 70 at 2025-01-01.
  AGE_70 = Date.new(1954, 6, 1)

  def test_patients_aged_65_or_older_are_on_the_18_plus_lists_and_section
    report = report_for(
      patient("flu-list-eld-w", AGE_70), immunization("flu-list-eld-w", "150", IN_PERIOD),
      patient("flu-list-eld-n", AGE_70),
      patient("flu-list-eld-u", AGE_70), immunization("flu-list-eld-u", "150", nil)
    )
    _peds, adult, elder = report.influenza_results
    assert_equal [ 3, 1 ], [ adult.denominator, adult.numerator ], "precondition: 18+ rate"
    assert_equal [ 3, 1 ], [ elder.denominator, elder.numerator ], "precondition: 65+ rate"
    assert_equal [ "flu-list-eld-w" ], report.patient_list(ADULT_WITH).map(&:id)
    assert_equal [ "flu-list-eld-n" ], report.patient_list(ADULT_WITHOUT).map(&:id)
    assert_equal [ "flu-list-eld-u" ], report.influenza_undetermined_list(ADULT).map { |gap| gap.patient.id }
    assert_equal [ [ ADULT_WITH ], [ ADULT_WITHOUT ], [] ],
                 %w[flu-list-eld-w flu-list-eld-n flu-list-eld-u].map { |pid| on_lists(report, pid) }
    assert_empty report.patient_list(PEDS_WITH) + report.patient_list(PEDS_WITHOUT)
  end

  def test_missing_birth_date_is_on_no_list_and_in_no_undetermined_section
    [ IN_PERIOD, nil ].each do |date|
      pid = "flu-list-nodob"
      report = report_for(
        [ bare_patient(pid, nil), visit(pid, "enc-#{pid}", Date.new(2025, 6, 1)) ],
        immunization(pid, "150", date),
        patient("flu-list-adl-n", ADULT_40)
      )
      what = "vaccine dated #{date.inspect}"
      assert_equal [ pid ], report.influenza_undetermined_age_patients, "precondition: #{what}"
      assert_empty on_lists(report, pid), what
      refute_includes undetermined_ids(report), pid, what
      assert_equal [ "flu-list-adl-n" ], report.patient_list(ADULT_WITHOUT).map(&:id), what
    end
  end

  # -- Errors ------------------------------------------------------------------

  def test_unknown_list_name_still_raises_argument_error
    report = mixed_report
    LISTS.each { |name| report.patient_list(name) }
    error = assert_raises(ArgumentError) { report.patient_list("influenza 18+ with unicorns") }
    assert_match(/unknown patient list/, error.message)
    assert_raises(ArgumentError) { report.patient_list("Influenza 18+") }
  end

  def test_unknown_undetermined_label_raises_argument_error
    report = mixed_report
    STRATA.each_key { |label| report.influenza_undetermined_list(label) }
    [ "Influenza 65+", "Dental Access", "influenza 18+", ADULT_WITHOUT ].each do |label|
      assert_raises(ArgumentError, label) { report.influenza_undetermined_list(label) }
    end
  end

  private

  def report_for(*groups, period: PERIOD)
    REPORT.new(resources: groups.flatten, period: period)
  end

  # Both strata: a "with", a "without" and an undetermined patient in each,
  # an adult numerator patient with an extra undated record, an adult whose
  # only Immunization is not coded in CVX, and a 4-month-old on no list.
  def mixed_resources
    [
      patient("flu-list-ped-with", AGE_9), immunization("flu-list-ped-with", "150", IN_PERIOD),
      patient("flu-list-ped-without", AGE_9),
      patient("flu-list-ped-undet", AGE_9), immunization("flu-list-ped-undet", "150", nil),
      patient("flu-list-adl-with", ADULT_40), immunization("flu-list-adl-with", "150", IN_PERIOD),
      patient("flu-list-adl-without", ADULT_40),
      patient("flu-list-adl-undet", ADULT_40), immunization("flu-list-adl-undet", "150", nil),
      patient("flu-list-adl-ndc", ADULT_40), immunization("flu-list-adl-ndc", "49281-0123-10", IN_PERIOD, system: NDC),
      patient("flu-list-adl-both", ADULT_40),
      immunization("flu-list-adl-both", "150", IN_PERIOD), immunization("flu-list-adl-both", "150", nil),
      patient("flu-list-ped-17", AGE_17),
      patient("flu-list-adl-18", AGE_18), immunization("flu-list-adl-18", "150", IN_PERIOD),
      patient("flu-list-infant", FOUR_MONTHS)
    ]
  end

  def mixed_report
    report_for(mixed_resources)
  end

  def assert_undetermined_adult(pid, record)
    report = report_for(patient(pid, ADULT_40), record, patient("flu-list-adl-plain", ADULT_40))
    assert report.in_denominator?(pid, ADULT), "precondition: in the 18+ denominator"
    refute report.in_numerator?(pid, ADULT), "precondition: not in the 18+ numerator"
    refute report.on_patient_list?(pid, ADULT_WITHOUT), "#{pid} must not be on the 18+ without list"
    refute report.on_patient_list?(pid, ADULT_WITH)
    assert_equal [ "flu-list-adl-plain" ], report.patient_list(ADULT_WITHOUT).map(&:id)

    gaps = report.influenza_undetermined_list(ADULT)
    assert_equal [ pid ], gaps.map { |gap| gap.patient.id }
    gap = gaps.first
    assert_kind_of Rook::MeasureResult::CareGap, gap
    assert_includes gap.reason, CANNOT_DETERMINE
    rate_gap = report.influenza_results[1].care_gaps.find { |g| g.patient.id == pid }
    assert_equal rate_gap.reason, gap.reason, "the reason is the 18+ measure's gap_reason"
  end

  def numerator_ids(report, label)
    report.patient_records.map(&:id).select { |id| report.in_numerator?(id, label) }
  end

  def denominator_ids(report, label)
    report.patient_records.map(&:id).select { |id| report.in_denominator?(id, label) }
  end

  def on_lists(report, pid)
    LISTS.select { |name| report.on_patient_list?(pid, name) }
  end

  def undetermined_ids(report)
    STRATA.keys.flat_map { |label| report.influenza_undetermined_list(label).map { |gap| gap.patient.id } }
  end

  def trio_counts(report)
    report.results.map { |r| [ r.measure.id, r.denominator, r.numerator ] }
  end

  def next_seq
    @seq = (@seq || 0) + 1
  end

  def bare_patient(id, dob, extra_extensions: [])
    {
      "resourceType" => "Patient", "id" => id, "gender" => "female",
      "birthDate" => dob&.iso8601,
      "name" => [ { "text" => "ZZTEST,FLULIST" } ],
      "extension" => [
        { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
        { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true },
        *extra_extensions
      ]
    }
  end

  # User Population: beneficiary 01, GPRA community, one AMB visit.
  def patient(id, dob)
    [ bare_patient(id, dob), visit(id, "enc-#{id}", Date.new(2025, 6, 1)) ]
  end

  # A User Population patient held out of every measure: a second Encounter
  # the site profile could not determine.
  def held_out_patient(id, dob)
    undetermined = visit(id, "enc-#{id}-und", Date.new(2025, 7, 1))
    undetermined["extension"] = [ { "url" => Rook::SiteProfile::UNDETERMINED_EXTENSION } ]
    [ *patient(id, dob), undetermined ]
  end

  # A User Population patient flagged DEMO (CRS 26.0 §1.2.1).
  def demo_patient(id, dob)
    [ bare_patient(id, dob, extra_extensions: [ { "url" => T::DEMO_PATIENT_EXT, "valueBoolean" => true } ]),
      visit(id, "enc-#{id}", Date.new(2025, 6, 1)) ]
  end

  def visit(patient_id, encounter_id, date)
    {
      "resourceType" => "Encounter", "id" => encounter_id, "status" => "finished",
      "class" => { "system" => ACT_CODE, "code" => "AMB" },
      "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => "01" } ] } ],
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "period" => { "start" => date.iso8601 }
    }
  end

  def each_unknown_undated
    UNKNOWN_STATUSES.each do |status_name, status|
      BAD_DATES.each do |date_name, date|
        yield status, date, "status #{status_name}, #{date_name}"
      end
    end
  end

  # Section 1: the patient is outside the numerator, on no "without" list, in
  # the 18+ undetermined section with the "cannot determine" reason that the
  # rate's care gap also gives, and the counts are unchanged.
  def assert_undetermined_unknown_status(pid, record, what)
    report = report_for(patient(pid, ADULT_40), record, patient("flu-list-adl-plain", ADULT_40))
    result = report.influenza_results[1]
    assert_equal 2, result.denominator, "#{what}: denominator unchanged"
    assert_equal 0, result.numerator, "#{what}: numerator unchanged"
    assert_equal 0, report.undetermined_influenza_records, "#{what}: not a qualifying undated record"
    refute report.in_numerator?(pid, ADULT), "#{what}: not in the 18+ numerator"
    refute report.on_patient_list?(pid, ADULT_WITHOUT), "#{what}: must not be on the 18+ without list"
    refute report.on_patient_list?(pid, PEDS_WITHOUT), "#{what}: must not be on the 6 months-17 without list"
    assert_equal [ "flu-list-adl-plain" ], report.patient_list(ADULT_WITHOUT).map(&:id), what

    gaps = report.influenza_undetermined_list(ADULT)
    assert_equal [ pid ], gaps.map { |gap| gap.patient.id }, "#{what}: in the 18+ undetermined section"
    assert_includes gaps.first.reason, CANNOT_DETERMINE, what
    rate_gap = result.care_gaps.find { |gap| gap.patient.id == pid }
    assert_equal gaps.first.reason, rate_gap.reason, "#{what}: the rate and the list agree"
  end

  def iso(date)
    date.respond_to?(:iso8601) ? date.iso8601 : date
  end

  def procedure(patient_id, code, date, system: CPT)
    resource = {
      "resourceType" => "Procedure", "id" => "proc-#{patient_id}-#{next_seq}", "status" => "completed",
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["performedDateTime"] = iso(date) unless date.nil?
    resource
  end

  def pov(patient_id, code, date, system: ICD9)
    resource = {
      "resourceType" => "Condition", "id" => "cond-#{patient_id}-#{next_seq}",
      "category" => [ { "coding" => [ { "code" => "encounter-diagnosis" } ] } ],
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["recordedDate"] = iso(date) unless date.nil?
    resource
  end

  # Sets +status+, or removes it for :absent.
  def with_status(resource, status)
    if status == :absent
      resource.delete("status")
    else
      resource["status"] = status
    end
    resource
  end

  def with_codings(resource, system, codes)
    key = resource["resourceType"] == "Immunization" ? "vaccineCode" : "code"
    resource[key] = { "coding" => codes.map { |code| { "system" => system, "code" => code } } }
    resource
  end

  def refusal_reason(resource, code)
    resource["statusReason"] = { "coding" => [ { "system" => REFUSAL_REASON, "code" => code } ] }
    resource
  end

  def immunization(patient_id, code, date, system: CVX)
    resource = {
      "resourceType" => "Immunization", "id" => "imm-#{patient_id}-#{next_seq}", "status" => "completed",
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "vaccineCode" => { "coding" => [ { "system" => system, "code" => code } ] }
    }
    resource["occurrenceDateTime"] = iso(date) unless date.nil?
    resource
  end

  # An adult (CRS age 61) in the Poor/Good Glycemic Control denominators with
  # no A1c: diabetes on the problem list since 2020 and two visits in the period.
  def diabetic_without_a1c(pid)
    [
      bare_patient(pid, Date.new(1963, 6, 1)),
      visit(pid, "#{pid}-uv", Date.new(2024, 7, 1)),
      visit(pid, "#{pid}-a", Date.new(2025, 3, 1)),
      visit(pid, "#{pid}-b", Date.new(2025, 9, 1)),
      {
        "resourceType" => "Condition", "id" => "#{pid}-dm",
        "category" => [ { "coding" => [ { "code" => "problem-list-item" } ] } ],
        "code" => { "coding" => [ { "system" => T::ICD10, "code" => "E11.9" } ] },
        "subject" => { "reference" => "Patient/#{pid}" },
        "onsetDateTime" => "2020-01-01"
      }
    ]
  end
end
