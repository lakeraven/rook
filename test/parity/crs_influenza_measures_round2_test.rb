# frozen_string_literal: true

require "test_helper"
require "date"

# rook#256, gate round 2: defects found on the influenza PR head.
#
# 1. Immunization and AllergyIntolerance attribute by +patient.reference+
#    ONLY: a +subject+ or +beneficiary+ on either is ignored, and a
#    +patient.reference+ whose type segment is not +Patient+ attaches to no
#    one. "Patient/A", "A", an absolute .../fhir/Patient/A and a trailing
#    /_history/<v> still attach to A.
# 2. A FHIR-valid verificationStatus without +coding+ (only +text+, or {}) is
#    verified, as on main, for dental and influenza POVs and the Anaphylaxis
#    contraindication: dated in period counts, undated is undetermined with
#    the "cannot determine" gap. A malformed +coding+ (not an Array, a
#    non-Hash entry) or a non-Hash status stays NOT verified; a refuted or
#    entered-in-error coding still rejects.
# 3. An influenza-coded Immunization or Procedure dated in the window whose
#    status is outside its FHIR R4 value set, "unknown", absent or not a
#    String never counts and gives a "cannot determine" gap (as dental does),
#    without changing the undated count.
# 4. The trio still behaves exactly as on origin/main (1dab130) for a
#    Condition whose +code.coding+ is a Hash: building +results+ raises
#    TypeError (measured by running main's lib), while the influenza path on
#    the same shape never raises.
#
# Synthetic patients only.
class CrsInfluenzaMeasuresRound2Test < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  CVX = "http://hl7.org/fhir/sid/cvx"
  CPT = "http://www.ama-assn.org/go/cpt"
  ICD9 = "http://hl7.org/fhir/sid/icd-9-cm"
  ICD10 = "http://hl7.org/fhir/sid/icd-10-cm"
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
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

  # -- 1. Immunization / AllergyIntolerance attribute by patient.reference only

  OTHER_CONTAINERS = %w[subject beneficiary].freeze

  def test_immunization_subject_or_beneficiary_is_ignored_beside_patient
    OTHER_CONTAINERS.each do |key|
      record = immunization("r2-a", "150", IN_PERIOD)
      record[key] = { "reference" => "Patient/r2-b" }
      report = report_for(patient("r2-a", ADULT_40), patient("r2-b", ADULT_40), record)
      assert report.in_numerator?("r2-a", ADULT), "Immunization patient A, #{key} B: A must be credited"
      refute report.in_numerator?("r2-b", ADULT), "Immunization patient A, #{key} B: B must not be credited"
    end
  end

  def test_allergy_intolerance_subject_or_beneficiary_is_ignored_beside_patient
    OTHER_CONTAINERS.each do |key|
      record = contraindication("r2-a", "150", CONTRA_DATE)
      record[key] = { "reference" => "Patient/r2-b" }
      report = report_for(patient("r2-a", ADULT_40), patient("r2-b", ADULT_40), record)
      assert report.in_numerator?("r2-a", ADULT), "AllergyIntolerance patient A, #{key} B: A must be credited"
      refute report.in_numerator?("r2-b", ADULT), "AllergyIntolerance patient A, #{key} B: B must not be credited"
    end
  end

  def test_unresolvable_subject_does_not_detach_the_patient
    OTHER_CONTAINERS.each do |key|
      imm = immunization("r2-z", "150", IN_PERIOD)
      imm[key] = { "reference" => "Patient/r2-nobody" }
      ai = contraindication("r2-zai", "150", CONTRA_DATE)
      ai[key] = { "reference" => "Patient/r2-nobody" }
      report = report_for(patient("r2-z", ADULT_40), imm, patient("r2-zai", ADULT_40), ai)
      assert report.in_numerator?("r2-z", ADULT), "Immunization patient A, #{key} Patient/Z: A must be credited"
      assert report.in_numerator?("r2-zai", ADULT), "AllergyIntolerance patient A, #{key} Patient/Z: A must be credited"
    end
  end

  def test_immunization_or_allergy_with_only_subject_or_beneficiary_attaches_to_no_one
    OTHER_CONTAINERS.each do |key|
      records = [
        only(key, immunization("r2-only", "150", IN_PERIOD)),
        only(key, contraindication("r2-only", "150", CONTRA_DATE)),
        only(key, refusal("r2-only", "150", IN_PERIOD))
      ]
      report = report_for(patient("r2-only", ADULT_40), records)
      refute report.in_numerator?("r2-only", ADULT), "records carrying only #{key} must attach to no one"

      undated = report_for(patient("r2-only", ADULT_40),
                           only(key, immunization("r2-only", "150", nil)),
                           only(key, contraindication("r2-only", "150", nil)),
                           only(key, immunization("r2-only", "1", IN_PERIOD, system: "http://hl7.org/fhir/sid/ndc")))
      assert_equal 0, undated.undetermined_influenza_records, "undated records carrying only #{key} attach to no one"
      assert_equal 0, undated.unclassified_immunizations, "an NDC Immunization carrying only #{key} attaches to no one"
    end
  end

  def test_patient_reference_of_another_resource_type_attaches_to_no_one
    [ "Practitioner/r2-t", "Group/r2-t", "RelatedPerson/r2-t", "https://example.org/fhir/Group/r2-t" ].each do |ref|
      imm = immunization("r2-t", "150", IN_PERIOD)
      imm["patient"] = { "reference" => ref }
      ai = contraindication("r2-t", "150", CONTRA_DATE)
      ai["patient"] = { "reference" => ref }
      report = report_for(patient("r2-t", ADULT_40), imm, ai)
      refute report.in_numerator?("r2-t", ADULT), "patient.reference #{ref.inspect} must attach to no one"

      undated_imm = immunization("r2-t", "150", nil)
      undated_imm["patient"] = { "reference" => ref }
      undated_ai = contraindication("r2-t", "150", nil)
      undated_ai["patient"] = { "reference" => ref }
      undated = report_for(patient("r2-t", ADULT_40), undated_imm, undated_ai)
      assert_equal 0, undated.undetermined_influenza_records, "#{ref.inspect}: nothing attaches, nothing is undetermined"
    end
  end

  def test_patient_reference_forms_that_still_attach
    [
      "Patient/r2-f", "r2-f", "https://example.org/fhir/Patient/r2-f",
      "https://example.org/fhir/Patient/r2-f/_history/2", "Patient/r2-f/_history/3"
    ].each do |ref|
      imm = immunization("r2-f", "150", IN_PERIOD)
      imm["patient"] = { "reference" => ref }
      ai = contraindication("r2-fai", "150", CONTRA_DATE)
      ai["patient"] = { "reference" => ref.sub("r2-f", "r2-fai") }
      report = report_for(patient("r2-f", ADULT_40), imm, patient("r2-fai", ADULT_40), ai)
      assert report.in_numerator?("r2-f", ADULT), "Immunization patient.reference #{ref.inspect} must attach"
      assert report.in_numerator?("r2-fai", ADULT), "AllergyIntolerance patient.reference #{ref.inspect} must attach"
    end
  end

  # -- 2. verificationStatus without coding is verified ---------------------

  CODINGLESS_VERIFICATIONS = {
    "text only" => { "text" => "Confirmed" },
    "empty Hash" => {}
  }.freeze

  def test_codingless_verification_verifies_a_dated_dental_pov
    { "Z01.20" => ACCESS, "Z29.3" => FLUORIDE }.each do |code, label|
      CODINGLESS_VERIFICATIONS.each do |shape, value|
        record = pov("r2-dv", code, Date.new(2025, 5, 5), system: ICD10)
        record["verificationStatus"] = value
        report = report_for(patient("r2-dv", AGE_9), record)
        assert report.in_numerator?("r2-dv", label), "#{code} POV with verificationStatus #{shape} must count"
      end
    end
  end

  def test_codingless_verification_keeps_an_undated_dental_pov_undetermined
    { "Z01.20" => ACCESS, "Z29.3" => FLUORIDE }.each do |code, label|
      CODINGLESS_VERIFICATIONS.each do |shape, value|
        record = pov("r2-du", code, nil, system: ICD10)
        record["verificationStatus"] = value
        report = report_for(patient("r2-du", AGE_9), record)
        assert_equal 1, report.undetermined_dental_records, "undated #{code} POV, verificationStatus #{shape}"
        assert_includes dental_gap_reason(report, "r2-du", label), "cannot determine",
                        "undated #{code} POV, verificationStatus #{shape}"
      end
    end
  end

  # Amended in round 4 (rook#256): a contraindication counts only when its
  # verificationStatus holds a confirmed coding, so a codingless one is now a
  # "no" (the absence text) on the contraindication; the POV still counts.
  def test_codingless_verification_verifies_a_dated_influenza_pov_and_contraindication
    CODINGLESS_VERIFICATIONS.each do |shape, value|
      condition = pov("r2-fv", "V04.81", IN_PERIOD)
      condition["verificationStatus"] = value
      allergy = contraindication("r2-av", "150", CONTRA_DATE)
      allergy["verificationStatus"] = value
      report = report_for(patient("r2-fv", ADULT_40), condition, patient("r2-av", ADULT_40), allergy)
      assert report.in_numerator?("r2-fv", ADULT), "V04.81 POV with verificationStatus #{shape} must count"
      refute report.in_numerator?("r2-av", ADULT),
             "Anaphylaxis contraindication with verificationStatus #{shape} is not confirmed (round 4)"
      assert_equal ABSENCE_TEXT, flu_gap_reason(report, "r2-av", ADULT), "contraindication #{shape} (round 4)"
    end
  end

  def test_codingless_verification_keeps_undated_influenza_records_undetermined
    CODINGLESS_VERIFICATIONS.each do |shape, value|
      condition = pov("r2-fu", "V04.81", nil)
      condition["verificationStatus"] = value
      pov_report = report_for(patient("r2-fu", ADULT_40), condition)
      assert_equal 1, pov_report.undetermined_influenza_records, "undated V04.81 POV, verificationStatus #{shape}"
      assert_includes flu_gap_reason(pov_report, "r2-fu", ADULT), "cannot determine", "undated POV #{shape}"

      # Amended in round 4 (rook#256): an undated contraindication that is not
      # active and confirmed is a "no", not undetermined.
      allergy = contraindication("r2-au", "150", nil)
      allergy["verificationStatus"] = value
      ai_report = report_for(patient("r2-au", ADULT_40), allergy)
      assert_equal 0, ai_report.undetermined_influenza_records, "undated contraindication, verificationStatus #{shape}"
      assert_equal ABSENCE_TEXT, flu_gap_reason(ai_report, "r2-au", ADULT), "undated contraindication #{shape}"
    end
  end

  def test_malformed_or_refuting_verification_still_rejects
    rejecting = {
      "coding Hash" => { "text" => "Confirmed", "coding" => { "system" => CONDITION_VER, "code" => "confirmed" } },
      "coding String" => { "text" => "Confirmed", "coding" => "confirmed" },
      "coding with a non-Hash entry" => { "coding" => [ { "system" => CONDITION_VER, "code" => "confirmed" }, "x" ] },
      "String status" => "confirmed",
      "Array status" => [ { "text" => "Confirmed" } ],
      "text plus refuted coding" => { "text" => "Confirmed", "coding" => [ { "system" => CONDITION_VER, "code" => "refuted" } ] },
      "text plus entered-in-error coding" => {
        "text" => "Confirmed", "coding" => [ { "system" => CONDITION_VER, "code" => "entered-in-error" } ]
      }
    }
    rejecting.each do |shape, value|
      dental = pov("r2-rd", "Z01.20", Date.new(2025, 5, 5), system: ICD10)
      dental["verificationStatus"] = value
      flu = pov("r2-rf", "V04.81", IN_PERIOD)
      flu["verificationStatus"] = value
      allergy = contraindication("r2-ra", "150", CONTRA_DATE)
      allergy["verificationStatus"] = value
      report = report_for(patient("r2-rf", ADULT_40), flu, patient("r2-ra", ADULT_40), allergy)
      refute report.in_numerator?("r2-rf", ADULT), "V04.81 POV, verificationStatus #{shape}"
      refute report.in_numerator?("r2-ra", ADULT), "contraindication, verificationStatus #{shape}"
      assert_dental_verification_as_on_main(shape, report_for(patient("r2-rd", AGE_9), dental))
    end
  end

  # Amended in gate round 3 (rook#256): the dental POV reads
  # verificationStatus exactly as origin/main's dental_povs did (measured by
  # running main's lib). A non-Hash status raises TypeError once the dental
  # measures are evaluated; a refuting Hash coding rejects; every other shape
  # here is not rejected by main, so the dated Z01.20 POV counts.
  def assert_dental_verification_as_on_main(shape, report)
    case shape
    when "String status", "Array status"
      assert_raises(TypeError, "Z01.20 POV, verificationStatus #{shape}: raises as on main") { report.dental_results }
    when /refuted|entered-in-error/
      refute report.in_numerator?("r2-rd", ACCESS), "Z01.20 POV, verificationStatus #{shape}"
    else
      assert report.in_numerator?("r2-rd", ACCESS), "Z01.20 POV, verificationStatus #{shape}: counts as on main"
    end
  end

  # -- 3. Unknown status on an influenza-coded record is undetermined --------

  UNKNOWN_STATUSES = {
    "Completed" => "Completed", "unknown" => "unknown", "absent" => :absent,
    "nil" => nil, "Array" => [ "completed" ], "outside the value set" => "done"
  }.freeze

  def test_influenza_immunization_with_unknown_status_is_undetermined
    UNKNOWN_STATUSES.each do |shape, status|
      record = with_status(immunization("r2-si", "150", IN_PERIOD), status)
      report = report_for(patient("r2-si", ADULT_40), record)
      refute report.in_numerator?("r2-si", ADULT), "Immunization status #{shape} must not count"
      reason = flu_gap_reason(report, "r2-si", ADULT)
      assert_includes reason, "cannot determine", "Immunization status #{shape}: #{reason.inspect}"
      assert_equal 0, report.undetermined_influenza_records, "Immunization status #{shape} is not undated"
    end
  end

  def test_influenza_procedure_with_unknown_status_is_undetermined
    UNKNOWN_STATUSES.each do |shape, status|
      record = with_status(procedure("r2-sp", "90686", IN_PERIOD), status)
      report = report_for(patient("r2-sp", ADULT_40), record)
      refute report.in_numerator?("r2-sp", ADULT), "Procedure status #{shape} must not count"
      reason = flu_gap_reason(report, "r2-sp", ADULT)
      assert_includes reason, "cannot determine", "Procedure status #{shape}: #{reason.inspect}"
      assert_equal 0, report.undetermined_influenza_records, "Procedure status #{shape} is not undated"
    end
  end

  def test_known_rejecting_statuses_keep_the_absence_text
    [
      [ immunization("r2-k", "150", IN_PERIOD, status: "entered-in-error"), "Immunization entered-in-error" ],
      [ immunization("r2-k", "150", IN_PERIOD, status: "not-done"), "Immunization not-done, no reason" ],
      [ refusal("r2-k", "150", IN_PERIOD, reason: "R"), "Immunization not-done, reason R" ],
      [ with_status(procedure("r2-k", "90686", IN_PERIOD), "entered-in-error"), "Procedure entered-in-error" ],
      [ with_status(procedure("r2-k", "90686", IN_PERIOD), "not-done"), "Procedure not-done" ]
    ].each do |record, what|
      report = report_for(patient("r2-k", ADULT_40), record)
      refute report.in_numerator?("r2-k", ADULT), what
      assert_equal ABSENCE_TEXT, flu_gap_reason(report, "r2-k", ADULT), what
    end
  end

  def test_unknown_status_on_a_non_influenza_record_keeps_the_absence_text
    [
      with_status(immunization("r2-n", "115", IN_PERIOD), "unknown"),
      with_status(procedure("r2-n", "99213", IN_PERIOD), "unknown")
    ].each do |record|
      report = report_for(patient("r2-n", ADULT_40), record)
      assert_equal ABSENCE_TEXT, flu_gap_reason(report, "r2-n", ADULT), record["resourceType"]
    end
  end

  # -- 4. Trio behaviour on a Hash code.coding is main's --------------------

  def test_trio_raises_as_on_main_for_a_hash_coded_esrd_condition
    %w[encounter-diagnosis problem-list-item].each do |category|
      baseline = report_for(hypertensive("r2-htn"))
      assert baseline.in_denominator?("r2-htn", CHBP), "precondition: r2-htn in the #{CHBP} denominator"

      report = report_for(hypertensive("r2-htn"), hash_coded_esrd("r2-htn", category))
      assert_raises(TypeError, "#{category} ESRD with a Hash code.coding: results must raise TypeError, as on main") do
        report.results
      end
    end
  end

  def test_influenza_path_never_raises_on_a_hash_coded_condition
    %w[encounter-diagnosis problem-list-item].each do |category|
      flu_pov = pov("r2-htn", "V04.81", IN_PERIOD)
      flu_pov["code"] = { "coding" => { "system" => ICD9, "code" => "V04.81" } }
      report = report_for(hypertensive("r2-htn"), hash_coded_esrd("r2-htn", category), flu_pov)
      results = survive(category) { report.influenza_results }
      assert_equal 0, survive(category) { report.undetermined_influenza_records }
      adult = results.fetch(FLU_LABELS.index(ADULT))
      assert_equal [ 1, 0 ], [ adult.denominator, adult.numerator ], category
    end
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

  # Moves +patient+ to +key+ (subject or beneficiary), leaving no patient.
  def only(key, resource)
    resource[key] = resource.delete("patient")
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

  def refusal(patient_id, code, date, reason: "N")
    resource = immunization(patient_id, code, date, status: "not-done")
    resource["statusReason"] = { "coding" => [ { "system" => REFUSAL_REASON, "code" => reason } ] }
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

  # An ESRD Condition whose code.coding is a single Hash, not an Array.
  def hash_coded_esrd(pid, category)
    {
      "resourceType" => "Condition", "id" => "#{pid}-esrd-#{category}",
      "category" => [ { "coding" => [ { "code" => category } ] } ],
      "code" => { "coding" => { "system" => T::ICD10, "code" => "N18.6" } },
      "subject" => { "reference" => "Patient/#{pid}" },
      "recordedDate" => "2025-03-01", "onsetDateTime" => "2025-03-01"
    }
  end
end
