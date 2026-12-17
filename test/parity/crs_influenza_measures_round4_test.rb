# frozen_string_literal: true

require "test_helper"
require "date"

# rook#256, round 4: the repository owner's three decisions. Threat model:
# honest coding variation, not adversarial input.
#
# 1. Conflicting codings fail closed on every arm (CVX, CPT, POV and
#    contraindication). Within the code system an arm classifies by, a record
#    holding an influenza code and another code that is not influenza is
#    undetermined: never in the numerator, and a "cannot determine" gap.
#    Codings in other systems are ignored, as the CVX arm ignores non-CVX
#    codings; two influenza codes in one system agree and count. A
#    conflicting record outside its window is just absent.
# 2. +subject.type+ is checked on every arm: a flu CPT Procedure or flu ICD-9
#    POV counts only when its subject resolves to the patient. A +type+ other
#    than "Patient", or no +subject+ at all, means the record does not count.
#    No +type+ key still counts. Trio and dental attribution is unchanged.
# 3. Only an active, confirmed Anaphylaxis contraindication counts:
#    clinicalStatus holds at least one coding in the allergyintolerance-
#    clinical system and every coding in that system is "active", and
#    verificationStatus holds at least one coding in the allergyintolerance-
#    verification system and every coding in that system is "confirmed".
#    Anything else is a "no" (the absence text), never "cannot determine", and
#    is not an undetermined record, dated or not. Nothing raises.
#
# Synthetic patients only.
class CrsInfluenzaMeasuresRound4Test < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  CVX = "http://hl7.org/fhir/sid/cvx"
  CPT = "http://www.ama-assn.org/go/cpt"
  ICD9 = "http://hl7.org/fhir/sid/icd-9-cm"
  ICD10 = "http://hl7.org/fhir/sid/icd-10-cm"
  SNOMED = "http://snomed.info/sct"
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  CONTRAINDICATION = "https://terminology.lakeraven.com/CodeSystem/rpms-immunization-contraindication"
  CONDITION_VER = "http://terminology.hl7.org/CodeSystem/condition-ver-status"
  ALLERGY_CLINICAL = "http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical"
  ALLERGY_VER = "http://terminology.hl7.org/CodeSystem/allergyintolerance-verification"
  REFUSAL_REASON = "https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason"

  PEDS = "Influenza 6 months-17"
  ADULT = "Influenza 18+"
  FLU_LABELS = [ PEDS, ADULT ].freeze
  ACCESS = "Dental Access"
  FLUORIDE = "Topical Fluoride"

  ABSENCE_TEXT = "No influenza vaccine, contraindication or NMI refusal documented"
  CANNOT_DETERMINE = "cannot determine"

  # 1984-06-01 -> 2025-01-01 is 14824 days; CRS age 40.
  ADULT_40 = Date.new(1984, 6, 1)
  # 2020-06-01 -> 2025-01-01 is 1675 days; CRS age 4; 55 months.
  CHILD_4 = Date.new(2020, 6, 1)
  # 2015-06-01 -> 2025-01-01: CRS age 9 (every dental denominator).
  AGE_9 = Date.new(2015, 6, 1)

  IN_PERIOD = Date.new(2025, 10, 15)
  PRIOR_SEASON = Date.new(2024, 11, 1)
  CONTRA_DATE = Date.new(2019, 3, 1)
  # A child's contraindication must fall on or after the 2020-06-01 birth date.
  CHILD_CONTRA_DATE = Date.new(2022, 1, 5)
  AFTER_PERIOD = Date.new(2026, 1, 1)
  # In the NMI refusal window (birth..period end) of ADULT_40.
  NMI_DATE = Date.new(2019, 1, 1)
  DENTAL_DATE = Date.new(2025, 5, 5)

  # -- 1. Conflicting codings fail closed on every arm -----------------------

  # CPT arm: CPT 90686 (influenza) beside CPT 90715 (Tdap, not influenza).

  def test_flu_cpt_beside_a_non_flu_cpt_is_undetermined
    record = with_codings(procedure("r4-a", "90686", IN_PERIOD), CPT, %w[90686 90715])
    report = report_for(patient("r4-a", ADULT_40), record)
    assert_undetermined report, "r4-a", ADULT, "Procedure CPT 90686 + 90715 in the window"
  end

  def test_non_flu_cpt_listed_first_beside_a_flu_cpt_is_undetermined
    record = with_codings(procedure("r4-a", "90715", IN_PERIOD), CPT, %w[90715 90686])
    report = report_for(patient("r4-a", ADULT_40), record)
    assert_undetermined report, "r4-a", ADULT, "Procedure CPT 90715 + 90686 in the window"
  end

  def test_conflicting_cpt_for_a_child_is_undetermined
    record = with_codings(procedure("r4-k", "90686", IN_PERIOD), CPT, %w[90686 90715])
    report = report_for(patient("r4-k", CHILD_4), record)
    assert_undetermined report, "r4-k", PEDS, "child: Procedure CPT 90686 + 90715 in the window"
  end

  def test_undated_conflicting_cpt_is_undetermined
    record = with_codings(procedure("r4-a", "90686", nil), CPT, %w[90686 90715])
    report = report_for(patient("r4-a", ADULT_40), record)
    assert_undetermined report, "r4-a", ADULT, "undated Procedure CPT 90686 + 90715"
  end

  def test_conflicting_cpt_in_the_prior_season_is_absent
    record = with_codings(procedure("r4-a", "90686", PRIOR_SEASON), CPT, %w[90686 90715])
    report = report_for(patient("r4-a", ADULT_40), record)
    assert_absent report, "r4-a", ADULT, "Procedure CPT 90686 + 90715 dated #{PRIOR_SEASON}"
  end

  def test_flu_cpt_beside_another_system_or_another_flu_cpt_still_counts
    [
      [ procedure("r4-a", "90686", IN_PERIOD).tap { |r| add_coding(r, SNOMED, "86198006") }, "CPT 90686 + a SNOMED coding" ],
      [ with_codings(procedure("r4-a", "90686", IN_PERIOD), CPT, %w[90686 90688]), "CPT 90686 + CPT 90688" ]
    ].each do |record, what|
      report = report_for(patient("r4-a", ADULT_40), record)
      assert report.in_numerator?("r4-a", ADULT), "Procedure #{what} must count"
    end
  end

  # POV arm: ICD-9 V04.81 (influenza) beside ICD-9 250.00 (not influenza).

  def test_flu_pov_beside_a_non_flu_icd9_is_undetermined
    record = with_codings(pov("r4-a", "V04.81", IN_PERIOD), ICD9, %w[V04.81 250.00])
    report = report_for(patient("r4-a", ADULT_40), record)
    assert_undetermined report, "r4-a", ADULT, "POV ICD-9 V04.81 + 250.00 in the window"
  end

  def test_conflicting_pov_for_a_child_is_undetermined
    record = with_codings(pov("r4-k", "V04.81", IN_PERIOD), ICD9, %w[250.00 V04.81])
    report = report_for(patient("r4-k", CHILD_4), record)
    assert_undetermined report, "r4-k", PEDS, "child: POV ICD-9 250.00 + V04.81 in the window"
  end

  def test_conflicting_pov_in_the_prior_season_is_absent
    record = with_codings(pov("r4-a", "V04.81", PRIOR_SEASON), ICD9, %w[V04.81 250.00])
    report = report_for(patient("r4-a", ADULT_40), record)
    assert_absent report, "r4-a", ADULT, "POV ICD-9 V04.81 + 250.00 dated #{PRIOR_SEASON}"
  end

  def test_refuted_conflicting_pov_is_ignored
    %w[refuted entered-in-error].each do |code|
      record = with_codings(pov("r4-a", "V04.81", IN_PERIOD), ICD9, %w[V04.81 250.00])
      record["verificationStatus"] = { "coding" => [ { "system" => CONDITION_VER, "code" => code } ] }
      report = report_for(patient("r4-a", ADULT_40), record)
      assert_absent report, "r4-a", ADULT, "#{code} POV ICD-9 V04.81 + 250.00"
    end
  end

  def test_flu_pov_beside_another_system_or_another_flu_icd9_still_counts
    [
      [ pov("r4-a", "V04.81", IN_PERIOD).tap { |r| add_coding(r, ICD10, "Z23") }, "ICD-9 V04.81 + ICD-10 Z23" ],
      [ with_codings(pov("r4-a", "V04.8", IN_PERIOD), ICD9, %w[V04.8 V04.81]), "ICD-9 V04.8 + V04.81" ]
    ].each do |record, what|
      report = report_for(patient("r4-a", ADULT_40), record)
      assert report.in_numerator?("r4-a", ADULT), "POV #{what} must count"
    end
  end

  # Contraindication arm: "Anaphylaxis" beside "Anaphylactic Egg Allergy" in
  # the rpms-immunization-contraindication system.

  CONFLICTING_REASON_SHAPES = %i[same_concept two_manifestations two_reactions].freeze

  def test_anaphylaxis_beside_another_contraindication_reason_is_undetermined
    CONFLICTING_REASON_SHAPES.each do |shape|
      record = with_conflicting_reasons(contraindication("r4-a", "88", CONTRA_DATE), shape)
      report = survive(shape) { report_for(patient("r4-a", ADULT_40), record) }
      assert_undetermined report, "r4-a", ADULT, "active confirmed contraindication, Anaphylaxis + egg allergy (#{shape})"
    end
  end

  def test_conflicting_contraindication_for_a_child_is_undetermined
    record = with_conflicting_reasons(contraindication("r4-k", "88", CHILD_CONTRA_DATE), :two_manifestations)
    report = report_for(patient("r4-k", CHILD_4), record)
    assert_undetermined report, "r4-k", PEDS, "child: contraindication, Anaphylaxis + egg allergy"
  end

  def test_conflicting_contraindication_that_is_not_active_and_confirmed_is_absent
    [
      [ { clinical: %w[inactive] }, "inactive" ],
      [ { verification: %w[unconfirmed] }, "unconfirmed" ]
    ].each do |options, what|
      CONFLICTING_REASON_SHAPES.each do |shape|
        record = with_conflicting_reasons(contraindication("r4-a", "88", CONTRA_DATE, **options), shape)
        report = survive("#{what} #{shape}") { report_for(patient("r4-a", ADULT_40), record) }
        assert_absent report, "r4-a", ADULT, "#{what} contraindication, Anaphylaxis + egg allergy (#{shape})"
      end
    end
  end

  def test_conflicting_contraindication_after_the_period_end_is_absent
    record = with_conflicting_reasons(contraindication("r4-a", "88", AFTER_PERIOD), :two_manifestations)
    report = report_for(patient("r4-a", ADULT_40), record)
    assert_absent report, "r4-a", ADULT, "contraindication, Anaphylaxis + egg allergy, dated #{AFTER_PERIOD}"
  end

  # -- 2. subject.type is checked on every arm ------------------------------

  NON_PATIENT_TYPES = %w[Group Practitioner].freeze

  def flu_subject_records(pid, date)
    { "Procedure (flu CPT)" => procedure(pid, "90686", date), "Condition (flu POV)" => pov(pid, "V04.81", date) }
  end

  def test_flu_cpt_and_pov_with_a_non_patient_subject_type_do_not_count
    NON_PATIENT_TYPES.each do |type|
      flu_subject_records("r4-a", IN_PERIOD).each do |what, record|
        record["subject"] = { "type" => type, "reference" => "Patient/r4-a" }
        report = report_for(patient("r4-a", ADULT_40), record)
        assert_absent report, "r4-a", ADULT, "#{what}, subject type #{type}, reference Patient/r4-a"
      end
    end
  end

  def test_flu_cpt_and_pov_with_a_non_patient_subject_type_do_not_count_for_a_child
    flu_subject_records("r4-k", IN_PERIOD).each do |what, record|
      record["subject"] = { "type" => "Group", "reference" => "Patient/r4-k" }
      report = report_for(patient("r4-k", CHILD_4), record)
      assert_absent report, "r4-k", PEDS, "child: #{what}, subject type Group, reference Patient/r4-k"
    end
  end

  def test_undated_flu_cpt_and_pov_with_a_non_patient_subject_type_are_not_undetermined
    NON_PATIENT_TYPES.each do |type|
      records = flu_subject_records("r4-a", nil).values
      records.each { |r| r["subject"] = { "type" => type, "reference" => "Patient/r4-a" } }
      report = report_for(patient("r4-a", ADULT_40), records)
      assert_equal 0, report.undetermined_influenza_records, "undated flu CPT and POV, subject type #{type}"
      assert_absent report, "r4-a", ADULT, "undated flu CPT and POV, subject type #{type}"
    end
  end

  def test_flu_cpt_and_pov_with_a_patient_subject_type_or_no_type_still_count
    [ { "type" => "Patient", "reference" => "Patient/r4-a" }, { "reference" => "Patient/r4-a" } ].each do |subject|
      flu_subject_records("r4-a", IN_PERIOD).each do |what, record|
        record["subject"] = subject
        report = report_for(patient("r4-a", ADULT_40), record)
        assert report.in_numerator?("r4-a", ADULT), "#{what}, subject #{subject.inspect} must count"
      end
    end
  end

  def test_flu_cpt_and_pov_with_no_subject_do_not_count
    flu_subject_records("r4-a", IN_PERIOD).each do |what, record|
      record["patient"] = record.delete("subject")
      report = report_for(patient("r4-a", ADULT_40), record)
      assert_absent report, "r4-a", ADULT, "#{what} with only a patient key"
    end
  end

  def test_dental_attribution_of_a_non_patient_subject_type_is_unchanged
    NON_PATIENT_TYPES.each do |type|
      record = pov("r4-d", "Z29.3", DENTAL_DATE, system: ICD10)
      record["subject"] = { "type" => type, "reference" => "Patient/r4-d" }
      report = report_for(patient("r4-d", AGE_9), record)
      assert report.in_numerator?("r4-d", FLUORIDE), "dental POV, subject type #{type}: counts as before round 4"
      assert report.in_numerator?("r4-d", ACCESS), "dental POV, subject type #{type}: counts as before round 4"
    end
  end

  # -- 3. Only an active, confirmed contraindication counts -----------------

  def test_active_confirmed_anaphylaxis_contraindication_counts
    report = report_for(patient("r4-a", ADULT_40), contraindication("r4-a", "88", CONTRA_DATE),
                        patient("r4-k", CHILD_4), contraindication("r4-k", "88", CHILD_CONTRA_DATE))
    assert report.in_numerator?("r4-a", ADULT), "active, confirmed Anaphylaxis contraindication"
    assert report.in_numerator?("r4-k", PEDS), "child: active, confirmed Anaphylaxis contraindication"
  end

  NOT_ACTIVE_CLINICAL_STATUSES = {
    "absent" => :absent,
    "inactive" => { "coding" => [ { "system" => ALLERGY_CLINICAL, "code" => "inactive" } ] },
    "resolved" => { "coding" => [ { "system" => ALLERGY_CLINICAL, "code" => "resolved" } ] },
    "active plus inactive" => {
      "coding" => [ { "system" => ALLERGY_CLINICAL, "code" => "active" }, { "system" => ALLERGY_CLINICAL, "code" => "inactive" } ]
    },
    "active with no system" => { "coding" => [ { "code" => "active" } ] },
    "active in another system" => { "coding" => [ { "system" => SNOMED, "code" => "active" } ] },
    "text only" => { "text" => "active" },
    "String active" => "active"
  }.freeze

  NOT_CONFIRMED_VERIFICATION_STATUSES = {
    "absent" => :absent,
    "unconfirmed" => { "coding" => [ { "system" => ALLERGY_VER, "code" => "unconfirmed" } ] },
    "refuted" => { "coding" => [ { "system" => ALLERGY_VER, "code" => "refuted" } ] },
    "entered-in-error" => { "coding" => [ { "system" => ALLERGY_VER, "code" => "entered-in-error" } ] },
    "confirmed plus unconfirmed" => {
      "coding" => [ { "system" => ALLERGY_VER, "code" => "confirmed" }, { "system" => ALLERGY_VER, "code" => "unconfirmed" } ]
    },
    "confirmed with no system" => { "coding" => [ { "code" => "confirmed" } ] },
    "text only" => { "text" => "confirmed" },
    "String confirmed" => "confirmed"
  }.freeze

  def self.slug(text) = text.downcase.gsub(/[^a-z0-9]+/, "_")

  NOT_ACTIVE_CLINICAL_STATUSES.each do |shape, value|
    define_method("test_contraindication_with_clinical_status_#{slug(shape)}_is_a_no") do
      assert_not_active_and_confirmed_is_a_no("clinicalStatus", shape, value)
    end
  end

  NOT_CONFIRMED_VERIFICATION_STATUSES.each do |shape, value|
    define_method("test_contraindication_with_verification_status_#{slug(shape)}_is_a_no") do
      assert_not_active_and_confirmed_is_a_no("verificationStatus", shape, value)
    end
  end

  def test_inactive_contraindication_is_a_no_for_a_child
    record = contraindication("r4-k", "88", CHILD_CONTRA_DATE, clinical: %w[inactive])
    report = report_for(patient("r4-k", CHILD_4), record)
    assert_absent report, "r4-k", PEDS, "child: inactive Anaphylaxis contraindication"
  end

  def test_undated_contraindication_that_is_not_active_and_confirmed_is_a_no
    [
      [ "clinicalStatus", "absent", :absent ], [ "clinicalStatus", "inactive", NOT_ACTIVE_CLINICAL_STATUSES["inactive"] ],
      [ "clinicalStatus", "String active", "active" ],
      [ "verificationStatus", "absent", :absent ],
      [ "verificationStatus", "unconfirmed", NOT_CONFIRMED_VERIFICATION_STATUSES["unconfirmed"] ],
      [ "verificationStatus", "String confirmed", "confirmed" ]
    ].each do |key, shape, value|
      what = "undated contraindication, #{key} #{shape}"
      record = with_status(contraindication("r4-a", "88", nil), key, value)
      report = survive(what) { report_for(patient("r4-a", ADULT_40), record) }
      assert_equal 0, survive(what) { report.undetermined_influenza_records }, "#{what}: not undetermined"
      assert_absent report, "r4-a", ADULT, what
    end
  end

  def test_undated_active_confirmed_contraindication_stays_undetermined
    report = report_for(patient("r4-a", ADULT_40), contraindication("r4-a", "88", nil))
    assert_equal 1, report.undetermined_influenza_records
    assert_undetermined report, "r4-a", ADULT, "undated active, confirmed Anaphylaxis contraindication"
  end

  # -- Round-4 re-gate: unknown status plus conflicting CVX codings ---------
  #
  # An Immunization whose status is unknown ("unknown", absent, or outside
  # the FHIR R4 value set) and whose CVX codings conflict (CVX 141, influenza,
  # beside CVX 03, MMR) is undetermined when dated in its window, as the CPT
  # arm already treats an unknown-status Procedure with conflicting CPT.
  # Out of its window it stays a "no"; undated it is undetermined (rook#275).

  UNKNOWN_STATUSES = { "unknown" => "unknown", "absent" => :absent, "bogus" => "bogus" }.freeze
  CONFLICTING_CVX = %w[141 03].freeze

  def test_unknown_status_immunization_with_conflicting_cvx_in_the_window_is_undetermined
    UNKNOWN_STATUSES.each do |what, status|
      record = with_cvx_codings(with_status(immunization("r4-u", "141", IN_PERIOD), "status", status), CONFLICTING_CVX)
      report = report_for(patient("r4-u", ADULT_40), record)
      assert_undetermined report, "r4-u", ADULT, "Immunization status #{what}, CVX 141 + 03, dated #{IN_PERIOD}"
    end
  end

  def test_unknown_status_immunization_with_conflicting_cvx_for_a_child_is_undetermined
    record = with_cvx_codings(immunization("r4-uk", "141", IN_PERIOD, status: "unknown"), CONFLICTING_CVX)
    report = report_for(patient("r4-uk", CHILD_4), record)
    assert_undetermined report, "r4-uk", PEDS, "child: Immunization status unknown, CVX 141 + 03, dated #{IN_PERIOD}"
  end

  def test_unknown_status_nmi_immunization_with_conflicting_cvx_in_the_history_window_is_undetermined
    UNKNOWN_STATUSES.each do |what, status|
      record = with_cvx_codings(with_status(refusal("r4-n", "141", NMI_DATE), "status", status), CONFLICTING_CVX)
      report = report_for(patient("r4-n", ADULT_40), record)
      assert_undetermined report, "r4-n", ADULT, "NMI-reason Immunization status #{what}, CVX 141 + 03, dated #{NMI_DATE}"
    end
  end

  # Guard: the CPT arm already gives "cannot determine" for this shape.
  def test_unknown_status_procedure_with_conflicting_cpt_in_the_window_is_undetermined
    record = with_codings(procedure("r4-c", "90686", IN_PERIOD), CPT, %w[90686 90715])
    record["status"] = "unknown"
    report = report_for(patient("r4-c", ADULT_40), record)
    assert_undetermined report, "r4-c", ADULT, "Procedure status unknown, CPT 90686 + 90715 in the window"
  end

  # Guard: the fix must not widen the window rule.
  # An undated record is undetermined instead (rook#275), covered below.
  def test_out_of_window_unknown_status_immunization_with_conflicting_cvx_is_a_no
    [ [ PRIOR_SEASON, "dated #{PRIOR_SEASON}" ], [ AFTER_PERIOD, "dated #{AFTER_PERIOD}" ] ].each do |date, dated|
      UNKNOWN_STATUSES.each do |what, status|
        record = with_cvx_codings(with_status(immunization("r4-o", "141", date), "status", status), CONFLICTING_CVX)
        report = report_for(patient("r4-o", ADULT_40), record)
        label = "Immunization status #{what}, CVX 141 + 03, #{dated}"
        assert_equal 0, report.undetermined_influenza_records, "#{label}: not undetermined"
        assert_absent report, "r4-o", ADULT, label
      end
    end
  end

  # rook#275: with no parseable date the record could fall in the window, so
  # it is "cannot determine"; undetermined_influenza_records does not count it.
  def test_undated_unknown_status_immunization_with_conflicting_cvx_is_undetermined_not_counted
    UNKNOWN_STATUSES.each do |what, status|
      record = with_cvx_codings(with_status(immunization("r4-d", "141", nil), "status", status), CONFLICTING_CVX)
      report = report_for(patient("r4-d", ADULT_40), record)
      label = "Immunization status #{what}, CVX 141 + 03, undated"
      assert_undetermined report, "r4-d", ADULT, label
      assert_equal 0, report.undetermined_influenza_records, "#{label}: not counted"
    end
  end

  # -- Round-4 re-gate: status codings outside the HL7 systems --------------
  #
  # "Active and confirmed" holds for every coding of the status concept,
  # whatever its system; at least one coding must still be in the HL7
  # allergyintolerance-clinical / -verification system.

  OUTSIDE_SYSTEM_STATUSES = {
    [ "verificationStatus", "confirmed plus entered-in-error with no system" ] => {
      "coding" => [ { "system" => ALLERGY_VER, "code" => "confirmed" }, { "code" => "entered-in-error" } ]
    },
    [ "verificationStatus", "confirmed plus refuted in condition-ver-status" ] => {
      "coding" => [ { "system" => ALLERGY_VER, "code" => "confirmed" }, { "system" => CONDITION_VER, "code" => "refuted" } ]
    },
    [ "clinicalStatus", "active plus inactive with no system" ] => {
      "coding" => [ { "system" => ALLERGY_CLINICAL, "code" => "active" }, { "code" => "inactive" } ]
    }
  }.freeze

  OUTSIDE_SYSTEM_STATUSES.each do |(key, shape), value|
    define_method("test_contraindication_with_#{slug(key)}_#{slug(shape)}_is_a_no") do
      assert_not_active_and_confirmed_is_a_no(key, shape, value)
    end
  end

  def test_contraindication_with_an_agreeing_active_coding_in_another_system_still_counts
    record = with_status(contraindication("r4-a", "88", CONTRA_DATE), "clinicalStatus", {
                           "coding" => [ { "system" => ALLERGY_CLINICAL, "code" => "active" },
                                         { "system" => "http://example.org/x", "code" => "active" } ]
                         })
    report = report_for(patient("r4-a", ADULT_40), record)
    assert report.in_numerator?("r4-a", ADULT), "active (HL7) + active (example.org) contraindication must count"
  end

  private

  def assert_not_active_and_confirmed_is_a_no(key, shape, value)
    what = "Anaphylaxis contraindication, #{key} #{shape}"
    record = with_status(contraindication("r4-a", "88", CONTRA_DATE), key, value)
    report = survive(what) { report_for(patient("r4-a", ADULT_40), record) }
    survive(what) { report.influenza_results }
    assert_equal 0, survive(what) { report.undetermined_influenza_records }, "#{what}: not undetermined"
    assert_absent report, "r4-a", ADULT, what
  end

  # Not in the numerator, and the gap says "cannot determine" (round 3's form).
  def assert_undetermined(report, pid, label, what)
    survive(what) { report.influenza_results }
    refute report.in_numerator?(pid, label), "#{what} must not count"
    assert_includes flu_gap_reason(report, pid, label), CANNOT_DETERMINE, what
  end

  # Not in the numerator, and the gap is the absence text (a "no").
  def assert_absent(report, pid, label, what)
    survive(what) { report.influenza_results }
    assert report.in_denominator?(pid, label), "precondition: #{pid} in the #{label} denominator"
    refute report.in_numerator?(pid, label), "#{what} must not count"
    assert_equal ABSENCE_TEXT, flu_gap_reason(report, pid, label), what
  end

  def survive(what)
    yield
  rescue StandardError => e
    flunk "#{what}: must not raise, raised #{e.class}: #{e.message}"
  end

  def report_for(*groups, period: PERIOD)
    Rook::Crs::NationalGpraReport.new(resources: groups.flatten, period: period)
  end

  def flu_gap_reason(report, patient_id, label)
    result = report.influenza_results.fetch(FLU_LABELS.index(label))
    gap = result.care_gaps.find { |g| g.patient.id == patient_id }
    refute_nil gap, "#{patient_id} must have a #{label} care gap"
    gap.reason
  end

  def bare_patient(id, dob)
    {
      "resourceType" => "Patient", "id" => id, "gender" => "female",
      "birthDate" => dob.iso8601,
      "extension" => [
        { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
        { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
      ]
    }
  end

  # User Population: beneficiary 01, GPRA community, one AMB visit.
  def patient(id, dob)
    [
      bare_patient(id, dob),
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

  # Replaces +code+ with one coding per entry of +codes+ in +system+.
  def with_codings(resource, system, codes)
    resource["code"] = { "coding" => codes.map { |code| { "system" => system, "code" => code } } }
    resource
  end

  def add_coding(resource, system, code)
    resource["code"]["coding"] << { "system" => system, "code" => code }
    resource
  end

  # Sets +key+ to +value+, or removes it for :absent.
  def with_status(resource, key, value)
    if value == :absent
      resource.delete(key)
    else
      resource[key] = value
    end
    resource
  end

  # Gives the contraindication the reasons "Anaphylaxis" and "Anaphylactic Egg
  # Allergy": in one manifestation concept, in two manifestations of one
  # reaction, or in two reactions.
  def with_conflicting_reasons(resource, shape)
    anaphylaxis = { "system" => CONTRAINDICATION, "code" => "Anaphylaxis" }
    egg = { "system" => CONTRAINDICATION, "code" => "Anaphylactic Egg Allergy" }
    resource["reaction"] =
      case shape
      when :same_concept then [ { "manifestation" => [ { "coding" => [ anaphylaxis, egg ] } ] } ]
      when :two_manifestations then [ { "manifestation" => [ { "coding" => [ anaphylaxis ] }, { "coding" => [ egg ] } ] } ]
      when :two_reactions
        [ { "manifestation" => [ { "coding" => [ anaphylaxis ] } ] }, { "manifestation" => [ { "coding" => [ egg ] } ] } ]
      end
    resource
  end

  # Immunization-package contraindication: an AllergyIntolerance whose code is
  # the contraindicated vaccine and whose reaction manifestation is the
  # reason. Active and confirmed by default; +clinical+ / +verification+ nil
  # leaves that status out.
  def contraindication(patient_id, cvx, date, clinical: %w[active], verification: %w[confirmed])
    resource = {
      "resourceType" => "AllergyIntolerance", "id" => "ai-#{patient_id}-#{next_seq}",
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "code" => { "coding" => [ { "system" => CVX, "code" => cvx } ] },
      "reaction" => [ { "manifestation" => [ { "coding" => [ { "system" => CONTRAINDICATION, "code" => "Anaphylaxis" } ] } ] } ]
    }
    resource["clinicalStatus"] = status_concept(ALLERGY_CLINICAL, clinical) if clinical
    resource["verificationStatus"] = status_concept(ALLERGY_VER, verification) if verification
    resource["recordedDate"] = iso(date) unless date.nil?
    resource
  end

  def status_concept(system, codes)
    { "coding" => Array(codes).map { |code| { "system" => system, "code" => code } } }
  end

  def immunization(patient_id, code, date, status: "completed")
    resource = {
      "resourceType" => "Immunization", "id" => "imm-#{patient_id}-#{next_seq}", "status" => status,
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "vaccineCode" => { "coding" => [ { "system" => CVX, "code" => code } ] }
    }
    resource["occurrenceDateTime"] = iso(date) unless date.nil?
    resource
  end

  # A not-done Immunization with pcc-refusal-reason N (NOT MEDICALLY INDICATED).
  def refusal(patient_id, code, date)
    resource = immunization(patient_id, code, date, status: "not-done")
    resource["statusReason"] = { "coding" => [ { "system" => REFUSAL_REASON, "code" => "N" } ] }
    resource
  end

  # Replaces +vaccineCode+ with one CVX coding per entry of +codes+.
  def with_cvx_codings(resource, codes)
    resource["vaccineCode"] = { "coding" => codes.map { |code| { "system" => CVX, "code" => code } } }
    resource
  end

  def procedure(patient_id, code, date)
    resource = {
      "resourceType" => "Procedure", "id" => "proc-#{patient_id}-#{next_seq}", "status" => "completed",
      "code" => { "coding" => [ { "system" => CPT, "code" => code } ] },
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
end
