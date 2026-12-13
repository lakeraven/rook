# frozen_string_literal: true

require "test_helper"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# The §1.2.1 exclusion lives in the report's denominator base; the
# Population itself still carries every patient.
class DemoPatientBaseTest < Minitest::Test
  F = DemoPatientFixture

  def test_population_still_lists_demo_patients
    population = Rook::Crs::Population.new(F.qualifying_patient("P-DEMO-1", demo: true))

    assert_equal [ "P-DEMO-1" ], population.patients.map(&:id)
    assert population.record("P-DEMO-1").demo?(F::PERIOD.end)
  end

  def test_demo_status_does_not_raise_on_malformed_name_or_extension_entries
    patient = {
      "resourceType" => "Patient", "id" => "P-DEMO-7", "birthDate" => "1970-01-15",
      "name" => [ nil, 3, { "text" => 9, "family" => [ "x" ], "given" => "y" } ],
      "extension" => [ nil, 7, "stray", { "url" => nil } ]
    }
    record = Rook::Crs::Population.new([ patient ]).record("P-DEMO-7")

    assert_equal :unreadable, record.demo_status(F::PERIOD.end)
    refute record.demo?(F::PERIOD.end)
  end

  def test_demo_flag_on_one_patient_leaves_other_extension_predicates_alone
    record = Rook::Crs::Population.new(F.qualifying_patient("P-DEMO-1", demo: true)).record("P-DEMO-1")

    assert_equal "01", record.beneficiary_class
    assert record.gpra_community?
  end
end
