# frozen_string_literal: true

require "test_helper"
require "date"

# CRS 26.0 §2.3.1.4 CPT NMI refusal (rook#273): CPTREFT^BGP0UTL1 walks
# ^AUPNPREF("AA",P,81,<cpt>,<date>,<ien>) for CPT in [BGP CPT FLU] with refusal
# reason piece 7 = "N", dated DOB..period end inclusive (same window as NMIREF).
# Synthetic patients only.
class CrsInfluenzaCptRefusalTest < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  CVX = "http://hl7.org/fhir/sid/cvx"
  CPT = "http://www.ama-assn.org/go/cpt"
  HCPCS = "https://www.cms.gov/Medicare/Coding/HCPCSReleaseCodeSets"
  REFUSAL_REASON = "https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason"
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"

  PEDS = "Influenza 6 months-17"
  ADULT = "Influenza 18+"
  FLU_LABELS = [ PEDS, ADULT ].freeze

  ABSENCE_TEXT = "No influenza vaccine, contraindication or NMI refusal documented"
  CANNOT_DETERMINE = "cannot determine"

  # 1984-06-01 -> 2025-01-01 is 14824 days; CRS age 40.
  ADULT_40 = Date.new(1984, 6, 1)
  # 1994-06-01 -> 2025-01-01 is 11172 days; CRS age 30.
  ADULT_30 = Date.new(1994, 6, 1)
  # 2020-06-01 -> 2025-01-01 is 1675 days; CRS age 4; 55 months.
  CHILD_4 = Date.new(2020, 6, 1)

  IN_PERIOD = Date.new(2025, 10, 15)
  OMIT = Object.new.freeze

  # -- Counts: dated CPT NMI refusal ------------------------------------------------------

  def test_dated_cpt_nmi_refusal_puts_adult_in_the_adult_numerator
    report = report_for(patient("cptref-1", ADULT_30), cpt_refusal("cptref-1", "90686", IN_PERIOD))
    assert_counts true, report, "cptref-1", ADULT, "CPT 90686 NMI refusal in period"
  end

  def test_dated_cpt_nmi_refusal_puts_child_in_the_pediatric_numerator
    report = report_for(patient("cptref-2", CHILD_4), cpt_refusal("cptref-2", "90686", IN_PERIOD))
    assert_counts true, report, "cptref-2", PEDS, "child CPT 90686 NMI refusal in period"
    refute report.in_numerator?("cptref-2", ADULT)
  end

  def test_g0008_in_the_cpt_system_counts_for_child_and_adult
    report = report_for(
      patient("cptref-3", CHILD_4), cpt_refusal("cptref-3", "G0008", Date.new(2021, 1, 1)),
      patient("cptref-4", ADULT_30), cpt_refusal("cptref-4", "G0008", ADULT_30)
    )
    assert_counts true, report, "cptref-3", PEDS, "G0008 CPT-system refusal after birth in period window"
    assert_counts true, report, "cptref-4", ADULT, "G0008 CPT-system refusal on birth date"
  end

  def test_cpt_nmi_refusal_dates_match_the_immunization_nmi_window
    {
      IN_PERIOD => true,
      Date.new(2010, 1, 1) => true,
      ADULT_30 => true,
      Date.new(2025, 12, 31) => true,
      Date.new(2026, 1, 1) => false,
      Date.new(1980, 1, 1) => false
    }.each do |day, counts|
      report = report_for(patient("cptref-5", ADULT_30), cpt_refusal("cptref-5", "90686", day))
      assert_counts counts, report, "cptref-5", ADULT, "CPT NMI refusal dated #{day}"
    end
  end

  # -- Does not count (absence gap) -------------------------------------------------------

  def test_cpt_refusals_that_do_not_count_give_the_absence_gap
    day = IN_PERIOD
    [
      [ cpt_refusal("cptref-6", "90686", day, reasons: [ "R" ]), "reason R" ],
      [ cpt_refusal("cptref-6", "90686", day, reasons: nil), "no statusReason" ],
      [ cpt_refusal("cptref-6", "90686", day, reasons: [ "n" ]), "reason n (case differs)" ],
      [ cpt_refusal("cptref-6", "90686", day, reason_system: "http://terminology.hl7.org/CodeSystem/v3-ActReason"),
        "reason N in another system" ],
      [ cpt_refusal("cptref-6", "90665", day), "non-flu CPT 90665" ],
      [ cpt_refusal("cptref-6", "90675", day), "non-flu CPT 90675" ],
      [ cpt_refusal("cptref-6", "G0008", day, system: HCPCS), "flu code G0008 in HCPCS system" ]
    ].each do |record, what|
      report = report_for(patient("cptref-6", ADULT_30), record)
      assert_absent report, "cptref-6", ADULT, "CPT refusal: #{what}"
    end
  end

  def test_non_nmi_procedure_statuses_with_reason_n_outside_the_vaccine_window_are_absent
    day = Date.new(2010, 1, 1)
    %w[completed entered-in-error in-progress].each do |status|
      record = cpt_refusal("cptref-7", "90686", day, status: status)
      report = report_for(patient("cptref-7", ADULT_30), record)
      assert_absent report, "cptref-7", ADULT, "Procedure status #{status} with reason N dated #{day}"
    end
  end

  def test_cpt_refusal_with_non_patient_subject_does_not_count
    [
      { "reference" => "Group/cptref-8" },
      { "type" => "Group", "reference" => "Patient/cptref-8" }
    ].each do |subject|
      record = cpt_refusal("cptref-8", "90686", IN_PERIOD)
      record["subject"] = subject
      report = report_for(patient("cptref-8", ADULT_30), record)
      assert_absent report, "cptref-8", ADULT, "CPT refusal subject #{subject.inspect}"
    end
  end

  def test_cpt_refusal_attributed_to_another_patient_does_not_count
    record = cpt_refusal("other", "90686", IN_PERIOD)
    report = report_for(patient("cptref-9", ADULT_30), record)
    assert_absent report, "cptref-9", ADULT, "CPT refusal on another patient's id"
  end

  # -- Undated / malformed ----------------------------------------------------------------

  def test_undated_cpt_nmi_refusal_is_undetermined
    report = report_for(patient("cptref-10", ADULT_30), cpt_refusal("cptref-10", "90686", nil))
    assert_undetermined report, "cptref-10", ADULT, "undated CPT NMI refusal"
    assert_equal 1, report.undetermined_influenza_records
  end

  def test_malformed_performed_date_on_cpt_nmi_refusal_is_undetermined_without_raising
    [ "2025-13-45", "10/15/2025", "2025-10", "" ].each do |bad|
      record = cpt_refusal("cptref-11", "90686", nil)
      record["performedDateTime"] = bad
      report = survive("malformed #{bad.inspect}") { report_for(patient("cptref-11", ADULT_30), record) }
      assert_undetermined report, "cptref-11", ADULT, "CPT refusal performedDateTime #{bad.inspect}"
      assert_equal 1, report.undetermined_influenza_records, "performedDateTime #{bad.inspect}"
    end
  end

  # -- Conflicting reasons / codings on one record ----------------------------------------

  def test_conflicting_refusal_reasons_on_one_cpt_refusal_are_undetermined
    [ IN_PERIOD, nil ].each do |date|
      record = cpt_refusal("cptref-12", "90686", date, reasons: %w[N R])
      report = report_for(patient("cptref-12", ADULT_30), record)
      assert_undetermined report, "cptref-12", ADULT, "CPT refusal reasons N+R, date #{date.inspect}"
      assert_equal 0, report.undetermined_influenza_records if date
    end
  end

  def test_conflicting_cpt_codings_on_one_cpt_refusal_are_undetermined
    [ IN_PERIOD, nil ].each do |date|
      record = with_codings(cpt_refusal("cptref-13", "90686", date), CPT, %w[90686 99213])
      report = report_for(patient("cptref-13", ADULT_30), record)
      assert_undetermined report, "cptref-13", ADULT, "CPT 90686 + 99213 refusal, date #{date.inspect}"
      assert_equal 0, report.undetermined_influenza_records if date
    end
  end

  # -- Two refusals same day (stricter than CPTREFT) --------------------------------------

  def test_same_day_conflicting_cpt_refusals_for_the_same_code_cannot_be_determined
    day = Date.new(2025, 10, 1)
    report = report_for(
      patient("cptref-14", ADULT_30),
      cpt_refusal("cptref-14", "90686", day, reasons: [ "N" ]),
      cpt_refusal("cptref-14", "90686", day, reasons: [ "R" ])
    )
    assert_undetermined report, "cptref-14", ADULT, "same-day 90686 N and R refusals"
    assert_equal 0, report.undetermined_influenza_records
  end

  def test_same_day_n_refusal_with_r_competitor_of_unreadable_status_cannot_be_determined
    day = Date.new(2025, 10, 1)
    [ "unknown", :absent, "cancelled", 42 ].each_with_index do |status, i|
      pid = "cptref-19-#{i}"
      n = cpt_refusal(pid, "90686", day, reasons: [ "N" ])
      r = with_status(cpt_refusal(pid, "90686", day, reasons: [ "R" ]), status)
      report = report_for(patient(pid, ADULT_30), n, r)
      assert_undetermined report, pid, ADULT, "same-day N and R (R status #{status.inspect})"
      assert_equal 0, report.undetermined_influenza_records
    end
  end

  def test_same_day_n_refusal_with_not_done_competitor_of_unreadable_reason_cannot_be_determined
    day = Date.new(2025, 10, 1)
    act_reason = "http://terminology.hl7.org/CodeSystem/v3-ActReason"
    [
      [ :absent, "absent statusReason" ],
      [ { "coding" => [ { "code" => "R" } ] }, "statusReason coding without system" ],
      [ { "text" => "patient refused" }, "statusReason text only" ],
      [ { "coding" => [ { "system" => act_reason, "code" => "R" } ] }, "reason R in v3-ActReason" ],
      [ [ { "coding" => [ { "system" => REFUSAL_REASON, "code" => "R" } ] } ], "statusReason as Array" ]
    ].each_with_index do |(status_reason, label), i|
      pid = "cptref-25-#{i}"
      n = cpt_refusal(pid, "90686", day, reasons: [ "N" ])
      competitor = not_done_flu_competitor(pid, "90686", day, status_reason)
      [ [ n, competitor ], [ competitor, n ] ].each_with_index do |pair, order|
        report = report_for(patient(pid, ADULT_30), *pair)
        assert_undetermined report, pid, ADULT, "same-day N + unreadable competitor (#{label}), order #{order}"
        assert_equal 0, report.undetermined_influenza_records, label
      end
    end
  end

  def test_same_day_n_refusal_still_counts_when_r_competitor_is_not_a_refusal
    day = Date.new(2010, 1, 1)
    %w[entered-in-error completed].each do |status|
      pid = "cptref-20-#{status.tr('-', '_')}"
      competitor = cpt_refusal(pid, "90686", day, reasons: [ "R" ], status: status)
      report_alone = report_for(patient(pid, ADULT_30), competitor)
      assert_absent report_alone, pid, ADULT, "same-day #{status} R competitor alone"
      report = report_for(
        patient(pid, ADULT_30),
        cpt_refusal(pid, "90686", day, reasons: [ "N" ]),
        competitor
      )
      assert_counts true, report, pid, ADULT, "N refusal beside same-day R with status #{status}"
    end
  end

  def test_same_day_two_clean_n_refusals_for_the_same_code_still_count
    day = Date.new(2025, 10, 1)
    pid = "cptref-26"
    report = report_for(
      patient(pid, ADULT_30),
      cpt_refusal(pid, "90686", day, reasons: [ "N" ]),
      cpt_refusal(pid, "90686", day, reasons: [ "N" ])
    )
    assert_counts true, report, pid, ADULT, "two same-day clean N refusals for 90686"
    result = report.influenza_results.fetch(FLU_LABELS.index(ADULT))
    gaps = result.care_gaps.select { |g| g.patient.id == pid }
    assert_empty gaps, "two clean N refusals must leave no #{ADULT} care gap"
    refute(gaps.any? { |g| g.reason.to_s.include?(CANNOT_DETERMINE) },
           "two clean N refusals must not produce cannot determine")
  end

  def test_same_day_cpt_refusal_conflict_is_order_independent
    day = Date.new(2025, 10, 1)
    report = report_for(
      patient("cptref-21", ADULT_30),
      cpt_refusal("cptref-21", "90686", day, reasons: [ "R" ]),
      cpt_refusal("cptref-21", "90686", day, reasons: [ "N" ])
    )
    assert_undetermined report, "cptref-21", ADULT, "same-day 90686 R then N refusals"
    assert_equal 0, report.undetermined_influenza_records
  end

  def test_same_day_cpt_refusal_conflict_uses_the_calendar_date_of_performed_date_time
    n = cpt_refusal("cptref-22", "90686", Date.new(2025, 10, 1), reasons: [ "N" ])
    n["performedDateTime"] = "2025-10-01T08:00:00Z"
    r = cpt_refusal("cptref-22", "90686", Date.new(2025, 10, 1), reasons: [ "R" ])
    r["performedDateTime"] = "2025-10-01T17:30:00Z"
    report = report_for(patient("cptref-22", ADULT_30), n, r)
    assert_undetermined report, "cptref-22", ADULT, "same calendar day N and R with times"
    assert_equal 0, report.undetermined_influenza_records
  end

  def test_same_day_cpt_refusal_conflict_after_period_end_is_plain_absence
    day = Date.new(2026, 1, 1)
    report = report_for(
      patient("cptref-23", ADULT_30),
      cpt_refusal("cptref-23", "90686", day, reasons: [ "N" ]),
      cpt_refusal("cptref-23", "90686", day, reasons: [ "R" ])
    )
    assert_absent report, "cptref-23", ADULT, "same-day N and R after period end"
    assert_equal 0, report.undetermined_influenza_records
  end

  def test_conflicting_cpt_refusals_on_different_days_still_counts_the_n_refusal
    report = report_for(
      patient("cptref-15", ADULT_30),
      cpt_refusal("cptref-15", "90686", Date.new(2025, 10, 1), reasons: [ "N" ]),
      cpt_refusal("cptref-15", "90686", Date.new(2025, 10, 2), reasons: [ "R" ])
    )
    assert_counts true, report, "cptref-15", ADULT, "N refusal on day 1, R on day 2"
  end

  def test_same_day_cpt_refusals_with_different_flu_codes_still_count_when_one_is_n
    day = Date.new(2025, 10, 1)
    report = report_for(
      patient("cptref-16", ADULT_30),
      cpt_refusal("cptref-16", "90686", day, reasons: [ "N" ]),
      cpt_refusal("cptref-16", "90688", day, reasons: [ "R" ])
    )
    assert_counts true, report, "cptref-16", ADULT, "90686 N and 90688 R on same day"
  end

  def test_same_day_cpt_refusal_conflict_does_not_block_a_separate_valid_vaccine
    day = Date.new(2025, 10, 1)
    report = report_for(
      patient("cptref-17", ADULT_30),
      cpt_refusal("cptref-17", "90686", day, reasons: [ "N" ]),
      cpt_refusal("cptref-17", "90686", day, reasons: [ "R" ]),
      immunization("cptref-17", "150", IN_PERIOD)
    )
    assert_counts true, report, "cptref-17", ADULT, "vaccine in window despite same-day CPT conflict"
  end

  # -- Unknown status ---------------------------------------------------------------------

  def test_unknown_or_absent_status_on_dated_cpt_nmi_refusal_is_undetermined
    [ "unknown", :absent, "cancelled", 42 ].each do |status|
      record = with_status(cpt_refusal("cptref-18", "90686", Date.new(2010, 1, 1)), status)
      report = report_for(patient("cptref-18", ADULT_30), record)
      assert_undetermined report, "cptref-18", ADULT, "CPT refusal status #{status.inspect}"
    end
  end

  # -- Regression guards (must pass today) ------------------------------------------------

  def test_immunization_nmi_refusal_still_counts
    report = report_for(patient("cptref-guard-imm", ADULT_30), immunization_refusal("cptref-guard-imm", "150", IN_PERIOD))
    assert_counts true, report, "cptref-guard-imm", ADULT, "Immunization NMI refusal unchanged"
  end

  def test_not_done_flu_cpt_without_refusal_reason_still_does_not_count_or_undetermine
    report = report_for(patient("cptref-guard-node", ADULT_30),
                        procedure("cptref-guard-node", "90686", IN_PERIOD, status: "not-done"))
    assert_absent report, "cptref-guard-node", ADULT, "not-done flu CPT without reason"
    assert_equal 0, report.undetermined_influenza_records
  end

  private

  def report_for(*groups, period: PERIOD)
    Rook::Crs::NationalGpraReport.new(resources: groups.flatten, period: period)
  end

  def patient(id, dob, beneficiary: "01")
    [
      {
        "resourceType" => "Patient", "id" => id, "gender" => "female",
        "birthDate" => dob.iso8601,
        "extension" => [
          { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary },
          { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
        ]
      },
      {
        "resourceType" => "Encounter", "id" => "enc-#{id}", "status" => "finished",
        "class" => { "system" => ACT_CODE, "code" => "AMB" },
        "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => "01" } ] } ],
        "subject" => { "reference" => "Patient/#{id}" },
        "period" => { "start" => "2025-06-01" }
      }
    ]
  end

  def next_seq
    @seq = (@seq || 0) + 1
  end

  def iso(date)
    date.respond_to?(:iso8601) ? date.iso8601 : date
  end

  def immunization(patient_id, code, date, status: "completed", system: CVX)
    resource = {
      "resourceType" => "Immunization", "id" => "imm-#{patient_id}-#{next_seq}",
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "vaccineCode" => { "coding" => [ { "system" => system, "code" => code } ] },
      "status" => status
    }
    resource["occurrenceDateTime"] = iso(date) unless date.nil?
    resource
  end

  def immunization_refusal(patient_id, code, date, reason: "N", reason_system: REFUSAL_REASON)
    resource = immunization(patient_id, code, date, status: "not-done")
    resource["statusReason"] = { "coding" => [ { "system" => reason_system, "code" => reason } ] } if reason
    resource
  end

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

  def cpt_refusal(patient_id, code, date, reasons: %w[N], reason_system: REFUSAL_REASON, status: "not-done",
                  system: CPT)
    resource = procedure(patient_id, code, date, status: status, system: system)
    if reasons
      resource["statusReason"] = {
        "coding" => Array(reasons).map { |reason| { "system" => reason_system, "code" => reason } }
      }
    end
    resource
  end

  def with_codings(resource, system, codes)
    resource["code"] = { "coding" => codes.map { |c| { "system" => system, "code" => c } } }
    resource
  end

  def with_status(resource, status)
    if status == :absent
      resource.delete("status")
    else
      resource["status"] = status
    end
    resource
  end

  def not_done_flu_competitor(patient_id, code, date, status_reason)
    resource = procedure(patient_id, code, date, status: "not-done")
    resource["statusReason"] = status_reason unless status_reason == :absent
    resource
  end

  def flu_gap_reason(report, patient_id, label)
    result = report.influenza_results.fetch(FLU_LABELS.index(label))
    gap = result.care_gaps.find { |g| g.patient.id == patient_id }
    refute_nil gap, "#{patient_id} must have a #{label} care gap"
    gap.reason
  end

  def assert_counts(expected, report, id, label, what)
    assert_equal expected, report.in_numerator?(id, label),
                 "#{what}: expected #{expected ? 'in' : 'NOT in'} the #{label} numerator"
  end

  def assert_undetermined(report, pid, label, what)
    survive(what) { report.influenza_results }
    refute report.in_numerator?(pid, label), "#{what} must not count"
    assert_includes flu_gap_reason(report, pid, label), CANNOT_DETERMINE, what
  end

  def assert_absent(report, pid, label, what)
    survive(what) { report.influenza_results }
    assert report.in_denominator?(pid, label), "precondition: #{pid} in #{label} denominator"
    refute report.in_numerator?(pid, label), "#{what} must not count"
    assert_equal ABSENCE_TEXT, flu_gap_reason(report, pid, label), what
  end

  def survive(what)
    yield
  rescue StandardError => e
    flunk "#{what}: must not raise, raised #{e.class}: #{e.message}"
  end
end
