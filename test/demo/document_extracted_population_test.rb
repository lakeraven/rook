# frozen_string_literal: true

require "test_helper"
require "rook/demo"

# DEMO / REFERENCE ONLY. rook#202 on the demo path: SyntheticPopulation builds
# patients only from counted resources, so an unconfirmed extracted PHQ-9
# moves no demo GPRA depression numerator and is listed instead.
class Rook::Demo::DocumentExtractedPopulationTest < Minitest::Test
  PERIOD = Rook::ReportingPeriod.new(Date.new(2025, 1, 1), Date.new(2025, 12, 31))
  # Literals on purpose: the file must load before the constants exist.
  TAG_SYSTEM = "urn:lakeraven:source-channel"
  EXTRACTED_TAG = { "system" => TAG_SYSTEM, "code" => "document_extracted" }.freeze
  PARTICIPANT_TYPE = "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
  DOCS_SOURCE = "urn:lakeraven:source:demo-docs"
  FHIR_SOURCE = "urn:lakeraven:source:demo-fhir"
  VERIFIER = "Practitioner/example-clinician"
  PATIENT_ID = "zztest-alpha"

  def test_without_a_screening_the_patient_is_outside_the_numerator
    population = Rook::Demo::SyntheticPopulation.new(resources: [ patient ])

    assert_equal [ PATIENT_ID ], denominator_ids(population)
    assert_empty numerator_ids(population)
  end

  def test_primary_screening_counts_exactly_as_before
    baseline = Rook::Demo::SyntheticPopulation.new(resources: [ patient.except("meta"), screening.except("meta") ])
    population = Rook::Demo::SyntheticPopulation.new(resources: [ patient, screening ])

    assert_equal [ PATIENT_ID ], numerator_ids(population)
    assert_equal numerator_ids(baseline), numerator_ids(population)
    assert_empty population.excluded_unconfirmed
    assert_empty population.confirmed_extracted
  end

  def test_unconfirmed_extracted_screening_does_not_count
    population = Rook::Demo::SyntheticPopulation.new(resources: [ patient, extracted(screening) ])

    assert_equal [ PATIENT_ID ], denominator_ids(population)
    assert_empty numerator_ids(population), "an unconfirmed extracted screening counted"
    assert_empty population.patients.first.observations
  end

  def test_unconfirmed_extracted_screening_is_listed_as_could_not_determine
    population = Rook::Demo::SyntheticPopulation.new(resources: [ patient, extracted(screening) ])

    assert_equal 1, population.excluded_unconfirmed.size
    entry = population.excluded_unconfirmed.first
    assert_equal [ "Observation", "obs-phq9", "demo-docs", "could not determine" ],
      [ entry.resource_type, entry.id, entry.source_id, entry.status ]
    refute_includes entry.inspect, "ZZTEST"
    assert_empty population.confirmed_extracted
  end

  def test_confirmed_extracted_screening_counts
    population = Rook::Demo::SyntheticPopulation.new(
      resources: [ patient, extracted(screening), confirmation("Observation/obs-phq9"), clinician ]
    )

    assert_equal [ PATIENT_ID ], numerator_ids(population)
    assert_empty population.excluded_unconfirmed
    entry = population.confirmed_extracted.first
    assert_equal [ "Observation", "obs-phq9", "document_extracted", VERIFIER ],
      [ entry.resource_type, entry.id, entry.channel, entry.verifier ]
  end

  def test_a_confirmation_whose_verifier_is_not_on_record_does_not_count
    population = Rook::Demo::SyntheticPopulation.new(
      resources: [ patient, extracted(screening), confirmation("Observation/obs-phq9") ]
    )

    assert_empty numerator_ids(population), "a verifier with no Practitioner resource confirmed the screening"
    assert_equal [ "obs-phq9" ], population.excluded_unconfirmed.map(&:id)
  end

  def test_ingest_builds_only_from_counted_resources
    primary_source = Rook::SourceDescriptor.new(id: "demo-fhir", platform: :rpms, channel: :primary_fhir)
    docs_source = Rook::SourceDescriptor.new(id: "demo-docs", platform: :rpms, channel: :document_extracted)

    population = Rook::Demo::SyntheticPopulation.ingest(
      Rook::Ingest::ResourceFeed.new(resources: [ patient.except("meta") ], source: primary_source),
      Rook::Ingest::ResourceFeed.new(resources: [ screening.except("meta") ], source: docs_source)
    )

    assert_empty numerator_ids(population)
    assert_equal [ "demo-docs" ], population.excluded_unconfirmed.map(&:source_id)
  end

  def test_ingest_counts_a_confirmed_extracted_screening
    primary_source = Rook::SourceDescriptor.new(id: "demo-fhir", platform: :rpms, channel: :primary_fhir)
    docs_source = Rook::SourceDescriptor.new(id: "demo-docs", platform: :rpms, channel: :document_extracted)

    population = Rook::Demo::SyntheticPopulation.ingest(
      Rook::Ingest::ResourceFeed.new(
        resources: [ patient.except("meta"), confirmation("Observation/obs-phq9").except("meta"), clinician.except("meta") ],
        source: primary_source
      ),
      Rook::Ingest::ResourceFeed.new(resources: [ screening.except("meta") ], source: docs_source)
    )

    assert_equal [ PATIENT_ID ], numerator_ids(population)
    assert_equal [ "document_extracted" ], population.confirmed_extracted.map(&:channel)
  end

  private

  def measure
    Rook::Demo::Measures::Gpra::DepressionScreening.new
  end

  def numerator_ids(population)
    measure.numerator(population.patients, PERIOD).map(&:id)
  end

  def denominator_ids(population)
    measure.denominator(population.patients, PERIOD).map(&:id)
  end

  def patient
    {
      "resourceType" => "Patient",
      "id" => PATIENT_ID,
      "name" => [ { "family" => "ZZTEST", "given" => [ "ALPHA" ] } ],
      "gender" => "female",
      "birthDate" => "1980-05-01",
      "meta" => { "source" => FHIR_SOURCE }
    }
  end

  def screening
    {
      "resourceType" => "Observation",
      "id" => "obs-phq9",
      "status" => "final",
      "code" => { "coding" => [ { "system" => "http://loinc.org", "code" => "44261-6" } ] },
      "valueQuantity" => { "value" => 4 },
      "subject" => { "reference" => "Patient/#{PATIENT_ID}" },
      "effectiveDateTime" => "2025-04-01",
      "meta" => { "source" => FHIR_SOURCE }
    }
  end

  def extracted(resource)
    resource.merge("meta" => { "source" => DOCS_SOURCE, "tag" => [ EXTRACTED_TAG.dup ] })
  end

  # The verifier on record: a Practitioner on the primary feed.
  def clinician
    { "resourceType" => "Practitioner", "id" => "example-clinician", "name" => [ { "text" => "EXAMPLE,CLINICIAN" } ],
      "meta" => { "source" => FHIR_SOURCE } }
  end

  def confirmation(target)
    {
      "resourceType" => "Provenance",
      "id" => "prov-#{target.tr('/', '-')}",
      "target" => [ { "reference" => target } ],
      "recorded" => "2025-04-02T10:00:00Z",
      "agent" => [
        { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => "verifier" } ] },
          "who" => { "reference" => VERIFIER } },
        { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => "assembler" } ] },
          "who" => { "reference" => "Device/synthetic-extractor" } }
      ],
      "meta" => { "source" => FHIR_SOURCE }
    }
  end
end
