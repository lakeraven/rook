# frozen_string_literal: true

require "test_helper"
require "rook/ingest/bulk_export"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each test then fails on the missing constant
end

# rook#158: a Bulk FHIR export supplies the elements of the resources it
# actually carried, read from a data table keyed by resource type (and by
# observation category for Observation). It never supplies the IHS
# registration elements. Synthetic resources only.
class Rook::Ingest::BulkExportSuppliedElementsTest < Minitest::Test
  BULK = Rook::Ingest::BulkExport
  SOURCE = Rook::SourceDescriptor.new(id: "cov-bulk", platform: :epic, channel: :primary_fhir)
  CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"

  def observation(id, category, system: CATEGORY_SYSTEM)
    {
      "resourceType" => "Observation", "id" => id, "status" => "final",
      "category" => [ { "coding" => [ { "system" => system, "code" => category } ] } ],
      "code" => { "coding" => [ { "system" => "http://loinc.org", "code" => "4548-4" } ] },
      "subject" => { "reference" => "Patient/cov-p1" }
    }
  end

  def patient
    {
      "resourceType" => "Patient", "id" => "cov-p1", "birthDate" => "1970-01-15",
      "extension" => [
        { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
        { "url" => Rook::Crs::Terminology::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
      ]
    }
  end

  def subject_resource(type, id)
    { "resourceType" => type, "id" => id, "subject" => { "reference" => "Patient/cov-p1" } }
  end

  def loaded(resources)
    Rook::Ingest.load(Rook::Ingest::ResourceFeed.new(resources: resources, source: SOURCE))
  end

  def supplied(resources)
    BULK.supplied_elements(loaded(resources))
  end

  def test_supplied_elements_table_is_the_declared_data
    table = BULK::SUPPLIED_ELEMENTS
    assert_predicate table, :frozen?
    assert_equal [ "patient-demographics" ], table.fetch("Patient")
    assert_equal [ "encounters" ], table.fetch("Encounter")
    assert_equal [ "diagnoses" ], table.fetch("Condition")
    assert_equal [ "procedures" ], table.fetch("Procedure")
    assert_equal [ "immunizations" ], table.fetch("Immunization")
    assert_equal(
      { "laboratory" => [ "lab-results" ], "vital-signs" => [ "vital-signs" ],
        "survey" => [ "screenings" ], "exam" => [ "screenings" ] },
      table.fetch("Observation")
    )
  end

  def test_supplies_the_elements_of_the_resources_present_in_elements_order
    resources = [
      observation("cov-obs-lab", "laboratory"),
      subject_resource("Condition", "cov-cond-1"),
      subject_resource("Encounter", "cov-enc-1"),
      patient
    ]
    assert_equal %w[patient-demographics encounters diagnoses lab-results], supplied(resources)
  end

  def test_a_type_with_no_resources_supplies_nothing
    assert_equal [ "encounters" ], supplied([ subject_resource("Encounter", "cov-enc-1") ])
  end

  def test_no_resources_supply_nothing
    assert_equal [], BULK.supplied_elements([])
  end

  def test_observation_categories_map_to_their_elements_without_duplicates
    resources = [
      observation("cov-obs-vs", "vital-signs"),
      observation("cov-obs-survey", "survey"),
      observation("cov-obs-exam", "exam")
    ]
    assert_equal %w[vital-signs screenings], supplied(resources)
  end

  def test_an_observation_with_no_category_in_the_table_supplies_nothing
    resources = [
      observation("cov-obs-social", "social-history"),
      observation("cov-obs-foreign", "laboratory", system: "urn:cov:not-the-category-system"),
      subject_resource("Observation", "cov-obs-none")
    ]
    assert_equal [], supplied(resources)
  end

  def test_a_type_not_in_the_table_supplies_nothing
    assert_equal [], supplied([ subject_resource("AllergyIntolerance", "cov-allergy-1") ])
  end

  def test_never_supplies_the_ihs_registration_elements_even_with_patient_extensions
    elements = supplied([ patient ])

    assert_equal [ "patient-demographics" ], elements
    refute_includes elements, "ihs-beneficiary-class"
    refute_includes elements, "gpra-community"
  end

  def test_a_loaded_result_supplies_its_resources_elements
    resources = loaded([ patient, observation("cov-obs-lab", "laboratory") ])
    result = BULK::Result.new(resources: resources, patient_count: 1, transaction_time: "2027-01-04T00:00:00Z",
      error: nil, report: "loaded 1 patients", provenance: { status: :loaded })

    assert_predicate result, :loaded?
    assert_equal %w[patient-demographics lab-results], result.supplied_elements
  end

  def test_a_failed_result_supplies_nothing
    result = BULK::Result.new(resources: nil, patient_count: nil, transaction_time: nil,
      error: "export failed", report: "could not read: export failed", provenance: { status: :could_not_read })

    refute_predicate result, :loaded?
    assert_equal [], result.supplied_elements
  end
end
