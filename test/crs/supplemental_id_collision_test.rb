# frozen_string_literal: true

require "test_helper"
require "rook/ingest"
require "rook/crs/national_gpra_report"
require_relative "site_profile_report_support"

# rook#157: ids are exact strings, so Patients 1 (Integer) and "1" (String)
# are two patients. CRS keys records by the id's text, and a "Patient/1"
# reference cannot say which of them it means, so the record for "1" is
# could-not-determine in either input order, joined or not. Synthetic
# patients only.
class SupplementalIdCollisionTest < Minitest::Test
  include SiteProfileReportSupport

  FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
  BENEFICIARY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
  ELIGIBILITY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-eligibility-status"
  LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
  OBS_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
  CHART_SYSTEM = "urn:example:rook:synthetic-chart"
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "synthetic-supplemental", platform: :epic, channel: :supplemental)

  # -- after a real SupplementalJoin.apply ----------------------------------

  def test_integer_id_first_then_joined_string_id_is_undetermined
    report = joined_report(integer_first: true)
    assert collision_record(report).undetermined?
    assert_includes report.undetermined_patients, "1"
  end

  def test_joined_string_id_first_then_integer_id_is_undetermined
    report = joined_report(integer_first: false)
    assert collision_record(report).undetermined?
    assert_includes report.undetermined_patients, "1"
  end

  def test_joined_collision_is_in_no_membership_in_either_order
    [ true, false ].each do |integer_first|
      report = joined_report(integer_first: integer_first)
      CANONICAL_LABELS.each do |label|
        refute report.in_denominator?("1", label), "#{label} denominator, integer_first=#{integer_first}"
        refute report.in_numerator?("1", label), "#{label} numerator, integer_first=#{integer_first}"
      end
    end
  end

  def test_joined_neighbour_with_a_row_stays_determined_in_either_order
    [ true, false ].each do |integer_first|
      report = joined_report(integer_first: integer_first)
      refute record(report, "P2").undetermined?, "integer_first=#{integer_first}"
      refute_includes report.undetermined_patients, "P2"
      assert_includes report.memberships.dig(POOR, :denominator), "P2"
    end
  end

  # -- the same collision with no join (no marker on either Patient) --------

  def test_unjoined_integer_id_first_is_undetermined
    report = unjoined_report(integer_first: true)
    assert collision_record(report).undetermined?
    assert_includes report.undetermined_patients, "1"
  end

  def test_unjoined_string_id_first_is_undetermined
    report = unjoined_report(integer_first: false)
    assert collision_record(report).undetermined?
    assert_includes report.undetermined_patients, "1"
  end

  def test_unjoined_neighbour_stays_determined_in_either_order
    [ true, false ].each do |integer_first|
      report = unjoined_report(integer_first: integer_first)
      refute record(report, "P2").undetermined?, "integer_first=#{integer_first}"
      assert_includes report.memberships.dig(POOR, :denominator), "P2"
    end
  end

  # -- no collision: unchanged ----------------------------------------------

  def test_string_id_with_a_row_and_no_twin_stays_determined
    resources = joined([ *diabetic("1", "A1"), *diabetic("P2", "B2"),
                         *row_facts("A1", row: 1), *row_facts("B2", row: 2) ])
    report = report_for(resources)
    refute record(report, "1").undetermined?
    assert_empty report.undetermined_patients
    assert_includes report.memberships.dig(POOR, :denominator), "1"
  end

  def test_lone_integer_id_without_the_join_stays_determined
    report = report_for([ *diabetic(1, "A1"), *diabetic("P2", "B2") ])
    refute record(report, "1").undetermined?
    assert_empty report.undetermined_patients
    assert_includes report.memberships.dig(POOR, :denominator), "1"
  end

  def test_lone_integer_id_after_the_join_is_undetermined
    resources = joined([ *diabetic(1, "A1"), *diabetic("P2", "B2"),
                         *row_facts("A1", row: 1), *row_facts("B2", row: 2) ])
    report = report_for(resources)
    assert record(report, "1").undetermined?
    assert_equal [ "1" ], report.undetermined_patients
  end

  private

  # The String-id Patient "1" (a qualifying diabetic whose row joins), an
  # Integer-id Patient 1 with no row, and the neighbour P2 (whose row joins),
  # through a real SupplementalJoin.apply.
  def joined_report(integer_first:)
    facts = [ *row_facts("A1", row: 1), *row_facts("B2", row: 2) ]
    report_for(joined([ *colliding(integer_first: integer_first), *diabetic("P2", "B2"), *facts ]))
  end

  def unjoined_report(integer_first:)
    report_for([ *colliding(integer_first: integer_first), *diabetic("P2", "B2") ])
  end

  def colliding(integer_first:)
    string_one = diabetic("1", "A1")
    integer_one = with_chart(patient_resource("1").merge("id" => 1), "C1")
    integer_first ? [ integer_one, *string_one ] : [ *string_one, integer_one ]
  end

  def joined(resources)
    Rook::Ingest::SupplementalJoin.apply(resources, registration_sources: [ SUPPLEMENTAL ]).resources
  end

  def report_for(resources)
    Rook::Crs::NationalGpraReport.new(period: PERIOD, resources: fixture_profile.apply(resources).resources)
  end

  # There is still exactly one record for the colliding key.
  def collision_record(report)
    records = report.patient_records.select { |entry| entry.id == "1" }
    assert_equal 1, records.size, "records for id \"1\""
    records.first
  end

  def record(report, id)
    report.patient_records.find { |entry| entry.id == id }
  end

  # A qualifying GPRA diabetic (see SiteProfileReportSupport#gpra_diabetic)
  # whose Patient carries +chart+ as its identifier and +id+ exactly as given.
  def diabetic(id, chart)
    patient, *rest = gpra_diabetic(id.to_s, departments: MAPPED)
    [ with_chart(patient.merge("id" => id), chart), *rest ]
  end

  def with_chart(patient, chart)
    patient.merge("identifier" => [ { "system" => CHART_SYSTEM, "value" => chart } ])
  end

  # The two facts one accepted row yields, in the shape TabularFeed builds.
  # Beneficiary 01 agrees with the class the Patient already carries.
  def row_facts(identifier, row:)
    [
      fact("beneficiary-class", BENEFICIARY_SYSTEM, "01", identifier, row),
      fact("eligibility-status", ELIGIBILITY_SYSTEM, "C", identifier, row)
    ]
  end

  def fact(fact_code, value_system, value_code, identifier, row)
    {
      "resourceType" => "Observation",
      "id" => "fact-#{row}-#{identifier}-#{fact_code}",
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
