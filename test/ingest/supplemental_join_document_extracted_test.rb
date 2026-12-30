# frozen_string_literal: true

require "test_helper"
require "rook/ingest"
require "rook/extracted_evidence"

# rook#157: SupplementalJoin takes registration facts only from the
# supplemental file. Resources on the document_extracted channel are never
# facts and never join targets. Synthetic data only.
class Rook::Ingest::SupplementalJoinDocumentExtractedTest < Minitest::Test
  FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
  BENEFICIARY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
  ELIGIBILITY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-eligibility-status"
  UNDETERMINED_EXTENSION = "https://terminology.lakeraven.com/StructureDefinition/supplemental-undetermined"
  LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
  OBS_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
  CHART_SYSTEM = "urn:example:rook:synthetic-chart"
  PRIMARY = Rook::SourceDescriptor.new(id: "synthetic-bulk", platform: :epic, channel: :primary_fhir)
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "synthetic-supplemental", platform: :epic, channel: :supplemental)
  DOCS = Rook::SourceDescriptor.new(id: "synthetic-docs", platform: :epic, channel: :document_extracted)
  BENEFICIARY = "beneficiary-class"
  ELIGIBILITY = "eligibility-status"

  # -- tagged facts ----------------------------------------------------------

  def test_tagged_facts_do_not_resolve_a_patient
    input = [ patient("P1"), patient("P2"), *tagged(row_facts("P2", row: 1)) ]
    result = apply(input)
    assert_equal %w[P1 P2], result.unknown_patients
    assert_nil result.value("P2", :beneficiary_class)
    assert_nil result.value("P2", :eligibility)
    assert_empty result.unmatched
  end

  def test_tagged_facts_leave_the_patient_marked
    result = apply([ patient("P2"), *tagged(row_facts("P2", row: 1)) ])
    assert marked?(find_patient(result, "P2"))
  end

  def test_tagged_fact_passes_through_unchanged_and_in_place
    facts = tagged(row_facts("P2", row: 1))
    input = [ patient("P1"), facts[0], patient("P2"), facts[1], *row_facts("P1", row: 2) ]
    snapshot = Marshal.load(Marshal.dump(input))
    result = apply(input)

    assert_equal(input.map { |resource| resource["id"] }, result.resources.map { |resource| resource["id"] })
    assert_equal snapshot[1], result.resources[1]
    assert_equal snapshot[3], result.resources[3]
    refute result.resources[1]["subject"].key?("reference")
    assert Rook::ExtractedEvidence.document_extracted?(result.resources[1])
    assert_equal snapshot, input
  end

  def test_tagged_fact_for_an_unknown_identifier_is_not_unmatched
    result = apply([ patient("P1"), *tagged(row_facts("P9", row: 1)) ])
    assert_empty result.unmatched
  end

  def test_tagged_fact_does_not_conflict_with_the_real_row
    input = [ patient("P1"), *row_facts("P1", row: 1), *tagged(row_facts("P1", row: 7, beneficiary: "02")) ]
    result = apply(input)
    assert_equal "01", result.value("P1", :beneficiary_class).code
    assert_equal 1, result.value("P1", :beneficiary_class).row
    assert_empty result.unknown_patients
  end

  def test_malformed_tagged_fact_shaped_observation_does_not_raise
    malformed = tag(
      "resourceType" => "Observation",
      "id" => "fact-malformed",
      "code" => { "coding" => [ { "system" => FACT_SYSTEM, "code" => "housing-status" },
                                { "system" => FACT_SYSTEM, "code" => BENEFICIARY } ] },
      "subject" => { "reference" => "Patient/P1" }
    )
    snapshot = Marshal.load(Marshal.dump(malformed))
    result = apply([ patient("P1"), malformed ])
    assert_equal snapshot, result.resources[1]
    assert_equal [ "P1" ], result.unknown_patients
  end

  # -- tagged patients -------------------------------------------------------

  def test_tagged_patient_sharing_an_identifier_does_not_make_a_row_ambiguous
    shadow = tag(patient("P2X", identifiers: [ { "system" => CHART_SYSTEM, "value" => "P1" } ]))
    result = apply([ patient("P1"), shadow, *row_facts("P1", row: 1) ])
    assert_equal "01", result.value("P1", :beneficiary_class).code
    assert_nil result.value("P2X", :beneficiary_class)
    assert_equal [ "P2X" ], result.unknown_patients
  end

  def test_row_for_a_tagged_only_identifier_is_unmatched
    input = [ patient("P1"), tag(patient("P3")), *row_facts("P3", row: 4) ]
    result = apply(input)
    assert_equal [ [ SUPPLEMENTAL.id, "supp.csv", 4 ] ],
                 result.unmatched.map { |entry| [ entry.source_id, entry.extract, entry.row ] }
    assert_nil result.value("P3", :beneficiary_class)
    assert_equal %w[P1 P3], result.unknown_patients
    refute(result.resources.any? { |resource| resource["resourceType"] == "Observation" })
  end

  def test_tagged_patient_is_unknown_and_marked
    input = [ patient("P1"), tag(patient("P3")), *row_facts("P1", row: 1) ]
    result = apply(input)
    assert_equal [ "P3" ], result.unknown_patients
    p3 = find_patient(result, "P3")
    assert marked?(p3)
    assert Rook::ExtractedEvidence.document_extracted?(p3)
    refute marked?(find_patient(result, "P1"))
  end

  def test_tagged_patient_is_marked_even_when_an_untagged_patient_shares_its_id
    input = [ patient("P1"), tag(patient("P1")), *row_facts("P1", row: 1) ]
    result = apply(input)
    untagged, tagged_patient = result.resources.select { |resource| resource["resourceType"] == "Patient" }
    refute marked?(untagged)
    assert marked?(tagged_patient)
    assert_includes result.unknown_patients, "P1"
  end

  def test_tagged_patient_input_is_not_mutated
    input = [ tag(patient("P3")), *row_facts("P3", row: 1) ]
    snapshot = Marshal.load(Marshal.dump(input))
    apply(input)
    assert_equal snapshot, input
  end

  # -- untagged behaviour ----------------------------------------------------

  def test_untagged_facts_still_resolve
    result = apply([ patient("P1"), patient("P2"), *row_facts("P2", row: 1) ])
    assert_equal [ "P1" ], result.unknown_patients
    assert_equal "01", result.value("P2", :beneficiary_class).code
  end

  private

  def apply(resources)
    Rook::Ingest::SupplementalJoin.apply(resources, registration_sources: [ SUPPLEMENTAL ])
  end

  def tag(resource)
    Rook::ExtractedEvidence.tag(resource, DOCS)
  end

  def tagged(resources)
    resources.map { |resource| tag(resource) }
  end

  def find_patient(result, id)
    result.resources.find { |resource| resource["resourceType"] == "Patient" && resource["id"] == id }
  end

  def marked?(patient)
    Array(patient["extension"]).any? { |ext| ext["url"] == UNDETERMINED_EXTENSION }
  end

  def patient(id, identifiers: nil)
    {
      "resourceType" => "Patient",
      "id" => id,
      "identifier" => identifiers || [ { "system" => CHART_SYSTEM, "value" => id } ],
      "meta" => { "source" => PRIMARY.uri }
    }
  end

  # The two facts one accepted row yields, in the shape TabularFeed builds.
  def row_facts(identifier, row:, beneficiary: "01", eligibility: "C")
    [
      fact(BENEFICIARY, BENEFICIARY_SYSTEM, beneficiary, identifier, row),
      fact(ELIGIBILITY, ELIGIBILITY_SYSTEM, eligibility, identifier, row)
    ]
  end

  def fact(fact_code, value_system, value_code, identifier, row)
    {
      "resourceType" => "Observation",
      "id" => "fact-#{SUPPLEMENTAL.id}-supp.csv-#{row}-#{fact_code}",
      "status" => "final",
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY_SYSTEM, "code" => "social-history" } ] } ],
      "code" => { "coding" => [ { "system" => FACT_SYSTEM, "code" => fact_code } ] },
      "valueCodeableConcept" => { "coding" => [ { "system" => value_system, "code" => value_code } ] },
      "subject" => { "identifier" => { "system" => CHART_SYSTEM, "value" => identifier } },
      "meta" => {
        "source" => SUPPLEMENTAL.uri,
        "extension" => [
          {
            "url" => LINEAGE_URL,
            "extension" => [
              { "url" => "extract", "valueString" => "supp.csv" },
              { "url" => "row", "valueInteger" => row },
              { "url" => "mapping", "valueString" => "ihs-registration" },
              { "url" => "mappingVersion", "valueString" => "1" }
            ]
          }
        ]
      }
    }
  end
end
