# frozen_string_literal: true

require "test_helper"
require "date"

class PopulationClinicCodeTest < Minitest::Test
  T = Rook::Crs::Terminology
  CLINIC = T::CLINIC_CODE_SYSTEM
  OTHER = "https://example.org/synthetic-site/visit-kind"
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  READING = { date: Date.new(2025, 6, 1), systolic: 128, diastolic: 78 }.freeze

  def test_ihs_clinic_behind_a_site_coding_is_excluded
    type = [
      { "coding" => [ { "system" => OTHER, "code" => "OUTPT" } ] },
      { "coding" => [ { "system" => CLINIC, "code" => "30" } ] }
    ]

    assert_empty readings_for(type)
  end

  def test_non_ihs_code_30_is_not_an_excluded_clinic
    type = [
      { "coding" => [ { "system" => OTHER, "code" => "30" } ] }
    ]

    assert_equal [ READING ], readings_for(type)
  end

  def test_first_ihs_clinic_coding_is_the_one_that_counts
    type = [
      { "coding" => [ { "system" => CLINIC, "code" => "01" } ] },
      { "coding" => [ { "system" => CLINIC, "code" => "30" } ] }
    ]

    assert_equal [ READING ], readings_for(type)
  end

  def test_malformed_type_does_not_raise_and_is_not_a_clinic
    shapes = [
      "30",
      30,
      { "coding" => [ { "system" => CLINIC, "code" => "30" } ] },
      [ "not-a-concept" ],
      [ { "coding" => "not-an-array" } ],
      [ { "coding" => [ "not-a-coding" ] } ],
      [ { "coding" => [ { "code" => "30" } ] } ]
    ]

    shapes.each do |type|
      assert_equal [ READING ], readings_for(type), "expected a reading for #{type.inspect}"
    end
  end

  private

  def readings_for(type)
    n = (@n = (@n || 0) + 1)
    patient_id = "pt-clinic-#{n}"
    encounter_id = "enc-clinic-#{n}"
    resources = [
      {
        "resourceType" => "Patient",
        "id" => patient_id,
        "birthDate" => "1980-01-01"
      },
      {
        "resourceType" => "Encounter",
        "id" => encounter_id,
        "status" => "finished",
        "class" => { "code" => "AMB" },
        "type" => type,
        "subject" => { "reference" => "Patient/#{patient_id}" }
      },
      bp_observation(patient_id, encounter_id)
    ]
    Rook::Crs::Population.new(resources).record(patient_id).last_day_bps(PERIOD)
  end

  def bp_observation(patient_id, encounter_id)
    {
      "resourceType" => "Observation",
      "id" => "bp-#{patient_id}",
      "status" => "final",
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => "85354-9" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "encounter" => { "reference" => "Encounter/#{encounter_id}" },
      "effectiveDateTime" => "2025-06-01",
      "component" => [
        component("8480-6", 128),
        component("8462-4", 78)
      ]
    }
  end

  def component(loinc, value)
    {
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => loinc } ] },
      "valueQuantity" => { "value" => value }
    }
  end
end
