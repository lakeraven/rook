# frozen_string_literal: true

require "test_helper"
require "date"
require "json"
require "rook/ingest"
require "rook/crs/national_gpra_report"

# rook#157: SupplementalJoin takes facts only from the sources the run
# declares as its supplemental registration file, and matches patient ids as
# exact strings. Synthetic data only.
class Rook::Ingest::SupplementalJoinSourcesAndIdsTest < Minitest::Test
  FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
  BENEFICIARY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
  ELIGIBILITY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-eligibility-status"
  UNDETERMINED_EXTENSION = "https://terminology.lakeraven.com/StructureDefinition/supplemental-undetermined"
  LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
  OBS_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
  CHART_SYSTEM = "urn:example:rook:synthetic-chart"
  PRIMARY = Rook::SourceDescriptor.new(id: "synthetic-bulk", platform: :epic, channel: :primary_fhir)
  REPORT = Rook::SourceDescriptor.new(id: "synthetic-report", platform: :epic, channel: :report_extract)
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "synthetic-supplemental", platform: :epic, channel: :supplemental)
  UNDECLARED = Rook::SourceDescriptor.new(id: "synthetic-supplemental-other", platform: :epic, channel: :supplemental)
  BENEFICIARY = "beneficiary-class"
  ELIGIBILITY = "eligibility-status"
  PERIOD = (Date.new(2025, 1, 1)..Date.new(2025, 12, 31)).freeze
  JOIN = Rook::Ingest::SupplementalJoin

  # -- registration_sources: ------------------------------------------------

  def test_registration_sources_is_a_required_keyword
    assert_includes JOIN.method(:apply).parameters, [ :keyreq, :registration_sources ]
  end

  def test_missing_registration_sources_raises
    assert_raises(ArgumentError) { JOIN.apply([ patient("P1") ]) }
  end

  def test_empty_registration_sources_is_allowed_and_nothing_is_a_fact
    facts = row_facts("P1", row: 1)
    input = [ patient("P1"), patient("P2"), *facts ]
    result = JOIN.apply(input, registration_sources: [])
    assert_equal %w[P1 P2], result.unknown_patients
    assert_nil result.value("P1", :beneficiary_class)
    assert_nil result.value("P1", :eligibility)
    assert_empty result.unmatched
    assert_equal facts, result.resources.select { |resource| resource["resourceType"] == "Observation" }
    assert marked?(find_patient(result, "P1"))
  end

  def test_registration_sources_must_be_an_array
    assert_argument_rejected(SUPPLEMENTAL)
    assert_argument_rejected(nil)
    assert_argument_rejected({ SUPPLEMENTAL.id => SUPPLEMENTAL })
  end

  def test_registration_sources_must_hold_source_descriptors
    assert_argument_rejected([ SUPPLEMENTAL.id ])
    assert_argument_rejected([ SUPPLEMENTAL.uri ])
    assert_argument_rejected([ SUPPLEMENTAL, nil ])
  end

  def test_registration_sources_must_be_on_the_supplemental_channel
    assert_argument_rejected([ PRIMARY ])
    assert_argument_rejected([ SUPPLEMENTAL, REPORT ])
    docs = Rook::SourceDescriptor.new(id: "synthetic-docs", platform: :epic, channel: :document_extracted)
    assert_argument_rejected([ docs ])
  end

  # -- look-alike facts: the owner's clinical-feed case ---------------------

  def test_look_alike_from_a_clinical_feed_through_a_real_load_leaves_the_field_undetermined
    resources = load_with_clinical_look_alike
    look_alike = resources.find { |resource| resource["id"] == "look-alike-P2" }
    snapshot = Marshal.load(Marshal.dump(look_alike))

    result = JOIN.apply(resources, registration_sources: [ SUPPLEMENTAL ])
    assert_nil result.value("P2", :beneficiary_class)
    assert_nil result.value("P2", :eligibility)
    assert_equal [ "P2" ], result.unknown_patients
    assert marked?(find_patient(result, "P2"))
    assert_equal "01", result.value("P1", :beneficiary_class).code
    refute marked?(find_patient(result, "P1"))
    assert_empty result.unmatched
    assert_equal snapshot, result.resources.find { |resource| resource["id"] == "look-alike-P2" }
  end

  def test_look_alike_from_a_clinical_feed_is_held_out_as_undetermined_by_crs
    result = JOIN.apply(load_with_clinical_look_alike, registration_sources: [ SUPPLEMENTAL ])
    report = Rook::Crs::NationalGpraReport.new(period: PERIOD, resources: result.resources)
    assert_includes report.undetermined_patients, "P2"
    refute_includes report.undetermined_patients, "P1"
    assert report.patient_records.find { |record| record.id == "P2" }.undetermined?
  end

  def test_hand_built_clinical_look_alike_matching_a_patient_exactly_sets_nothing
    look_alike = row_facts("P2", row: 1, source: PRIMARY)
    result = apply([ patient("P1"), patient("P2"), *look_alike, *row_facts("P1", row: 1) ])
    assert_undetermined(result, "P2")
    assert_equal [ "P2" ], result.unknown_patients
    assert_empty result.unmatched
  end

  # -- look-alike facts: other sources --------------------------------------

  def test_look_alike_from_a_report_extract_feed_with_row_lineage_sets_nothing
    result = apply([ patient("P2"), *row_facts("P2", row: 3, source: REPORT, extract: "report.csv") ])
    assert_undetermined(result, "P2")
    assert_empty result.unmatched
  end

  def test_look_alike_from_an_undeclared_supplemental_source_sets_nothing
    result = apply([ patient("P2"), *row_facts("P2", row: 1, source: UNDECLARED, extract: "other.csv") ])
    assert_undetermined(result, "P2")
    assert_empty result.unmatched
  end

  def test_look_alike_without_meta_source_sets_nothing_and_does_not_raise
    facts = row_facts("P2", row: 1).map { |fact| without_meta_source(fact) }
    result = apply([ patient("P2"), *facts ])
    assert_undetermined(result, "P2")
    assert_empty result.unmatched
    assert_equal facts, result.resources.drop(1)
  end

  def test_look_alike_with_a_foreign_meta_source_sets_nothing
    facts = row_facts("P2", row: 1).map do |fact|
      fact.merge("meta" => fact["meta"].merge("source" => "https://fhir.example.org/synthetic"))
    end
    result = apply([ patient("P2"), *facts ])
    assert_undetermined(result, "P2")
  end

  def test_look_alike_passes_through_unchanged_and_in_place
    look_alike = row_facts("P2", row: 1, source: PRIMARY)
    input = [ patient("P1"), look_alike[0], patient("P2"), look_alike[1], *row_facts("P1", row: 2) ]
    snapshot = Marshal.load(Marshal.dump(input))
    result = apply(input)

    assert_equal(input.map { |resource| resource["id"] }, result.resources.map { |resource| resource["id"] })
    assert_equal snapshot[1], result.resources[1]
    assert_equal snapshot[3], result.resources[3]
    refute result.resources[1]["subject"].key?("reference")
    assert_equal snapshot, input
  end

  def test_look_alike_for_an_unknown_identifier_is_not_unmatched
    result = apply([ patient("P1"), *row_facts("P9", row: 1, source: PRIMARY), *row_facts("P1", row: 1) ])
    assert_empty result.unmatched
    assert_equal 2, result.resources.count { |resource| resource.dig("subject", "identifier", "value") == "P9" }
  end

  def test_malformed_look_alike_from_an_undeclared_source_does_not_raise
    malformed = {
      "resourceType" => "Observation",
      "id" => "look-alike-malformed",
      "code" => { "coding" => [ { "system" => FACT_SYSTEM, "code" => "housing-status" },
                                { "system" => FACT_SYSTEM, "code" => BENEFICIARY } ] },
      "subject" => { "reference" => "Patient/P1" },
      "meta" => { "source" => PRIMARY.uri }
    }
    snapshot = Marshal.load(Marshal.dump(malformed))
    result = apply([ patient("P1"), malformed ])
    assert_equal snapshot, result.resources[1]
    assert_equal [ "P1" ], result.unknown_patients
  end

  def test_malformed_look_alike_without_meta_source_does_not_raise
    malformed = without_meta_source(row_facts("P1", row: 1).first)
    malformed["valueCodeableConcept"] = { "coding" => [] }
    result = apply([ patient("P1"), malformed ])
    assert_equal [ "P1" ], result.unknown_patients
  end

  def test_malformed_fact_from_a_declared_source_still_rejects
    malformed = row_facts("P1", row: 1).first
    malformed["valueCodeableConcept"] = { "coding" => [] }
    assert_raises(JOIN::RejectedError) { apply([ patient("P1"), malformed ]) }
  end

  def test_declared_fact_without_row_lineage_still_rejects
    fact = row_facts("P1", row: 1).first
    fact["meta"] = { "source" => SUPPLEMENTAL.uri }
    assert_raises(JOIN::RejectedError) { apply([ patient("P1"), fact ]) }
  end

  # -- look-alike beside a real row -----------------------------------------

  def test_real_row_wins_over_a_look_alike_for_the_same_patient
    input = [ patient("P1"), *row_facts("P1", row: 1), *row_facts("P1", row: 7, source: PRIMARY) ]
    result = apply(input)
    beneficiary = result.value("P1", :beneficiary_class)
    assert_equal "01", beneficiary.code
    assert_equal SUPPLEMENTAL.id, beneficiary.source_id
    assert_equal 1, beneficiary.row
    assert_equal SUPPLEMENTAL.id, result.value("P1", :eligibility).source_id
    assert_empty result.unknown_patients
    refute marked?(find_patient(result, "P1"))
  end

  def test_look_alike_with_a_different_value_changes_nothing
    input = [ patient("P1"), *row_facts("P1", row: 1, beneficiary: "01", eligibility: "C"),
              *row_facts("P1", row: 1, beneficiary: "02", eligibility: "I", source: UNDECLARED) ]
    result = apply(input)
    assert_equal "01", result.value("P1", :beneficiary_class).code
    assert_equal "C", result.value("P1", :eligibility).code
    assert_equal SUPPLEMENTAL.id, result.value("P1", :beneficiary_class).source_id
  end

  def test_look_alike_before_the_real_row_changes_nothing
    input = [ patient("P1"), *row_facts("P1", row: 7, beneficiary: "02", source: REPORT, extract: "report.csv"),
              *row_facts("P1", row: 1) ]
    result = apply(input)
    assert_equal "01", result.value("P1", :beneficiary_class).code
    assert_equal 1, result.value("P1", :beneficiary_class).row
  end

  def test_look_alike_does_not_conflict_with_a_primary_beneficiary_class
    p1 = patient("P1", extension: [ { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => "01" } ])
    input = [ p1, *row_facts("P1", row: 1, beneficiary: "01"), *row_facts("P1", row: 2, beneficiary: "02", source: PRIMARY) ]
    assert_equal "01", apply(input).value("P1", :beneficiary_class).code
  end

  def test_look_alike_and_its_real_twin_facts_keep_their_own_references
    real = row_facts("P1", row: 1)
    look_alike = row_facts("P1", row: 7, source: PRIMARY)
    result = apply([ patient("P1"), *real, *look_alike ])
    by_id = result.resources.to_h { |resource| [ resource["id"], resource ] }
    real.each { |fact| assert_equal "Patient/P1", by_id.fetch(fact["id"]).dig("subject", "reference") }
    look_alike.each { |fact| assert_equal fact, by_id.fetch(fact["id"]) }
  end

  # -- exact-string ids -----------------------------------------------------

  def test_padded_row_identifier_does_not_join_an_integer_identifier_value
    result = apply([ patient("P12", identifiers: [ { "system" => CHART_SYSTEM, "value" => 12 } ]),
                     *row_facts("0012", row: 1) ])
    assert_nil result.value("P12", :beneficiary_class)
    assert_equal [ "P12" ], result.unknown_patients
    assert marked?(find_patient(result, "P12"))
    assert_equal [ [ SUPPLEMENTAL.id, "supp.csv", 1 ] ], unmatched_rows(result)
  end

  def test_padded_row_identifier_does_not_join_an_unpadded_string_identifier_value
    result = apply([ patient("P12", identifiers: [ { "system" => CHART_SYSTEM, "value" => "12" } ]),
                     *row_facts("0012", row: 1) ])
    assert_nil result.value("P12", :beneficiary_class)
    assert_equal [ "P12" ], result.unknown_patients
    assert marked?(find_patient(result, "P12"))
    assert_equal [ [ SUPPLEMENTAL.id, "supp.csv", 1 ] ], unmatched_rows(result)
  end

  def test_padded_row_identifier_against_both_integer_and_string_identifiers
    input = [ patient("P12", identifiers: [ { "system" => CHART_SYSTEM, "value" => 12 } ]),
              patient("P13", identifiers: [ { "system" => CHART_SYSTEM, "value" => "12" } ]),
              *row_facts("0012", row: 1) ]
    result = apply(input)
    assert_equal %w[P12 P13], result.unknown_patients
    assert_equal [ [ SUPPLEMENTAL.id, "supp.csv", 1 ] ], unmatched_rows(result)
    refute(result.resources.any? { |resource| resource["resourceType"] == "Observation" })
  end

  def test_patient_with_an_integer_id_is_never_joined_to
    p12 = patient(12, identifiers: [ { "system" => CHART_SYSTEM, "value" => "0012" } ])
    result = apply([ p12, *row_facts("0012", row: 1) ])
    assert_nil result.value(12, :beneficiary_class)
    assert_nil result.value("12", :beneficiary_class)
    assert_nil result.value("12", :eligibility)
    assert_equal [ 12 ], result.unknown_patients
    assert marked?(find_patient(result, 12))
    assert_equal [ [ SUPPLEMENTAL.id, "supp.csv", 1 ] ], unmatched_rows(result)
    refute(result.resources.any? { |resource| resource["resourceType"] == "Observation" })
  end

  def test_string_and_integer_patient_ids_do_not_collide
    one = patient("1", identifiers: [ { "system" => CHART_SYSTEM, "value" => "A1" } ])
    integer_one = patient(1, identifiers: [ { "system" => CHART_SYSTEM, "value" => "B1" } ])
    result = apply([ one, integer_one, *row_facts("A1", row: 1, beneficiary: "01") ])

    assert_equal "01", result.value("1", :beneficiary_class).code
    assert_nil result.value(1, :beneficiary_class)
    assert_nil result.value(1, :eligibility)
    assert_equal [ 1 ], result.unknown_patients
    refute_includes result.unknown_patients, "1"
    refute marked?(find_patient(result, "1"))
    assert marked?(find_patient(result, 1))
    assert_empty result.unmatched
  end

  def test_value_does_not_coerce_its_patient_id_argument
    result = apply([ patient("12"), *row_facts("12", row: 1) ])
    assert_equal "01", result.value("12", :beneficiary_class).code
    assert_nil result.value(12, :beneficiary_class)
  end

  def test_integer_id_patient_input_is_not_mutated
    input = [ patient(12, identifiers: [ { "system" => CHART_SYSTEM, "value" => "0012" } ]), *row_facts("0012", row: 1) ]
    snapshot = Marshal.load(Marshal.dump(input))
    apply(input)
    assert_equal snapshot, input
  end

  private

  def apply(resources)
    JOIN.apply(resources, registration_sources: [ SUPPLEMENTAL ])
  end

  # The rejection must come from the join's own check, not from Ruby not
  # knowing the keyword.
  def assert_argument_rejected(sources)
    error = assert_raises(ArgumentError) { JOIN.apply([ patient("P1") ], registration_sources: sources) }
    refute_match(/unknown keyword/, error.message)
  end

  def assert_undetermined(result, id)
    assert_nil result.value(id, :beneficiary_class)
    assert_nil result.value(id, :eligibility)
    assert_includes result.unknown_patients, id
    assert marked?(find_patient(result, id))
  end

  # P1 and P2 through a real Rook::Ingest.load: the clinical (primary) feed
  # carries a fact-shaped beneficiary Observation for P2, with row lineage;
  # the declared supplemental feed carries P1's row.
  def load_with_clinical_look_alike
    look_alike = row_facts("P2", row: 1, extract: "clinical.csv").first.merge("id" => "look-alike-P2")
    primary = Rook::Ingest::ResourceFeed.new(resources: [ patient("P1"), patient("P2"), look_alike ], source: PRIMARY)
    supplemental = Rook::Ingest::ResourceFeed.new(resources: row_facts("P1", row: 1), source: SUPPLEMENTAL)
    resources = Rook::Ingest.load(primary, supplemental)
    loaded = resources.find { |resource| resource["id"] == "look-alike-P2" }
    assert_equal PRIMARY.uri, loaded.dig("meta", "source")
    resources
  end

  def unmatched_rows(result)
    result.unmatched.map { |entry| [ entry.source_id, entry.extract, entry.row ] }
  end

  def find_patient(result, id)
    result.resources.find { |resource| resource["resourceType"] == "Patient" && resource["id"].eql?(id) }
  end

  def marked?(patient)
    Array(patient["extension"]).any? { |ext| ext["url"] == UNDETERMINED_EXTENSION }
  end

  def without_meta_source(fact)
    fact.merge("meta" => fact["meta"].except("source"))
  end

  def patient(id, identifiers: nil, extension: nil)
    resource = {
      "resourceType" => "Patient",
      "id" => id,
      "identifier" => identifiers || [ { "system" => CHART_SYSTEM, "value" => id } ],
      "gender" => "female",
      "birthDate" => "1970-01-15",
      "meta" => { "source" => PRIMARY.uri }
    }
    resource["extension"] = extension if extension
    resource
  end

  # The two facts one accepted row yields, in the shape TabularFeed builds.
  def row_facts(identifier, row:, beneficiary: "01", eligibility: "C", extract: "supp.csv", source: SUPPLEMENTAL)
    [
      fact(BENEFICIARY, BENEFICIARY_SYSTEM, beneficiary, identifier, row, extract, source),
      fact(ELIGIBILITY, ELIGIBILITY_SYSTEM, eligibility, identifier, row, extract, source)
    ]
  end

  def fact(fact_code, value_system, value_code, identifier, row, extract, source)
    {
      "resourceType" => "Observation",
      "id" => "fact-#{source.id}-#{extract}-#{row}-#{identifier}-#{fact_code}",
      "status" => "final",
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY_SYSTEM, "code" => "social-history" } ] } ],
      "code" => { "coding" => [ { "system" => FACT_SYSTEM, "code" => fact_code } ] },
      "valueCodeableConcept" => { "coding" => [ { "system" => value_system, "code" => value_code } ] },
      "subject" => { "identifier" => { "system" => CHART_SYSTEM, "value" => identifier } },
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
