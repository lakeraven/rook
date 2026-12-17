# frozen_string_literal: true

# Influenza parity steps (rook#256): CRS 26.0 §2.3.1, typed one step per PCC
# fact like parity_steps.rb, reusing its ParityDriver helpers (World).
# Canonical facts: features/parity/VOCABULARY.md; FHIR shapes:
# docs/measures/fhir-mapping.md (V IMMUNIZATION, PCC NMI refusal,
# Immunization-package contraindication).
#
# The date pattern is spelled out here rather than reusing DATE from
# parity_steps.rb, so this file does not depend on step file load order.

INFLUENZA_STEP_DATE = /\d{4}-\d{2}-\d{2}/

module InfluenzaParityDriver
  CVX_SYSTEM = "http://hl7.org/fhir/sid/cvx"
  CONTRAINDICATION_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/rpms-immunization-contraindication"
  REFUSAL_REASON_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason"
  ALLERGY_CLINICAL_SYSTEM = "http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical"
  ALLERGY_VERIFICATION_SYSTEM = "http://terminology.hl7.org/CodeSystem/allergyintolerance-verification"
  # CVX 88: influenza virus vaccine, unspecified formulation (in §2.3.1.5).
  REFUSED_OR_CONTRAINDICATED_CVX = "88"
  CPT_SYSTEM = "http://www.ama-assn.org/go/cpt"

  # A User Population patient (beneficiary 01, GPRA community, one ambulatory
  # visit 151 days into the period) whose Patient resource carries no
  # birthDate (rook#274).
  def build_patient_without_birth_date(name)
    resources << {
      "resourceType" => "Patient", "id" => name, "gender" => "female",
      "extension" => [
        { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
        { "url" => Rook::Crs::Terminology::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
      ]
    }
    add_visit(name, period_start + 151)
  end

  # V IMMUNIZATION, CVX +code+, on an ambulatory visit (svc cat A, clinic 01)
  # dated +date+; the Immunization references that visit. With a nil +date+
  # no visit is seeded and the Immunization carries no occurrenceDateTime.
  def add_influenza_immunization(patient, code, date)
    immunization = {
      "resourceType" => "Immunization", "id" => "imm-#{next_id}", "status" => "completed",
      "patient" => { "reference" => "Patient/#{patient}" },
      "vaccineCode" => { "coding" => [ { "system" => CVX_SYSTEM, "code" => code } ] }
    }
    if date
      encounter_id = add_visit(patient, date)
      immunization["encounter"] = { "reference" => "Encounter/#{encounter_id}" }
      immunization["occurrenceDateTime"] = date.iso8601
    end
    resources << immunization
  end

  # PCC refusal of influenza vaccine CPT (file 81) with refusal reason +reason+,
  # dated +date+: a not-done Procedure in the CPT system. No visit.
  def add_influenza_cpt_refusal(patient, code, reason, date)
    procedure = {
      "resourceType" => "Procedure", "id" => "proc-#{next_id}", "status" => "not-done",
      "subject" => { "reference" => "Patient/#{patient}" },
      "code" => { "coding" => [ { "system" => CPT_SYSTEM, "code" => code } ] },
      "statusReason" => { "coding" => [ { "system" => REFUSAL_REASON_SYSTEM, "code" => reason } ] }
    }
    procedure["performedDateTime"] = date.iso8601 if date
    resources << procedure
  end

  # PCC refusal of influenza vaccine (CVX 88) with refusal reason +reason+,
  # dated +date+: a not-done Immunization. No visit.
  def add_influenza_refusal(patient, reason, date)
    resources << {
      "resourceType" => "Immunization", "id" => "imm-#{next_id}", "status" => "not-done",
      "patient" => { "reference" => "Patient/#{patient}" },
      "vaccineCode" => { "coding" => [ { "system" => CVX_SYSTEM, "code" => REFUSED_OR_CONTRAINDICATED_CVX } ] },
      "statusReason" => { "coding" => [ { "system" => REFUSAL_REASON_SYSTEM, "code" => reason } ] },
      "occurrenceDateTime" => date.iso8601
    }
  end

  # Immunization-package contraindication to influenza vaccine (CVX 88) with
  # reason +reason+, dated +date+: an AllergyIntolerance. No visit. Only an
  # active, confirmed contraindication counts (rook#256 round 4), so the
  # clinicalStatus is +clinical+ ("active" unless a step says otherwise) and
  # the verificationStatus is confirmed.
  def add_influenza_contraindication(patient, reason, date, clinical: "active")
    resources << {
      "resourceType" => "AllergyIntolerance", "id" => "ai-#{next_id}",
      "patient" => { "reference" => "Patient/#{patient}" },
      "clinicalStatus" => { "coding" => [ { "system" => ALLERGY_CLINICAL_SYSTEM, "code" => clinical } ] },
      "verificationStatus" => { "coding" => [ { "system" => ALLERGY_VERIFICATION_SYSTEM, "code" => "confirmed" } ] },
      "code" => { "coding" => [ { "system" => CVX_SYSTEM, "code" => REFUSED_OR_CONTRAINDICATED_CVX } ] },
      "reaction" => [
        { "manifestation" => [ { "coding" => [ { "system" => CONTRAINDICATION_SYSTEM, "code" => reason } ] } ] }
      ],
      "recordedDate" => date.iso8601
    }
  end
end

World(InfluenzaParityDriver)

Given(/^a User Population patient "([^"]*)" with no birth date$/) do |patient|
  build_patient_without_birth_date(patient)
end

Given(/^"([^"]*)" has influenza vaccine CVX "([^"]*)" recorded (#{INFLUENZA_STEP_DATE})$/) do |patient, code, date|
  add_influenza_immunization(patient, code, Date.parse(date))
end

Given(/^"([^"]*)" has influenza vaccine CVX "([^"]*)" with no date$/) do |patient, code|
  add_influenza_immunization(patient, code, nil)
end

Given(/^"([^"]*)" has an influenza vaccine refusal with reason "([^"]*)" recorded (#{INFLUENZA_STEP_DATE})$/) do |patient, reason, date|
  add_influenza_refusal(patient, reason, Date.parse(date))
end

Given(/^"([^"]*)" has an influenza vaccine CPT "([^"]*)" refusal with reason "([^"]*)" recorded (#{INFLUENZA_STEP_DATE})$/) do |patient, code, reason, date|
  add_influenza_cpt_refusal(patient, code, reason, Date.parse(date))
end

Given(/^"([^"]*)" has an influenza vaccine CPT "([^"]*)" refusal with reason "([^"]*)" with no date$/) do |patient, code, reason|
  add_influenza_cpt_refusal(patient, code, reason, nil)
end

Given(/^"([^"]*)" has an "([^"]*)" contraindication to influenza vaccine recorded (#{INFLUENZA_STEP_DATE})$/) do |patient, reason, date|
  add_influenza_contraindication(patient, reason, Date.parse(date))
end

Given(/^"([^"]*)" has an inactive "([^"]*)" contraindication to influenza vaccine recorded (#{INFLUENZA_STEP_DATE})$/) do |patient, reason, date|
  add_influenza_contraindication(patient, reason, Date.parse(date), clinical: "inactive")
end

Then(/^the run counts (\d+) undetermined influenza records?$/) do |count|
  actual = report.undetermined_influenza_records
  parity_assert(actual == count.to_i,
    "expected #{count} undetermined influenza record(s), got #{actual.inspect}")
end

INFLUENZA_GAP_LABELS = {
  "Influenza 6 months-17" => 0,
  "Influenza 18+" => 1,
  "Influenza 65+" => 2
}.freeze

Then(/^"([^"]*)" has a "([^"]*)" care gap saying Rook cannot determine the answer$/) do |patient, label|
  index = INFLUENZA_GAP_LABELS.fetch(label) { raise "unknown influenza measure label #{label.inspect}" }
  gap = report.influenza_results.fetch(index).care_gaps.find { |g| g.patient.id == patient }
  parity_assert(gap, "expected #{patient} to have a #{label.inspect} care gap")
  parity_assert(gap.reason.include?("cannot determine"),
    "expected #{label.inspect} care gap reason to include \"cannot determine\", got #{gap.reason.inspect}")
end

# Every INFLUENZA_MEASURES label (GPRA denominators 3 and 4, and denominator 5).
INFLUENZA_LABELS = [ "Influenza 6 months-17", "Influenza 18+", "Influenza 65+" ].freeze

Then(/^"([^"]*)" is in no influenza denominator$/) do |patient|
  INFLUENZA_LABELS.each do |label|
    parity_assert(!report.in_denominator?(patient, label),
      "expected #{patient} NOT in the #{label.inspect} denominator")
    parity_assert(!report.in_numerator?(patient, label),
      "expected #{patient} NOT in the #{label.inspect} numerator")
  end
end

Then(/^"([^"]*)" is reported as "cannot determine age"$/) do |patient|
  listed = report.influenza_undetermined_age_patients
  parity_assert(listed.include?(patient),
    "expected #{patient} among the influenza undetermined-age patients, got #{listed.inspect}")
end
