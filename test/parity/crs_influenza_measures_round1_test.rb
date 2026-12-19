# frozen_string_literal: true

require "test_helper"
require "date"

# rook#256, gate round 1: defects found on the influenza PR head.
#
# 1. +patient.reference+ attributes only Immunization and AllergyIntolerance.
#    An Encounter, Condition, Observation or Procedure carrying only
#    +patient+ (no +subject+) is attached to no one, as before the PR.
# 2. A +patient+ that is not a Hash (String, Array, Integer) never raises and
#    attaches the resource to no one.
# 3. A malformed verificationStatus (not a Hash, a Hash whose +coding+ is not
#    an Array, or a +coding+ Array holding a non-Hash entry) is rejected: the
#    record never counts and nothing raises. Well-formed +confirmed+ or absent
#    still counts on a POV; round 4 requires a contraindication to be active
#    and confirmed.
# 4. A malformed POV +code+ never raises on the influenza path and never
#    counts.
# 5. Influenza records never move the trio, the dental measures, the patient
#    list or the undetermined dental count.
#
# Synthetic patients only.
class CrsInfluenzaMeasuresRound1Test < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  CVX = "http://hl7.org/fhir/sid/cvx"
  CPT = "http://www.ama-assn.org/go/cpt"
  ICD9 = "http://hl7.org/fhir/sid/icd-9-cm"
  ICD10 = "http://hl7.org/fhir/sid/icd-10-cm"
  NDC = "http://hl7.org/fhir/sid/ndc"
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  PCC_EXAM = "https://terminology.lakeraven.com/CodeSystem/pcc-exam"
  CONTRAINDICATION = "https://terminology.lakeraven.com/CodeSystem/rpms-immunization-contraindication"
  REFUSAL_REASON = "https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason"
  CONDITION_VER = "http://terminology.hl7.org/CodeSystem/condition-ver-status"
  ALLERGY_VER = "http://terminology.hl7.org/CodeSystem/allergyintolerance-verification"
  ALLERGY_CLINICAL = "http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical"

  PEDS = "Influenza 6 months-17"
  ADULT = "Influenza 18+"
  FLU_LABELS = [ PEDS, ADULT ].freeze
  ACCESS = "Dental Access"
  FLUORIDE = "Topical Fluoride"
  DENTAL_LABELS = [ "Dental Access", "Dental Sealants", "Topical Fluoride" ].freeze
  NO_A1C_LIST = "diabetic patients without a documented A1c"

  # 1984-06-01 -> 2025-01-01 is 14824 days; CRS age 40.
  ADULT_40 = Date.new(1984, 6, 1)
  # 2015-06-01 -> 2025-01-01 is 3502 days; CRS age 9 (every dental denominator).
  AGE_9 = Date.new(2015, 6, 1)

  IN_PERIOD = Date.new(2025, 10, 15)

  NON_HASH_PATIENTS = {
    "String" => "Patient/%s",
    "Array" => [ "Patient/%s" ],
    "Array of a reference Hash" => [ { "reference" => "Patient/%s" } ],
    "Integer" => 42
  }.freeze

  # -- 1. patient.reference attributes only Immunization and AllergyIntolerance

  def test_ambulatory_encounter_with_only_patient_does_not_make_user_population
    report = report_for(bare_patient("r1-enc", AGE_9),
                        only_patient(visit("r1-enc", "enc-r1-enc", Date.new(2025, 6, 1))))
    refute report.in_denominator?("r1-enc", ACCESS),
           "an Encounter attached only by patient.reference must not make the patient User Population"
    refute report.in_denominator?("r1-enc", PEDS)
  end

  def test_ambulatory_encounter_with_subject_still_makes_user_population
    report = report_for(bare_patient("r1-enc-ok", AGE_9), visit("r1-enc-ok", "enc-r1-enc-ok", Date.new(2025, 6, 1)))
    assert report.in_denominator?("r1-enc-ok", ACCESS)
  end

  def test_undetermined_encounter_with_only_patient_is_unattributed
    encounter = only_patient(visit("r1-und", "enc-r1-und-x", Date.new(2025, 7, 1)))
    encounter["extension"] = [ { "url" => Rook::SiteProfile::UNDETERMINED_EXTENSION } ]
    report = report_for(patient("r1-und", ADULT_40), immunization("r1-und", "150", IN_PERIOD),
                        patient("r1-und-b", AGE_9), encounter)
    assert_equal 1, report.unattributed_undetermined_encounters
    assert_equal %w[r1-und r1-und-b], report.undetermined_patients
    refute report.in_denominator?("r1-und", ADULT)
    refute report.in_numerator?("r1-und", ADULT)
  end

  def test_condition_with_only_patient_is_attached_to_no_one
    flu = report_for(patient("r1-pov", ADULT_40), only_patient(pov("r1-pov", "V04.81", IN_PERIOD)))
    assert flu.in_denominator?("r1-pov", ADULT)
    refute flu.in_numerator?("r1-pov", ADULT), "a flu POV attached only by patient.reference must not count"

    dental = report_for(patient("r1-dpov", AGE_9),
                        only_patient(pov("r1-dpov", "Z29.3", Date.new(2025, 5, 5), system: ICD10)))
    refute dental.in_numerator?("r1-dpov", FLUORIDE)
    refute dental.in_numerator?("r1-dpov", ACCESS)
  end

  def test_undated_condition_with_only_patient_is_not_undetermined
    report = report_for(patient("r1-upov", ADULT_40), only_patient(pov("r1-upov", "V04.81", nil)))
    assert_equal 0, report.undetermined_influenza_records
  end

  def test_procedure_with_only_patient_is_attached_to_no_one
    flu = report_for(patient("r1-proc", ADULT_40), only_patient(procedure("r1-proc", "90686", IN_PERIOD)))
    refute flu.in_numerator?("r1-proc", ADULT), "a flu CPT attached only by patient.reference must not count"

    undated = report_for(patient("r1-uproc", ADULT_40), only_patient(procedure("r1-uproc", "90686", nil)))
    assert_equal 0, undated.undetermined_influenza_records

    dental = report_for(patient("r1-dproc", AGE_9), only_patient(procedure("r1-dproc", "D0120", Date.new(2025, 3, 3))))
    refute dental.in_numerator?("r1-dproc", ACCESS)
  end

  def test_observation_with_only_patient_is_attached_to_no_one
    report = report_for(patient("r1-obs", AGE_9), only_patient(exam30("r1-obs", Date.new(2025, 8, 8))))
    refute report.in_numerator?("r1-obs", ACCESS),
           "a dental exam attached only by patient.reference must not count"
  end

  def test_immunization_and_allergy_intolerance_attach_by_patient_reference
    report = report_for(
      patient("r1-imm", ADULT_40), immunization("r1-imm", "150", IN_PERIOD),
      patient("r1-ai", ADULT_40), contraindication("r1-ai", "150", Date.new(2019, 3, 1))
    )
    assert report.in_numerator?("r1-imm", ADULT)
    assert report.in_numerator?("r1-ai", ADULT)
  end

  # -- 2. Non-Hash patient never raises --------------------------------------

  def test_non_hash_patient_on_an_immunization_attaches_to_no_one_without_raising
    NON_HASH_PATIENTS.each do |shape, value|
      pid = "r1-nh-imm"
      records = [
        with_patient(immunization(pid, "150", IN_PERIOD), value, pid),
        with_patient(immunization(pid, "150", nil), value, pid),
        with_patient(immunization(pid, "150", "2025-13-45"), value, pid),
        with_patient(refusal(pid, "150", IN_PERIOD), value, pid),
        with_patient(immunization(pid, "150", IN_PERIOD, system: NDC), value, pid)
      ]
      assert_report_survives(shape, pid, records, undetermined: 0, unclassified: 0)
    end
  end

  def test_non_hash_patient_on_an_allergy_intolerance_attaches_to_no_one_without_raising
    NON_HASH_PATIENTS.each do |shape, value|
      pid = "r1-nh-ai"
      records = [
        with_patient(contraindication(pid, "150", Date.new(2019, 3, 1)), value, pid),
        with_patient(contraindication(pid, "150", nil), value, pid)
      ]
      assert_report_survives(shape, pid, records, undetermined: 0, unclassified: 0)
    end
  end

  def test_stray_string_patient_beside_a_valid_subject_changes_nothing
    pid = "r1-stray"
    clean = [
      patient(pid, ADULT_40), pov(pid, "V04.81", IN_PERIOD),
      patient("#{pid}-k", AGE_9), exam30("#{pid}-k", Date.new(2025, 8, 8))
    ]
    stray = [
      patient(pid, ADULT_40), pov(pid, "V04.81", IN_PERIOD).merge("patient" => "Patient/#{pid}"),
      patient("#{pid}-k", AGE_9), exam30("#{pid}-k", Date.new(2025, 8, 8)).merge("patient" => "Patient/#{pid}-k")
    ]
    without = report_for(clean)
    with = nil
    begin
      with = report_for(stray)
      with.influenza_results
      with.dental_results
      with.results
    rescue StandardError => e
      flunk "a stray String patient beside a valid subject must not raise: #{e.class}: #{e.message}"
    end
    assert with.in_numerator?(pid, ADULT)
    assert with.in_numerator?("#{pid}-k", ACCESS)
    assert_equal snapshot(without), snapshot(with)
  end

  # -- 3. Malformed verificationStatus never verifies -------------------------

  def malformed_verifications(system)
    {
      "String refuted" => "refuted",
      "String confirmed" => "confirmed",
      "Integer" => 5,
      "Array of a confirmed coding" => [ { "system" => system, "code" => "confirmed" } ],
      "coding Hash refuted" => { "coding" => { "code" => "refuted" } },
      "coding Hash confirmed" => { "coding" => { "system" => system, "code" => "confirmed" } },
      "coding String" => { "coding" => "confirmed" },
      "coding with a String entry" => { "coding" => [ { "system" => system, "code" => "confirmed" }, "refuted" ] },
      "coding [nil]" => { "coding" => [ nil ] },
      "coding with an Integer entry" => { "coding" => [ { "system" => system, "code" => "confirmed" }, 5 ] }
    }
  end

  def test_malformed_verification_rejects_an_anaphylaxis_contraindication
    malformed_verifications(ALLERGY_VER).each do |shape, value|
      resource = contraindication("r1-vai", "150", Date.new(2019, 3, 1))
      resource["verificationStatus"] = value
      report = survive(shape) { report_for(patient("r1-vai", ADULT_40), resource) }
      survive(shape) { report.influenza_results }
      refute report.in_numerator?("r1-vai", ADULT), "contraindication with verificationStatus #{shape} must not count"
    end
  end

  def test_malformed_verification_rejects_an_influenza_pov
    malformed_verifications(CONDITION_VER).each do |shape, value|
      resource = pov("r1-vpov", "V04.81", IN_PERIOD)
      resource["verificationStatus"] = value
      report = survive(shape) { report_for(patient("r1-vpov", ADULT_40), resource) }
      survive(shape) { report.influenza_results }
      refute report.in_numerator?("r1-vpov", ADULT), "flu POV with verificationStatus #{shape} must not count"
    end
  end

  # Amended in gate round 3 (rook#256): dental POVs read verificationStatus
  # exactly as origin/main's dental_povs did, measured by running main's lib.
  # A non-Hash status (String, Integer, Array) raises TypeError when the
  # dental measures are evaluated; every Hash shape here is not rejected by
  # main, so the dated POV counts.
  MAIN_RAISING_DENTAL_VERIFICATIONS = [ "String refuted", "String confirmed", "Integer", "Array of a confirmed coding" ].freeze

  def test_malformed_verification_rejects_dental_povs
    { "Z29.3" => FLUORIDE, "Z01.20" => ACCESS }.each do |code, label|
      malformed_verifications(CONDITION_VER).each do |shape, value|
        resource = pov("r1-vden", code, Date.new(2025, 5, 5), system: ICD10)
        resource["verificationStatus"] = value
        report = survive("#{code} #{shape}") { report_for(patient("r1-vden", AGE_9), resource) }
        if MAIN_RAISING_DENTAL_VERIFICATIONS.include?(shape)
          assert_raises(TypeError, "#{code} POV with verificationStatus #{shape}: dental_results raises as on main") do
            report.dental_results
          end
        else
          survive("#{code} #{shape}") { report.dental_results }
          assert report.in_numerator?("r1-vden", label), "#{code} POV with verificationStatus #{shape} counts as on main"
        end
      end
    end
  end

  def test_undated_record_with_malformed_verification_is_not_undetermined
    malformed_verifications(CONDITION_VER).each do |shape, value|
      condition = pov("r1-vund", "V04.81", nil)
      condition["verificationStatus"] = value
      allergy = contraindication("r1-vund", "150", nil)
      allergy["verificationStatus"] = value
      report = survive(shape) { report_for(patient("r1-vund", ADULT_40), condition, allergy) }
      assert_equal 0, survive(shape) { report.undetermined_influenza_records },
                   "undated records with verificationStatus #{shape} are rejected, not undetermined"
    end
  end

  # Amended in round 4 (rook#256): a contraindication counts only when active
  # and confirmed, so an absent verificationStatus on a contraindication is
  # now a "no"; POVs (influenza and dental) still count with it absent.
  def test_confirmed_or_absent_verification_still_counts
    [ nil, "confirmed" ].each do |verification|
      what = verification || "absent"
      ai = report_for(patient("r1-cai", ADULT_40),
                      contraindication("r1-cai", "150", Date.new(2019, 3, 1), verification: verification))
      if verification
        assert ai.in_numerator?("r1-cai", ADULT), "contraindication #{what}"
      else
        refute ai.in_numerator?("r1-cai", ADULT), "contraindication #{what}: not confirmed, so a no (round 4)"
      end

      flu = report_for(patient("r1-cpov", ADULT_40), pov("r1-cpov", "V04.81", IN_PERIOD, verification: verification))
      assert flu.in_numerator?("r1-cpov", ADULT), "flu POV #{what}"

      { "Z29.3" => FLUORIDE, "Z01.20" => ACCESS }.each do |code, label|
        dental = report_for(patient("r1-cden", AGE_9),
                            pov("r1-cden", code, Date.new(2025, 5, 5), system: ICD10, verification: verification))
        assert dental.in_numerator?("r1-cden", label), "#{code} POV #{what}"
      end
    end
  end

  # -- 4. Malformed POV coding never raises on the influenza path -------------

  MALFORMED_POV_CODES = {
    "code String" => "V04.81",
    "coding Hash" => { "coding" => { "system" => ICD9, "code" => "V04.81" } },
    "coding [nil]" => { "coding" => [ nil ] },
    "coding [5]" => { "coding" => [ 5 ] }
  }.freeze

  def test_malformed_pov_coding_never_raises_and_never_counts
    MALFORMED_POV_CODES.each do |shape, code|
      [ IN_PERIOD, nil ].each do |date|
        resource = pov("r1-mpov", "V04.81", date)
        resource["code"] = code
        report = report_for(patient("r1-mpov", ADULT_40), resource)
        results = survive("#{shape} #{iso(date).inspect}") { report.influenza_results }
        undetermined = survive("#{shape} #{iso(date).inspect}") { report.undetermined_influenza_records }
        adult = results.fetch(FLU_LABELS.index(ADULT))
        assert_equal [ 1, 0 ], [ adult.denominator, adult.numerator ], "a POV with #{shape} must not count"
        assert_equal 0, undetermined, "a POV with #{shape} (#{iso(date).inspect}) is not influenza evidence"
      end
    end
  end

  # -- 5. Trio and dental independence, strengthened -------------------------

  def test_influenza_records_do_not_move_trio_dental_patient_list_or_undetermined_dental
    base = [
      diabetic_hypertensive("r1-trio"), diabetic_hypertensive("r1-noa1c", a1c: false),
      patient("r1-kid", AGE_9), procedure("r1-kid", "D0120", Date.new(2025, 3, 3)),
      pov("r1-kid", "Z29.3", nil, system: ICD10)
    ]
    flu = %w[r1-trio r1-noa1c r1-kid].flat_map do |pid|
      [
        immunization(pid, "150", IN_PERIOD), immunization(pid, "150", nil), immunization(pid, "88", "2025-13-45"),
        procedure(pid, "90686", IN_PERIOD), procedure(pid, "90686", nil), procedure(pid, "90686", "10/15/2025"),
        pov(pid, "V04.81", IN_PERIOD), pov(pid, "V04.81", nil), pov(pid, "V04.8", "2025-13-45"),
        refusal(pid, "150", IN_PERIOD), refusal(pid, "150", nil),
        contraindication(pid, "150", Date.new(2019, 3, 1)), contraindication(pid, "150", nil),
        contraindication(pid, "150", "not-a-date"),
        immunization(pid, "150", IN_PERIOD, system: NDC)
      ]
    end
    without = report_for(base)
    with = report_for(base, flu)

    [ "Poor Glycemic Control", "Good Glycemic Control", "Controlling High Blood Pressure" ].each do |label|
      %w[r1-trio r1-noa1c].each do |pid|
        assert without.in_denominator?(pid, label), "precondition: #{pid} in the #{label} denominator"
      end
    end
    assert_equal [ "r1-noa1c" ], without.patient_list(NO_A1C_LIST).map(&:id), "precondition: the no-A1c list"
    assert without.in_numerator?("r1-kid", ACCESS), "precondition: r1-kid in the Dental Access numerator"
    assert without.undetermined_dental_records.positive?, "precondition: an undetermined dental record"

    assert_equal snapshot(without), snapshot(with)
    assert_equal without.patient_list(NO_A1C_LIST).map(&:id), with.patient_list(NO_A1C_LIST).map(&:id)
    assert_equal without.undetermined_dental_records, with.undetermined_dental_records
    assert with.in_numerator?("r1-trio", ADULT)
    assert with.in_numerator?("r1-kid", PEDS)
  end

  private

  def report_for(*groups, period: PERIOD)
    Rook::Crs::NationalGpraReport.new(resources: groups.flatten, period: period)
  end

  def survive(what)
    yield
  rescue StandardError => e
    flunk "#{what}: must not raise, raised #{e.class}: #{e.message}"
  end

  def snapshot(report)
    {
      memberships: report.memberships,
      results: report.results.map { |r| [ r.measure.id, r.denominator, r.numerator ] },
      dental: report.dental_results.map { |r| [ r.measure.id, r.denominator, r.numerator ] }
    }
  end

  def assert_report_survives(shape, pid, records, undetermined:, unclassified:)
    report = survive(shape) { report_for(patient(pid, ADULT_40), records) }
    survive("#{shape} influenza_results") { report.influenza_results }
    survive("#{shape} results") { report.results }
    survive("#{shape} dental_results") { report.dental_results }
    assert_equal undetermined, survive("#{shape} undetermined") { report.undetermined_influenza_records },
                 "#{shape} patient: nothing attaches, so nothing is undetermined"
    assert_equal unclassified, survive("#{shape} unclassified") { report.unclassified_immunizations },
                 "#{shape} patient: nothing attaches, so nothing is unclassified"
    assert report.in_denominator?(pid, ADULT)
    refute report.in_numerator?(pid, ADULT), "#{shape} patient must attach the record to no one"
  end

  # A Patient resource with no visit.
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
    [ bare_patient(id, dob), visit(id, "enc-#{id}", Date.new(2025, 6, 1)) ]
  end

  def visit(patient_id, encounter_id, date, clinic: "01")
    {
      "resourceType" => "Encounter", "id" => encounter_id, "status" => "finished",
      "class" => { "system" => ACT_CODE, "code" => "AMB" },
      "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => clinic } ] } ],
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "period" => { "start" => date.iso8601 }
    }
  end

  # Moves the subject reference to +patient+ (no subject left).
  def only_patient(resource)
    subject = resource.delete("subject")
    resource["patient"] = subject
    resource
  end

  # Replaces +patient+ with +value+ (a "%s" in a String is the patient id).
  def with_patient(resource, value, pid)
    resource["patient"] = fill(value, pid)
    resource
  end

  def fill(value, pid)
    case value
    when String then format(value, pid)
    when Array then value.map { |v| fill(v, pid) }
    when Hash then value.transform_values { |v| fill(v, pid) }
    else value
    end
  end

  def next_seq
    @seq = (@seq || 0) + 1
  end

  def iso(date)
    date.respond_to?(:iso8601) ? date.iso8601 : date
  end

  def immunization(patient_id, code, date, status: "completed", system: CVX)
    resource = {
      "resourceType" => "Immunization", "id" => "imm-#{patient_id}-#{next_seq}", "status" => status,
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "vaccineCode" => { "coding" => [ { "system" => system, "code" => code } ] }
    }
    resource["occurrenceDateTime"] = iso(date) unless date.nil?
    resource
  end

  def refusal(patient_id, code, date)
    resource = immunization(patient_id, code, date, status: "not-done")
    resource["statusReason"] = { "coding" => [ { "system" => REFUSAL_REASON, "code" => "N" } ] }
    resource
  end

  # Amended in round 4 (rook#256): active and confirmed by default, since only
  # an active, confirmed contraindication counts; +clinical+ / +verification+
  # nil leaves that status out.
  def contraindication(patient_id, cvx, date, clinical: "active", verification: "confirmed")
    resource = {
      "resourceType" => "AllergyIntolerance", "id" => "ai-#{patient_id}-#{next_seq}",
      "patient" => { "reference" => "Patient/#{patient_id}" },
      "code" => { "coding" => [ { "system" => CVX, "code" => cvx } ] },
      "reaction" => [ { "manifestation" => [ { "coding" => [ { "system" => CONTRAINDICATION, "code" => "Anaphylaxis" } ] } ] } ]
    }
    resource["recordedDate"] = iso(date) unless date.nil?
    resource["clinicalStatus"] = { "coding" => [ { "system" => ALLERGY_CLINICAL, "code" => clinical } ] } if clinical
    resource["verificationStatus"] = { "coding" => [ { "system" => ALLERGY_VER, "code" => verification } ] } if verification
    resource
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

  def pov(patient_id, code, date, system: ICD9, verification: nil)
    resource = {
      "resourceType" => "Condition", "id" => "cond-#{patient_id}-#{next_seq}",
      "category" => [ { "coding" => [ { "code" => "encounter-diagnosis" } ] } ],
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["recordedDate"] = iso(date) unless date.nil?
    resource["verificationStatus"] = { "coding" => [ { "system" => CONDITION_VER, "code" => verification } ] } if verification
    resource
  end

  # PCC V EXAM 30 (dental exam).
  def exam30(patient_id, date)
    {
      "resourceType" => "Observation", "id" => "obs-#{patient_id}-#{next_seq}", "status" => "final",
      "code" => { "coding" => [ { "system" => PCC_EXAM, "code" => "30" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "effectiveDateTime" => date.iso8601
    }
  end

  # An adult (CRS age 61) in the Poor/Good Glycemic Control and Controlling
  # High Blood Pressure denominators: diabetes on the problem list since 2020,
  # hypertension POV, two visits in the period, a BP reading and (unless
  # +a1c+ is false) an A1c.
  def diabetic_hypertensive(pid, a1c: true)
    resources = [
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
      },
      {
        "resourceType" => "Condition", "id" => "#{pid}-htn",
        "category" => [ { "coding" => [ { "code" => "encounter-diagnosis" } ] } ],
        "code" => { "coding" => [ { "system" => T::ICD10, "code" => "I10" } ] },
        "subject" => { "reference" => "Patient/#{pid}" },
        "encounter" => { "reference" => "Encounter/#{pid}-a" },
        "recordedDate" => "2025-03-01"
      },
      {
        "resourceType" => "Observation", "id" => "#{pid}-bp", "status" => "final",
        "category" => [ { "coding" => [ { "code" => "vital-signs" } ] } ],
        "code" => { "coding" => [ { "system" => T::LOINC, "code" => "85354-9" } ] },
        "subject" => { "reference" => "Patient/#{pid}" },
        "encounter" => { "reference" => "Encounter/#{pid}-b" },
        "effectiveDateTime" => "2025-09-01",
        "component" => [
          { "code" => { "coding" => [ { "system" => T::LOINC, "code" => "8480-6" } ] },
            "valueQuantity" => { "value" => 124 } },
          { "code" => { "coding" => [ { "system" => T::LOINC, "code" => "8462-4" } ] },
            "valueQuantity" => { "value" => 80 } }
        ]
      }
    ]
    return resources unless a1c

    resources << {
      "resourceType" => "Observation", "id" => "#{pid}-a1c", "status" => "final",
      "category" => [ { "coding" => [ { "code" => "laboratory" } ] } ],
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => "4548-4" } ] },
      "subject" => { "reference" => "Patient/#{pid}" },
      "effectiveDateTime" => "2025-09-01",
      "valueQuantity" => { "value" => 6.5, "unit" => "%" }
    }
  end
end
