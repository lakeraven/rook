# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/ingest"

# rook#255 edge cases beside population_supplemental_facts_test.rb.
# Synthetic data only.
class PopulationSupplementalFactsEdgeTest < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = (Date.new(2025, 1, 1)..Date.new(2025, 12, 31)).freeze
  PRIMARY = Rook::SourceDescriptor.new(id: "synthetic-edge-fhir", platform: :epic, channel: :primary_fhir)
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "synthetic-edge-supplemental", platform: :epic, channel: :supplemental)

  def test_an_observation_naming_two_facts_is_unreadable_for_both
    fact = beneficiary_fact("pt-edge-1", "01")
    fact["code"]["coding"] << { "system" => T::SUPPLEMENTAL_FACT_SYSTEM, "code" => "gpra-community" }
    fact["valueBoolean"] = true
    record = record_for([ fact ])

    assert_equal :unreadable, record.fact_determination("beneficiary-class").status
    assert_equal :unreadable, record.fact_determination("gpra-community").status
    assert record.undetermined?
  end

  def test_a_clinic_fact_on_a_cancelled_encounter_of_the_patient_is_not_held_out
    cancelled = encounter("pt-edge-2", id: "enc-cancelled").merge("status" => "cancelled")
    record = record_for([ *admitting_facts("pt-edge-2"), clinic_fact("pt-edge-2", "enc-cancelled", "30") ],
                        extra_primary: [ cancelled ], patient_id: "pt-edge-2")

    refute record.undetermined?
  end

  def test_a_clinic_fact_with_no_encounter_reference_is_held_out
    fact = clinic_fact("pt-edge-3", "enc-pt-edge-3", "30").except("encounter")
    record = record_for([ *admitting_facts("pt-edge-3"), fact ], patient_id: "pt-edge-3")

    assert_includes record.undetermined_facts, "clinic-code"
  end

  def test_a_fact_for_a_patient_not_in_the_set_is_ignored_and_counted
    population = population_for([ *admitting_facts("pt-edge-4"), beneficiary_fact("pt-edge-absent", "01") ],
                                patient_id: "pt-edge-4")

    assert_equal 1, population.ignored_supplemental_facts
    refute population.record("pt-edge-4").undetermined?
  end

  def test_a_non_string_meta_source_is_ignored_not_raised
    resources = Rook::Ingest.load(
      Rook::Ingest::ResourceFeed.new(resources: [ patient("pt-edge-5"), encounter("pt-edge-5") ], source: PRIMARY)
    )
    resources << beneficiary_fact("pt-edge-5", "01").merge("meta" => { "source" => 7 })
    population = Rook::Crs::Population.new(resources, sources: [ PRIMARY, SUPPLEMENTAL ])

    assert_equal 1, population.ignored_supplemental_facts
  end

  private

  def record_for(supplemental, extra_primary: [], patient_id: "pt-edge-1")
    population_for(supplemental, extra_primary: extra_primary, patient_id: patient_id).record(patient_id)
  end

  def population_for(supplemental, patient_id:, extra_primary: [])
    primary = [ patient(patient_id), encounter(patient_id), *extra_primary ]
    resources = Rook::Ingest.load(
      Rook::Ingest::ResourceFeed.new(resources: primary, source: PRIMARY),
      Rook::Ingest::ResourceFeed.new(resources: supplemental, source: SUPPLEMENTAL)
    )
    Rook::Crs::Population.new(resources, sources: [ PRIMARY, SUPPLEMENTAL ])
  end

  def patient(id)
    { "resourceType" => "Patient", "id" => id, "gender" => "female", "birthDate" => "1980-05-05" }
  end

  def encounter(patient_id, id: "enc-#{patient_id}")
    {
      "resourceType" => "Encounter", "id" => id, "status" => "finished",
      "class" => { "code" => "AMB" }, "subject" => { "reference" => "Patient/#{patient_id}" },
      "period" => { "start" => "2025-06-01" }
    }
  end

  def fact(patient_id, code, id, extra)
    {
      "resourceType" => "Observation", "id" => id, "status" => "final",
      "code" => { "coding" => [ { "system" => T::SUPPLEMENTAL_FACT_SYSTEM, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }.merge(extra)
  end

  def beneficiary_fact(patient_id, code)
    fact(patient_id, "beneficiary-class", "beneficiary-#{patient_id}",
         "valueCodeableConcept" => { "coding" => [ { "system" => T::BENEFICIARY_CLASS_SYSTEM, "code" => code } ] })
  end

  def admitting_facts(patient_id)
    [ beneficiary_fact(patient_id, "01"),
      fact(patient_id, "gpra-community", "gpra-#{patient_id}", "valueBoolean" => true) ]
  end

  def clinic_fact(patient_id, encounter_id, code)
    fact(patient_id, "clinic-code", "clinic-#{patient_id}",
         "encounter" => { "reference" => "Encounter/#{encounter_id}" },
         "valueCodeableConcept" => { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => code } ] })
  end
end
