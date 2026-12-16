# frozen_string_literal: true

require "date"
require "rook/continuity"

# Synthetic ingest-seam FHIR builders shared by the continuity tests that
# build a Run from a National GPRA evaluation (rook#141). Patient ids are
# pt-NNN; nothing here describes a real person, clinic or site.
module ContinuityGpraResources
  T = Rook::Crs::Terminology
  Run = Rook::Continuity::Run

  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  POOR = "Poor Glycemic Control"
  GOOD = "Good Glycemic Control"
  CHBP = "Controlling High Blood Pressure"
  DEP12 = "Depression Screening 12-17"
  DEP18 = "Depression Screening 18+"
  LABELS = [ POOR, GOOD, CHBP, DEP12, DEP18 ].freeze

  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  OBS_CATEGORY = "http://terminology.hl7.org/CodeSystem/observation-category"
  CONDITION_CATEGORY = "http://terminology.hl7.org/CodeSystem/condition-category"
  LOCAL_LAB_SYSTEM = "https://example.test/synthetic/local-lab-code"
  KEY_SYSTEM = "https://example.test/synthetic/patient-key"

  def build(*resources, period: PERIOD, source: "rpms-before", patient_key: :resource_id)
    Run.from_gpra(resources: resources.flatten(1), period: period, source: source, patient_key: patient_key)
  end

  def fact(run, name, key = "pt-001")
    facts = run.patient_facts(key)

    assert_kind_of Hash, facts, "no facts for #{key} (#{run.reason.inspect})"
    assert facts.key?(name), "facts for #{key} lack #{name}: #{facts.inspect}"
    facts[name]
  end

  def assert_unreadable(run, message = nil)
    assert_instance_of Run, run, message
    refute run.readable?, message
    assert_kind_of String, run.reason, message
    refute_empty run.reason.strip, message
    assert_equal [], run.measure_labels, message
  end

  # A User Population adult unless told otherwise. beneficiary: nil drops the
  # beneficiary extension; community: false records a GPRA community extension
  # of false (a known non-resident). A missing community fact is "could not
  # determine" and holds the patient out (rook#255), so it is never used to
  # mean "not a resident".
  def patient(id, dob: Date.new(1980, 5, 5), beneficiary: "01", community: true, identifiers: nil)
    extension = []
    extension << { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary } unless beneficiary.nil?
    extension << { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => community == true }
    resource = {
      "resourceType" => "Patient", "id" => id, "gender" => "female",
      "birthDate" => dob.iso8601, "extension" => extension
    }
    if identifiers
      resource["identifier"] = identifiers.map { |system, value| { "system" => system, "value" => value } }
    end
    resource
  end

  # klass: nil drops class; clinic: nil drops the IHS clinic coding; date: nil
  # drops period.
  def encounter(patient_id, id: nil, date: Date.new(2025, 6, 1), klass: "AMB", clinic: "28", status: "finished")
    resource = {
      "resourceType" => "Encounter",
      "id" => id || "enc-#{patient_id}",
      "status" => status,
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["class"] = { "system" => ACT_CODE, "code" => klass } if klass
    resource["type"] = [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => clinic } ] } ] if clinic
    resource["period"] = { "start" => date.iso8601 } if date
    resource
  end

  def lab(patient_id, id: nil, system: T::LOINC, code: "4548-4", date: Date.new(2025, 6, 1), value: 6.5)
    resource = {
      "resourceType" => "Observation",
      "id" => id || "lab-#{patient_id}",
      "status" => "final",
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY, "code" => "laboratory" } ] } ],
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "valueQuantity" => { "value" => value, "unit" => "%" }
    }
    resource["effectiveDateTime"] = date.iso8601 if date
    resource
  end

  def condition(patient_id, id: nil, code: "E11.9", category: "encounter-diagnosis", onset: nil, recorded: nil)
    resource = {
      "resourceType" => "Condition",
      "id" => id || "cond-#{patient_id}",
      "category" => [ { "coding" => [ { "system" => CONDITION_CATEGORY, "code" => category } ] } ],
      "code" => { "coding" => [ { "system" => T::ICD10, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["onsetDateTime"] = onset.iso8601 if onset
    resource["recordedDate"] = recorded.iso8601 if recorded
    resource
  end

  # A depression-screening CPT, which the evaluation reads for an adult who
  # has no other screening evidence.
  def screening_procedure(patient_id, id: nil, date: Date.new(2025, 6, 1))
    {
      "resourceType" => "Procedure",
      "id" => id || "proc-#{patient_id}",
      "status" => "completed",
      "code" => { "coding" => [ { "system" => "http://www.ama-assn.org/go/cpt", "code" => "G0444" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "performedDateTime" => date.iso8601
    }
  end

  # A1c band evidence by CPT (Terminology::A1C_CPT_BANDS), which the glycemic
  # measures read as an A1c candidate.
  def a1c_procedure(patient_id, id: nil, code: "3044F", date: Date.new(2025, 6, 1))
    screening_procedure(patient_id, id: id || "a1c-cpt-#{patient_id}", date: date).merge(
      "code" => { "coding" => [ { "system" => "http://www.ama-assn.org/go/cpt", "code" => code } ] }
    )
  end

  # The site-profile "unmapped" signature (docs/measures/fhir-mapping.md): the
  # encounter lost its class and its IHS clinic coding.
  def unmapped_encounter(patient_id, id: nil, date: Date.new(2025, 6, 1), status: "finished")
    encounter(patient_id, id: id, date: date, klass: nil, clinic: nil, status: status)
  end

  def diabetic(id, a1c:, lab_system: T::LOINC, lab_code: "4548-4")
    [
      patient(id, dob: Date.new(1970, 2, 2)),
      encounter(id, id: "enc-#{id}-a", date: Date.new(2025, 3, 1)),
      encounter(id, id: "enc-#{id}-b", date: Date.new(2025, 9, 1)),
      condition(id, id: "dm-#{id}", category: "problem-list-item", onset: Date.new(2020, 1, 1)),
      lab(id, system: lab_system, code: lab_code, date: Date.new(2025, 9, 1), value: a1c)
    ]
  end
end
