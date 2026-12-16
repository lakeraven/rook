# frozen_string_literal: true

require "test_helper"
require "date"

# rook#256, gate round 3: defects found on the influenza PR head.
#
# 1. Non-influenza behaviour is exactly origin/main (1dab130), measured by
#    running main's lib on the same input:
#    (a) an Encounter, Condition, Observation or Procedure whose +subject+ is
#        not a Hash (String "Patient/A", Array, Integer) makes building the
#        report raise TypeError, also beside a valid +beneficiary+;
#    (b) dental POVs read verificationStatus as main's +dental_povs+ did: a
#        non-Hash status (String, Integer, Array) raises TypeError once the
#        dental measures are evaluated; a Hash whose +coding+ is not an Array
#        of Hashes ({"coding"=>{...}}, [nil, {...}], ["confirmed"], nil,
#        "confirmed") is NOT rejected, so a dated POV counts and an undated one
#        is an undetermined dental record.
# 2. Influenza evidence must name a Patient on all five arms: a flu CPT
#    Procedure or flu ICD-9 POV whose +subject.reference+ is typed other than
#    Patient is nobody's evidence; an Immunization or AllergyIntolerance whose
#    +patient.type+ is present and not "Patient", or whose reference is
#    "Patient/" (no id), attaches to no one. Trio and dental attribution of the
#    same shapes is unchanged from main.
# 3. Conflicting codings fail closed: CVX codings mixing a flu and a non-flu
#    code, or refusal reasons mixing N with another code, never count and give
#    a "cannot determine" gap.
# 4. A flu POV or Anaphylaxis contraindication in its window whose
#    verificationStatus is present but malformed, and an NMI-reason flu
#    Immunization with an unknown or absent status dated birth..period end,
#    never count and give a "cannot determine" gap. (Amended in round 4: the
#    malformed contraindication is a "no", with the absence text.)
#
# Synthetic patients only.
class CrsInfluenzaMeasuresRound3Test < Minitest::Test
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
  CHBP = "Controlling High Blood Pressure"

  ABSENCE_TEXT = "No influenza vaccine, contraindication or NMI refusal documented"

  # 1984-06-01 -> 2025-01-01: CRS age 40.
  ADULT_40 = Date.new(1984, 6, 1)
  # 2015-06-01 -> 2025-01-01: CRS age 9 (every dental denominator).
  AGE_9 = Date.new(2015, 6, 1)

  IN_PERIOD = Date.new(2025, 10, 15)
  CONTRA_DATE = Date.new(2019, 3, 1)
  DENTAL_DATE = Date.new(2025, 5, 5)

  # -- 1(a). Non-Hash subject on the four subject types raises as on main ----

  NON_HASH_SUBJECTS = {
    "String" => "Patient/r3-s",
    "Array" => [ "Patient/r3-s" ],
    "Array of a reference Hash" => [ { "reference" => "Patient/r3-s" } ]
  }.freeze

  def subject_typed_records
    {
      "Encounter" => visit("r3-s", "enc-r3-s-x", Date.new(2025, 7, 1)),
      "Condition (dental POV)" => pov("r3-s", "Z29.3", DENTAL_DATE, system: ICD10),
      "Condition (flu POV)" => pov("r3-s", "V04.81", IN_PERIOD),
      "Observation" => exam30("r3-s", Date.new(2025, 8, 8)),
      "Procedure (flu CPT)" => procedure("r3-s", "90686", IN_PERIOD)
    }
  end

  def test_non_hash_subject_raises_type_error_when_the_report_is_built_as_on_main
    NON_HASH_SUBJECTS.each do |shape, value|
      subject_typed_records.each do |what, record|
        record["subject"] = value
        assert_raises(TypeError, "#{what} with a #{shape} subject: building the report raises TypeError on main") do
          report_for(patient("r3-s", AGE_9), record)
        end
      end
    end
  end

  def test_string_subject_beside_a_valid_beneficiary_raises_type_error_as_on_main
    subject_typed_records.each do |what, record|
      record["subject"] = "Patient/r3-s"
      record["beneficiary"] = { "reference" => "Patient/r3-s" }
      assert_raises(TypeError, "#{what} with a String subject and a valid beneficiary raises TypeError on main") do
        report_for(patient("r3-s", AGE_9), record)
      end
    end
  end

  # -- 1(b). Dental POVs read verificationStatus as main's dental_povs did ---

  NON_HASH_VERIFICATIONS = {
    "String confirmed" => "confirmed",
    "String refuted" => "refuted",
    "Integer" => 5,
    "Array" => [ { "system" => CONDITION_VER, "code" => "confirmed" } ]
  }.freeze

  # Not rejected by main's dental_povs: +coding+ is not an Array, or holds no
  # Hash with a refuting code.
  MAIN_VERIFIED_DENTAL = {
    "coding Hash confirmed" => { "coding" => { "code" => "confirmed" } },
    "coding Hash refuted" => { "coding" => { "code" => "refuted" } },
    "coding [nil, confirmed]" => { "coding" => [ nil, { "code" => "confirmed" } ] },
    "coding [\"confirmed\"]" => { "coding" => [ "confirmed" ] },
    "coding [\"refuted\"]" => { "coding" => [ "refuted" ] },
    "coding nil" => { "coding" => nil },
    "coding [nil]" => { "coding" => [ nil ] },
    "coding String" => { "coding" => "confirmed" }
  }.freeze

  DENTAL_POV_LABELS = { "Z01.20" => [ ACCESS ], "Z29.3" => [ ACCESS, FLUORIDE ] }.freeze

  def test_dental_pov_with_a_non_hash_verification_raises_type_error_as_on_main
    DENTAL_POV_LABELS.each_key do |code|
      NON_HASH_VERIFICATIONS.each do |shape, value|
        [ DENTAL_DATE, nil ].each do |date|
          what = "#{code} POV (#{iso(date).inspect}), verificationStatus #{shape}"
          record = pov("r3-dn", code, date, system: ICD10)
          record["verificationStatus"] = value
          report = report_for(patient("r3-dn", AGE_9), record)
          assert_raises(TypeError, "#{what}: dental_results raises TypeError on main") { report.dental_results }
          assert_raises(TypeError, "#{what}: undetermined_dental_records raises TypeError on main") do
            report_for(patient("r3-dn", AGE_9), record).undetermined_dental_records
          end
        end
      end
    end
  end

  def test_dated_dental_pov_with_a_main_verified_verification_counts
    DENTAL_POV_LABELS.each do |code, labels|
      MAIN_VERIFIED_DENTAL.each do |shape, value|
        record = pov("r3-dv", code, DENTAL_DATE, system: ICD10)
        record["verificationStatus"] = value
        report = report_for(patient("r3-dv", AGE_9), record)
        labels.each do |label|
          assert report.in_numerator?("r3-dv", label), "#{code} POV, verificationStatus #{shape}: in #{label} as on main"
        end
      end
    end
  end

  def test_undated_dental_pov_with_a_main_verified_verification_is_undetermined
    DENTAL_POV_LABELS.each do |code, labels|
      MAIN_VERIFIED_DENTAL.each do |shape, value|
        record = pov("r3-du", code, nil, system: ICD10)
        record["verificationStatus"] = value
        report = report_for(patient("r3-du", AGE_9), record)
        assert_equal 1, report.undetermined_dental_records, "undated #{code} POV, verificationStatus #{shape}"
        labels.each do |label|
          assert_includes dental_gap_reason(report, "r3-du", label), "cannot determine",
                          "undated #{code} POV, verificationStatus #{shape}: #{label}"
        end
      end
    end
  end

  def test_well_formed_refuting_dental_verification_still_rejects
    %w[refuted entered-in-error].each do |code|
      record = pov("r3-dr", "Z29.3", DENTAL_DATE, system: ICD10)
      record["verificationStatus"] = { "coding" => [ nil, { "system" => CONDITION_VER, "code" => code } ] }
      report = report_for(patient("r3-dr", AGE_9), record)
      refute report.in_numerator?("r3-dr", FLUORIDE), "Z29.3 POV with a #{code} Hash coding beside nil"
    end
  end

  # -- 2. Influenza evidence must name a Patient ------------------------------

  NON_PATIENT_SUBJECTS = [
    "Group/r3-a", "Practitioner/r3-a", "Encounter/r3-a", "https://example.org/fhir/Group/r3-a"
  ].freeze
  PATIENT_SUBJECTS = [
    "Patient/r3-a", "r3-a", "https://example.org/fhir/Patient/r3-a/_history/2"
  ].freeze

  def test_flu_cpt_and_pov_with_a_non_patient_subject_are_nobodys_evidence
    NON_PATIENT_SUBJECTS.each do |ref|
      [ procedure("r3-a", "90686", IN_PERIOD), pov("r3-a", "V04.81", IN_PERIOD) ].each do |record|
        record["subject"] = { "reference" => ref }
        report = report_for(patient("r3-a", ADULT_40), record)
        refute report.in_numerator?("r3-a", ADULT), "#{record['resourceType']} subject #{ref.inspect} must not count"
        assert_equal ABSENCE_TEXT, flu_gap_reason(report, "r3-a", ADULT), "#{record['resourceType']} subject #{ref.inspect}"
      end

      undated = [ procedure("r3-a", "90686", nil), pov("r3-a", "V04.81", nil) ]
      undated.each { |r| r["subject"] = { "reference" => ref } }
      report = report_for(patient("r3-a", ADULT_40), undated)
      assert_equal 0, report.undetermined_influenza_records, "undated flu records with subject #{ref.inspect}"
    end
  end

  def test_flu_cpt_and_pov_with_a_patient_subject_still_count
    PATIENT_SUBJECTS.each do |ref|
      [ procedure("r3-a", "90686", IN_PERIOD), pov("r3-a", "V04.81", IN_PERIOD) ].each do |record|
        record["subject"] = { "reference" => ref }
        report = report_for(patient("r3-a", ADULT_40), record)
        assert report.in_numerator?("r3-a", ADULT), "#{record['resourceType']} subject #{ref.inspect} must count"
      end
    end
  end

  def test_immunization_or_allergy_with_a_non_patient_type_attaches_to_no_one
    [
      { "type" => "Group", "reference" => "r3-t" },
      { "type" => "Practitioner", "reference" => "Patient/r3-t" }
    ].each do |container|
      records = [
        immunization("r3-t", "150", IN_PERIOD), contraindication("r3-t", "150", CONTRA_DATE),
        refusal("r3-t", "150", IN_PERIOD)
      ]
      records.each { |r| r["patient"] = container.dup }
      report = report_for(patient("r3-t", ADULT_40), records)
      refute report.in_numerator?("r3-t", ADULT), "patient #{container.inspect} must attach to no one"

      undated = [
        immunization("r3-t", "150", nil), contraindication("r3-t", "150", nil),
        immunization("r3-t", "1", IN_PERIOD, system: NDC)
      ]
      undated.each { |r| r["patient"] = container.dup }
      none = report_for(patient("r3-t", ADULT_40), undated)
      assert_equal 0, none.undetermined_influenza_records, "patient #{container.inspect}: nothing undetermined"
      assert_equal 0, none.unclassified_immunizations, "patient #{container.inspect}: nothing unclassified"
    end
  end

  def test_immunization_or_allergy_with_patient_type_attaches
    imm = immunization("r3-p", "150", IN_PERIOD)
    imm["patient"] = { "type" => "Patient", "reference" => "r3-p" }
    ai = contraindication("r3-pai", "150", CONTRA_DATE)
    ai["patient"] = { "type" => "Patient", "reference" => "r3-pai" }
    report = report_for(patient("r3-p", ADULT_40), imm, patient("r3-pai", ADULT_40), ai)
    assert report.in_numerator?("r3-p", ADULT), "Immunization patient type Patient, reference A"
    assert report.in_numerator?("r3-pai", ADULT), "AllergyIntolerance patient type Patient, reference A"
  end

  def test_patient_reference_without_an_id_attaches_to_no_one
    records = [
      immunization("Patient", "150", IN_PERIOD), contraindication("Patient", "150", CONTRA_DATE),
      refusal("Patient", "150", IN_PERIOD)
    ]
    records.each { |r| r["patient"] = { "reference" => "Patient/" } }
    report = report_for(patient("Patient", ADULT_40), records)
    assert report.in_denominator?("Patient", ADULT), "precondition: a Patient with id \"Patient\" in the 18+ denominator"
    refute report.in_numerator?("Patient", ADULT), "\"Patient/\" must attach to no one, even to id \"Patient\""

    undated = [ immunization("Patient", "150", nil), immunization("Patient", "1", IN_PERIOD, system: NDC) ]
    undated.each { |r| r["patient"] = { "reference" => "Patient/" } }
    none = report_for(patient("Patient", ADULT_40), undated)
    assert_equal 0, none.undetermined_influenza_records
    assert_equal 0, none.unclassified_immunizations
  end

  def test_trio_and_dental_attribution_of_non_patient_subjects_is_unchanged
    NON_PATIENT_SUBJECTS.each do |ref|
      htn = hypertensive("r3-htn").each { |r| r["subject"] = { "reference" => ref.sub("r3-a", "r3-htn") } if r.key?("subject") }
      trio = report_for(htn)
      assert trio.in_denominator?("r3-htn", CHBP), "every record subject #{ref.inspect}: in #{CHBP} as on main"

      kid = ref.sub("r3-a", "r3-k")
      dental = report_for(
        bare_patient("r3-k", AGE_9), visit("r3-k", "enc-r3-k", Date.new(2025, 6, 1)).merge("subject" => { "reference" => kid }),
        pov("r3-k", "Z29.3", DENTAL_DATE, system: ICD10).merge("subject" => { "reference" => kid }),
        exam30("r3-k", Date.new(2025, 8, 8)).merge("subject" => { "reference" => kid })
      )
      assert dental.in_numerator?("r3-k", FLUORIDE), "dental POV subject #{kid.inspect}: counts as on main"
      assert dental.in_numerator?("r3-k", ACCESS), "dental exam subject #{kid.inspect}: counts as on main"
    end
  end

  # -- 3. Conflicting codings fail closed ------------------------------------

  def test_immunization_with_a_non_flu_cvx_beside_a_flu_cvx_is_undetermined
    [ %w[115 150], %w[150 115], %w[150 338] ].each do |codes|
      record = with_cvx_codes(immunization("r3-c", codes.first, IN_PERIOD), codes)
      report = report_for(patient("r3-c", ADULT_40), record)
      refute report.in_numerator?("r3-c", ADULT), "Immunization CVX #{codes.inspect} must not count"
      assert_includes flu_gap_reason(report, "r3-c", ADULT), "cannot determine", "Immunization CVX #{codes.inspect}"
    end
  end

  def test_contraindication_with_a_non_flu_cvx_beside_a_flu_cvx_is_undetermined
    [ %w[115 150], %w[150 115] ].each do |codes|
      record = with_cvx_codes(contraindication("r3-cai", codes.first, CONTRA_DATE), codes, key: "code")
      report = report_for(patient("r3-cai", ADULT_40), record)
      refute report.in_numerator?("r3-cai", ADULT), "contraindication CVX #{codes.inspect} must not count"
      assert_includes flu_gap_reason(report, "r3-cai", ADULT), "cannot determine", "contraindication CVX #{codes.inspect}"
    end
  end

  def test_refusal_with_another_reason_beside_n_is_undetermined
    [ %w[R N], %w[N R], %w[N X] ].each do |reasons|
      record = refusal("r3-r", "150", IN_PERIOD, reasons: reasons)
      report = report_for(patient("r3-r", ADULT_40), record)
      refute report.in_numerator?("r3-r", ADULT), "refusal reasons #{reasons.inspect} must not count"
      assert_includes flu_gap_reason(report, "r3-r", ADULT), "cannot determine", "refusal reasons #{reasons.inspect}"
    end
  end

  def test_consistent_flu_codings_still_count
    [
      [ immunization("r3-ok", "150", IN_PERIOD), "single flu CVX" ],
      [ with_cvx_codes(immunization("r3-ok", "150", IN_PERIOD), %w[150 88]), "two flu CVX codes" ],
      [ with_cvx_codes(contraindication("r3-ok", "150", CONTRA_DATE), %w[150 88], key: "code"), "contraindication, two flu CVX" ],
      [ refusal("r3-ok", "150", IN_PERIOD, reasons: %w[N N]), "refusal reasons [N, N]" ],
      [ refusal("r3-ok", "150", IN_PERIOD), "refusal reason N" ]
    ].each do |record, what|
      report = report_for(patient("r3-ok", ADULT_40), record)
      assert report.in_numerator?("r3-ok", ADULT), "#{what} must count"
    end
  end

  # -- 4. Unreadable influenza records say "cannot determine" -----------------

  MALFORMED_FLU_VERIFICATIONS = {
    "String confirmed" => "confirmed",
    "coding String refuted" => { "coding" => "refuted" },
    "coding nil" => { "coding" => nil },
    "coding [nil]" => { "coding" => [ nil ] }
  }.freeze

  def test_flu_pov_with_a_malformed_verification_is_undetermined
    MALFORMED_FLU_VERIFICATIONS.each do |shape, value|
      record = pov("r3-vp", "V04.81", IN_PERIOD)
      record["verificationStatus"] = value
      report = report_for(patient("r3-vp", ADULT_40), record)
      refute report.in_numerator?("r3-vp", ADULT), "V04.81 POV, verificationStatus #{shape} must not count"
      assert_includes flu_gap_reason(report, "r3-vp", ADULT), "cannot determine", "V04.81 POV, verificationStatus #{shape}"
    end
  end

  # Amended in round 4 (rook#256): a contraindication counts only when active
  # and confirmed, and anything else is a "no". A malformed verificationStatus
  # is not confirmed, so the gap is now the absence text, not "cannot
  # determine". It still never counts.
  def test_contraindication_with_a_malformed_verification_is_a_no
    MALFORMED_FLU_VERIFICATIONS.each do |shape, value|
      [ CONTRA_DATE, ADULT_40, PERIOD.end ].each do |date|
        record = contraindication("r3-va", "150", date)
        record["verificationStatus"] = value
        report = report_for(patient("r3-va", ADULT_40), record)
        what = "contraindication #{date}, verificationStatus #{shape}"
        refute report.in_numerator?("r3-va", ADULT), "#{what} must not count"
        assert_equal ABSENCE_TEXT, flu_gap_reason(report, "r3-va", ADULT), what
      end
    end
  end

  def test_well_formed_refuting_flu_verification_keeps_the_absence_text
    %w[refuted entered-in-error].each do |code|
      condition = pov("r3-vr", "V04.81", IN_PERIOD)
      condition["verificationStatus"] = { "coding" => [ { "system" => CONDITION_VER, "code" => code } ] }
      allergy = contraindication("r3-vra", "150", CONTRA_DATE)
      allergy["verificationStatus"] = { "coding" => [ { "system" => ALLERGY_VER, "code" => code } ] }
      report = report_for(patient("r3-vr", ADULT_40), condition, patient("r3-vra", ADULT_40), allergy)
      assert_equal ABSENCE_TEXT, flu_gap_reason(report, "r3-vr", ADULT), "V04.81 POV #{code}"
      assert_equal ABSENCE_TEXT, flu_gap_reason(report, "r3-vra", ADULT), "contraindication #{code}"
    end
  end

  def test_nmi_refusal_with_an_unknown_or_absent_status_is_undetermined
    [ "unknown", :absent ].each do |status|
      [ Date.new(2010, 1, 1), ADULT_40, PERIOD.end ].each do |date|
        record = with_status(refusal("r3-ns", "150", date), status)
        report = report_for(patient("r3-ns", ADULT_40), record)
        what = "NMI-reason flu Immunization, status #{status.inspect}, dated #{date}"
        refute report.in_numerator?("r3-ns", ADULT), "#{what} must not count"
        assert_includes flu_gap_reason(report, "r3-ns", ADULT), "cannot determine", what
      end
    end
  end

  private

  def report_for(*groups, period: PERIOD)
    Rook::Crs::NationalGpraReport.new(resources: groups.flatten, period: period)
  end

  def flu_gap_reason(report, patient_id, label)
    gap_reason(report.influenza_results.fetch(FLU_LABELS.index(label)), patient_id, label)
  end

  def dental_gap_reason(report, patient_id, label)
    gap_reason(report.dental_results.fetch(DENTAL_LABELS.index(label)), patient_id, label)
  end

  def gap_reason(result, patient_id, label)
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
    [ bare_patient(id, dob), visit(id, "enc-#{id}", Date.new(2025, 6, 1)) ]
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

  def with_status(resource, status)
    if status == :absent
      resource.delete("status")
    else
      resource["status"] = status
    end
    resource
  end

  def with_cvx_codes(resource, codes, key: "vaccineCode")
    resource[key] = { "coding" => codes.map { |code| { "system" => CVX, "code" => code } } }
    resource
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

  def refusal(patient_id, code, date, reasons: %w[N])
    resource = immunization(patient_id, code, date, status: "not-done")
    resource["statusReason"] = { "coding" => reasons.map { |reason| { "system" => REFUSAL_REASON, "code" => reason } } }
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

  # PCC V EXAM 30 (dental exam).
  def exam30(patient_id, date)
    {
      "resourceType" => "Observation", "id" => "obs-#{patient_id}-#{next_seq}", "status" => "final",
      "code" => { "coding" => [ { "system" => PCC_EXAM, "code" => "30" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "effectiveDateTime" => date.iso8601
    }
  end

  # A hypertensive adult (CRS age 61) in the Controlling High Blood Pressure
  # denominator: two visits in the period and a hypertension POV.
  def hypertensive(pid)
    [
      bare_patient(pid, Date.new(1963, 6, 1)),
      visit(pid, "#{pid}-uv", Date.new(2024, 7, 1)),
      visit(pid, "#{pid}-a", Date.new(2025, 3, 1)),
      visit(pid, "#{pid}-b", Date.new(2025, 9, 1)),
      {
        "resourceType" => "Condition", "id" => "#{pid}-htn",
        "category" => [ { "coding" => [ { "code" => "encounter-diagnosis" } ] } ],
        "code" => { "coding" => [ { "system" => T::ICD10, "code" => "I10" } ] },
        "subject" => { "reference" => "Patient/#{pid}" },
        "encounter" => { "reference" => "Encounter/#{pid}-a" },
        "recordedDate" => "2025-03-01"
      }
    ]
  end
end
