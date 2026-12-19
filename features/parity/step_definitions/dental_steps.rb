# frozen_string_literal: true

# Dental parity steps (rook#121): CRS 26.0 §2.2.1–2.2.3, typed one step per
# PCC fact like parity_steps.rb, reusing its ParityDriver helpers (World).
# Canonical facts: features/parity/VOCABULARY.md; FHIR shapes:
# docs/measures/fhir-mapping.md (V DENTAL, V EXAM 30).
#
# The date pattern is spelled out here rather than reusing DATE from
# parity_steps.rb, so this file does not depend on step file load order.

DENTAL_STEP_DATE = /\d{4}-\d{2}-\d{2}/

module DentalParityDriver
  # V DENTAL (RPMS Dental/ADA) code on an ambulatory visit (svc cat A, clinic
  # 01) dated +date+; the Procedure references that visit. With a nil +date+
  # no visit is seeded and the Procedure carries no performedDateTime.
  def add_rpms_dental(patient, code, date)
    procedure = {
      "resourceType" => "Procedure", "id" => "proc-#{next_id}", "status" => "completed",
      "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::RPMS_DENTAL_SYSTEM, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient}" }
    }
    if date
      encounter_id = add_visit(patient, date)
      procedure["encounter"] = { "reference" => "Encounter/#{encounter_id}" }
      procedure["performedDateTime"] = date.iso8601
    end
    resources << procedure
  end
end

World(DentalParityDriver)

Given(/^"([^"]*)" has RPMS dental code "([^"]*)" recorded (#{DENTAL_STEP_DATE})$/) do |patient, code, date|
  add_rpms_dental(patient, code, Date.parse(date))
end

Given(/^"([^"]*)" has a dental exam recorded (#{DENTAL_STEP_DATE})$/) do |patient, date|
  encounter_id = add_visit(patient, Date.parse(date))
  add_observation(patient,
    "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::PCC_EXAM_SYSTEM, "code" => "30" } ] },
    "encounter" => { "reference" => "Encounter/#{encounter_id}" },
    "effectiveDateTime" => date)
end

Given(/^"([^"]*)" has a topical fluoride POV recorded (#{DENTAL_STEP_DATE})$/) do |patient, date|
  add_pov(patient, Rook::Crs::Terminology::ICD10, "Z29.3", Date.parse(date))
end

Given(/^"([^"]*)" has a topical fluoride application with no date$/) do |patient|
  add_rpms_dental(patient, "D1206", nil)
end

Then(/^the run counts (\d+) undetermined dental records?$/) do |count|
  actual = report.undetermined_dental_records
  parity_assert(actual == count.to_i,
    "expected #{count} undetermined dental record(s), got #{actual.inspect}")
end
