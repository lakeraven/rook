# frozen_string_literal: true

require_relative "demo_patient_fixture"

# Synthetic resources for the rook#202 document-extracted evidence specs. The
# patient meets the 18+ Depression Screening denominator (DemoPatientFixture)
# with no screening of its own; the screening and its Provenance are added per
# scenario. Literals on purpose: the fixture must build before the constants
# exist.
module DocumentExtractedFixture
  PERIOD = DemoPatientFixture::PERIOD
  PARTICIPANT_TYPE = "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
  SCREENING_ID = "obs-ext-phq9"
  EXTRACTOR = "Device/synthetic-extractor"

  # Verifier shapes that must not confirm, by the Examples table wording.
  NON_CONFIRMING_VERIFIERS = {
    "a Device" => { verifier: { "reference" => "Device/synthetic-scanner" } },
    "an Organization" => { verifier: { "reference" => "Organization/example-org" } },
    "blank" => { verifier: { "reference" => "" } },
    "the assembler itself" => { verifier: :practitioner, assembler: :practitioner },
    "the author itself" => { verifier: :practitioner, author: :practitioner },
    "a Practitioner with no record" => { verifier: { "reference" => "Practitioner/example-nobody" } },
    "the assembler by absolute reference" => {
      verifier: :practitioner,
      assembler: { "reference" => "https://example.test/fhir/Practitioner/example-clinician/_history/2" }
    }
  }.freeze

  module_function

  def patient(id, name)
    DemoPatientFixture.qualifying_patient(id, name: name, demo: false)
  end

  def practitioner(id, name)
    { "resourceType" => "Practitioner", "id" => id, "name" => [ { "text" => name } ] }
  end

  def screening(patient_id)
    {
      "resourceType" => "Observation",
      "id" => SCREENING_ID,
      "status" => "final",
      "code" => { "coding" => [ { "system" => "http://loinc.org", "code" => "44261-6" } ] },
      "valueQuantity" => { "value" => 4 },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "effectiveDateTime" => "2025-04-01"
    }
  end

  def agent(code, who)
    { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => code } ] }, "who" => who }
  end

  def provenance(target:, verifier:, assembler: { "reference" => EXTRACTOR }, author: nil)
    agents = [ agent("verifier", verifier), agent("assembler", assembler) ]
    agents << agent("author", author) if author
    {
      "resourceType" => "Provenance",
      "id" => "prov-#{target.tr('/', '-')}",
      "target" => [ { "reference" => target } ],
      "recorded" => "2025-04-02T10:00:00Z",
      "agent" => agents
    }
  end
end
