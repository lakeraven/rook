# frozen_string_literal: true

require "test_helper"
require "csv"
require "fileutils"
require "tmpdir"
require "rook/ingest"

# rook#157: SupplementalJoin resolves supplemental registration facts to
# primary-feed Patients by declared identifier. Synthetic data only.
class Rook::Ingest::SupplementalJoinTest < Minitest::Test
  FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
  BENEFICIARY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
  ELIGIBILITY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-eligibility-status"
  UNDETERMINED_EXTENSION = "https://terminology.lakeraven.com/StructureDefinition/supplemental-undetermined"
  LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
  OBS_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
  CHART_SYSTEM = "urn:example:rook:synthetic-chart"
  OTHER_SYSTEM = "urn:example:rook:synthetic-other"
  PRIMARY = Rook::SourceDescriptor.new(id: "synthetic-bulk", platform: :epic, channel: :primary_fhir)
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "synthetic-supplemental", platform: :epic, channel: :supplemental)
  SUPPLEMENTAL_B = Rook::SourceDescriptor.new(id: "synthetic-supplemental-b", platform: :epic, channel: :supplemental)
  BENEFICIARY = "beneficiary-class"
  ELIGIBILITY = "eligibility-status"

  # -- constants -------------------------------------------------------------

  def test_constants
    join = Rook::Ingest::SupplementalJoin
    assert_equal FACT_SYSTEM, join::FACT_SYSTEM
    assert_equal BENEFICIARY_SYSTEM, join::BENEFICIARY_SYSTEM
    assert_equal ELIGIBILITY_SYSTEM, join::ELIGIBILITY_SYSTEM
    assert_equal UNDETERMINED_EXTENSION, join::UNDETERMINED_EXTENSION
    assert_equal({ beneficiary_class: BENEFICIARY, eligibility: ELIGIBILITY }, join::ATTRIBUTES)
  end

  def test_rejected_error_is_a_standard_error
    assert_operator Rook::Ingest::SupplementalJoin::RejectedError, :<, StandardError
  end

  # -- resolved facts --------------------------------------------------------

  def test_resolved_fact_gains_a_patient_reference_and_keeps_its_identifier
    result = apply([ patient("P1"), *row_facts("P1", row: 1) ])
    facts = result.resources.select { |resource| resource["resourceType"] == "Observation" }
    assert_equal 2, facts.size
    facts.each do |fact|
      assert_equal "Patient/P1", fact.dig("subject", "reference")
      assert_equal({ "system" => CHART_SYSTEM, "value" => "P1" }, fact.dig("subject", "identifier"))
    end
  end

  def test_resources_keep_input_order
    input = [ patient("P1"), unrelated_observation("P1"), *row_facts("P1", row: 1), patient("P2"), *row_facts("P2", row: 2) ]
    result = apply(input)
    assert_equal(input.map { |resource| resource["id"] }, result.resources.map { |resource| resource["id"] })
  end

  def test_value_records_code_system_and_lineage
    result = apply([ patient("P1"), *row_facts("P1", row: 4, beneficiary: "01", eligibility: "D") ])
    beneficiary = result.value("P1", :beneficiary_class)
    assert_equal "01", beneficiary.code
    assert_equal BENEFICIARY_SYSTEM, beneficiary.system
    assert_equal SUPPLEMENTAL.id, beneficiary.source_id
    assert_equal "supp.csv", beneficiary.extract
    assert_equal 4, beneficiary.row
    assert_equal "ihs-registration", beneficiary.mapping
    assert_equal "1", beneficiary.mapping_version

    eligibility = result.value("P1", :eligibility)
    assert_equal "D", eligibility.code
    assert_equal ELIGIBILITY_SYSTEM, eligibility.system
    assert_equal 4, eligibility.row
  end

  def test_value_is_nil_for_a_patient_without_a_row
    result = apply([ patient("P1"), patient("P2"), *row_facts("P1", row: 1) ])
    assert_nil result.value("P2", :beneficiary_class)
    assert_nil result.value("P2", :eligibility)
  end

  def test_value_rejects_an_unknown_attribute
    result = apply([ patient("P1"), *row_facts("P1", row: 1) ])
    assert_raises(ArgumentError) { result.value("P1", :housing_status) }
  end

  def test_identifier_must_match_system_and_value_exactly
    input = [
      patient("P1"),
      *row_facts("P1", row: 1, system: OTHER_SYSTEM),
      *row_facts("p1", row: 2),
      *row_facts("P1 ", row: 3, extract: "supp-b.csv", source: SUPPLEMENTAL_B)
    ]
    result = apply(input)
    assert_nil result.value("P1", :beneficiary_class)
    assert_equal [ [ "supp.csv", 1 ], [ "supp.csv", 2 ], [ "supp-b.csv", 3 ] ],
                 result.unmatched.map { |entry| [ entry.extract, entry.row ] }
  end

  def test_patient_resolved_through_a_second_identifier
    p1 = patient("P1", identifiers: [ { "system" => OTHER_SYSTEM, "value" => "X-1" },
                                      { "system" => CHART_SYSTEM, "value" => "P1" } ])
    result = apply([ p1, *row_facts("P1", row: 1) ])
    assert_equal "01", result.value("P1", :beneficiary_class).code
    assert_empty result.unknown_patients
  end

  # -- unknown patients ------------------------------------------------------

  def test_patient_without_a_row_is_unknown_and_marked
    result = apply([ patient("P1"), patient("P2"), *row_facts("P1", row: 1) ])
    assert_equal [ "P2" ], result.unknown_patients
    p2 = result.resources.find { |resource| resource["resourceType"] == "Patient" && resource["id"] == "P2" }
    marker = Array(p2["extension"]).find { |ext| ext["url"] == UNDETERMINED_EXTENSION }
    assert marker, "P2 must carry the supplemental-undetermined extension"
    assert_kind_of String, marker["valueString"]
    refute_empty marker["valueString"].strip
  end

  def test_resolved_patient_is_not_marked
    result = apply([ patient("P1"), patient("P2"), *row_facts("P1", row: 1) ])
    p1 = result.resources.find { |resource| resource["resourceType"] == "Patient" && resource["id"] == "P1" }
    refute(Array(p1["extension"]).any? { |ext| ext["url"] == UNDETERMINED_EXTENSION })
  end

  def test_marker_keeps_existing_patient_extensions
    other = { "url" => "https://example.org/synthetic-extension", "valueBoolean" => true }
    result = apply([ patient("P2", extension: [ other ]) ])
    p2 = result.resources.first
    assert_includes p2["extension"], other
    assert(p2["extension"].any? { |ext| ext["url"] == UNDETERMINED_EXTENSION })
  end

  def test_unknown_patients_keep_input_order
    result = apply([ patient("P3"), patient("P1"), patient("P2"), *row_facts("P1", row: 1) ])
    assert_equal %w[P3 P2], result.unknown_patients
  end

  def test_no_supplemental_facts_marks_every_patient_unknown
    result = apply([ patient("P1"), patient("P2"), unrelated_observation("P1") ])
    assert_equal %w[P1 P2], result.unknown_patients
    patients = result.resources.select { |resource| resource["resourceType"] == "Patient" }
    patients.each do |resource|
      assert(Array(resource["extension"]).any? { |ext| ext["url"] == UNDETERMINED_EXTENSION })
    end
  end

  def test_unknown_value_is_not_defaulted_from_another_patient
    result = apply([ patient("P1"), patient("P2"), *row_facts("P1", row: 1, beneficiary: "01") ])
    assert_nil result.value("P2", :beneficiary_class)
    p2 = result.resources.find { |resource| resource["id"] == "P2" }
    refute(Array(p2["extension"]).any? { |ext| ext["url"] == Rook::Crs::Terminology::IHS_BENEFICIARY_EXT })
  end

  # -- unmatched rows --------------------------------------------------------

  def test_fact_for_an_unknown_patient_is_reported_and_left_out
    result = apply([ patient("P1"), *row_facts("P9", row: 1), *row_facts("P1", row: 2) ])
    assert_equal [ [ "supp.csv", 1 ] ], result.unmatched.map { |entry| [ entry.extract, entry.row ] }
    left = result.resources.select { |resource| resource["resourceType"] == "Observation" }
    assert_equal 2, left.size
    left.each { |fact| assert_equal "Patient/P1", fact.dig("subject", "reference") }
  end

  def test_unmatched_has_one_entry_per_row
    result = apply([ patient("P1"), *row_facts("P9", row: 1), *row_facts("P8", row: 2) ])
    assert_equal [ 1, 2 ], result.unmatched.map(&:row)
  end

  # -- passthrough and immutability -----------------------------------------

  def test_other_resources_pass_through_unchanged
    other = unrelated_observation("P1")
    result = apply([ patient("P1"), other, *row_facts("P1", row: 1) ])
    assert_equal other, result.resources[1]
  end

  def test_input_hashes_are_not_mutated
    input = [ patient("P1"), patient("P2"), *row_facts("P1", row: 1), *row_facts("P9", row: 2) ]
    snapshot = Marshal.load(Marshal.dump(input))
    apply(input)
    assert_equal snapshot, input
  end

  # -- rejections ------------------------------------------------------------

  def test_identifier_matching_two_patients_is_ambiguous
    input = [ patient("P1"), patient("P2", identifiers: [ { "system" => CHART_SYSTEM, "value" => "P1" } ]),
              *row_facts("P1", row: 1) ]
    assert_raises(Rook::Ingest::SupplementalJoin::RejectedError) { apply(input) }
  end

  def test_two_rows_resolving_to_one_patient_reject
    p1 = patient("P1", identifiers: [ { "system" => CHART_SYSTEM, "value" => "P1" },
                                      { "system" => OTHER_SYSTEM, "value" => "X-1" } ])
    input = [ p1, *row_facts("P1", row: 1), *row_facts("X-1", row: 2, system: OTHER_SYSTEM) ]
    error = assert_raises(Rook::Ingest::SupplementalJoin::RejectedError) { apply(input) }
    assert_includes error.message, "P1"
  end

  def test_two_extracts_resolving_to_one_patient_reject
    input = [ patient("P1"), *row_facts("P1", row: 1),
              *row_facts("P1", row: 1, extract: "supp-b.csv", source: SUPPLEMENTAL_B) ]
    error = assert_raises(Rook::Ingest::SupplementalJoin::RejectedError) { apply(input) }
    assert_includes error.message, "P1"
  end

  def test_primary_beneficiary_class_that_disagrees_rejects
    p1 = patient("P1", extension: [ { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => "02" } ])
    assert_raises(Rook::Ingest::SupplementalJoin::RejectedError) do
      apply([ p1, *row_facts("P1", row: 1, beneficiary: "01") ])
    end
  end

  def test_primary_beneficiary_class_that_agrees_is_accepted
    p1 = patient("P1", extension: [ { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => "01" } ])
    result = apply([ p1, *row_facts("P1", row: 1, beneficiary: "01") ])
    assert_equal "01", result.value("P1", :beneficiary_class).code
  end

  # -- through the ingest seam ----------------------------------------------

  def test_join_over_a_real_load
    dir = Dir.mktmpdir("supplemental_join")
    path = File.join(dir, "registration.csv")
    File.write(path, CSV.generate do |csv|
      csv << %w[patient_identifier_system patient_identifier beneficiary_class eligibility_status]
      csv << [ CHART_SYSTEM, "P1", "01", "C" ]
      csv << [ CHART_SYSTEM, "P9", "01", "C" ]
    end)
    mapping = Rook::Ingest::ReportMapping.load(File.expand_path("../../etc/supplemental_layouts/ihs-registration.yml", __dir__))
    primary = Rook::Ingest::ResourceFeed.new(resources: [ patient("P1"), patient("P2") ], source: PRIMARY)
    supplemental = Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: SUPPLEMENTAL)
    result = Rook::Ingest::SupplementalJoin.apply(Rook::Ingest.load(primary, supplemental),
                                                  registration_sources: [ SUPPLEMENTAL ])

    value = result.value("P1", :beneficiary_class)
    assert_equal "01", value.code
    assert_equal SUPPLEMENTAL.id, value.source_id
    assert_equal "registration.csv", value.extract
    assert_equal 1, value.row
    assert_equal [ "P2" ], result.unknown_patients
    assert_equal [ [ "registration.csv", 2 ] ], result.unmatched.map { |entry| [ entry.extract, entry.row ] }
  ensure
    FileUtils.remove_entry(dir) if dir && Dir.exist?(dir)
  end

  private

  def apply(resources)
    Rook::Ingest::SupplementalJoin.apply(resources, registration_sources: [ SUPPLEMENTAL, SUPPLEMENTAL_B ])
  end

  def patient(id, identifiers: nil, extension: nil)
    resource = {
      "resourceType" => "Patient",
      "id" => id,
      "identifier" => identifiers || [ { "system" => CHART_SYSTEM, "value" => id } ],
      "meta" => { "source" => PRIMARY.uri }
    }
    resource["extension"] = extension if extension
    resource
  end

  def unrelated_observation(patient_id)
    {
      "resourceType" => "Observation",
      "id" => "obs-#{patient_id}",
      "status" => "final",
      "code" => { "coding" => [ { "system" => "http://loinc.org", "code" => "4548-4" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "meta" => { "source" => PRIMARY.uri }
    }
  end

  # The two facts one accepted row yields, in the shape TabularFeed builds.
  def row_facts(identifier, row:, system: CHART_SYSTEM, beneficiary: "01", eligibility: "C",
                extract: "supp.csv", source: SUPPLEMENTAL)
    [
      fact(BENEFICIARY, BENEFICIARY_SYSTEM, beneficiary, identifier, system, row, extract, source),
      fact(ELIGIBILITY, ELIGIBILITY_SYSTEM, eligibility, identifier, system, row, extract, source)
    ]
  end

  def fact(fact_code, value_system, value_code, identifier, system, row, extract, source)
    {
      "resourceType" => "Observation",
      "id" => "fact-#{source.id}-#{extract}-#{row}-#{fact_code}",
      "status" => "final",
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY_SYSTEM, "code" => "social-history" } ] } ],
      "code" => { "coding" => [ { "system" => FACT_SYSTEM, "code" => fact_code } ] },
      "valueCodeableConcept" => { "coding" => [ { "system" => value_system, "code" => value_code } ] },
      "subject" => { "identifier" => { "system" => system, "value" => identifier } },
      "meta" => {
        "source" => source.uri,
        "extension" => [
          {
            "url" => LINEAGE_URL,
            "extension" => [
              { "url" => "extract", "valueString" => extract },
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
