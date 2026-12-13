# frozen_string_literal: true

require "test_helper"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# Edges of the CRS 26.0 §1.2.1 DEMO rule that docs/measures/populations.md
# states and the spec tests leave open.
class DemoStatusEdgesTest < Minitest::Test
  F = DemoPatientFixture

  def test_a_non_hash_name_entry_is_malformed
    names = [ { "text" => F::ORDINARY_NAME }, "DEMO,PATIENT" ]
    assert_equal :unreadable, name_status(names)
  end

  def test_a_no_break_space_reads_as_whitespace
    assert_equal :demo, name_status([ { "text" => "DEMO, PATIENT" } ])
  end

  def test_binary_strings_that_are_not_utf8_do_not_raise
    assert_equal :unreadable, name_status([ { "text" => "DEMO,PATIENT\xFF".b } ])
  end

  def test_a_string_extension_leaves_the_patient_in_no_denominator
    report = report_with_extension("not an array")

    assert_equal [ 0 ], report.results.map(&:denominator).uniq
    assert_equal true, report.complete?
  end

  def test_an_object_extension_raises_through_the_beneficiary_read
    assert_raises(TypeError) { report_with_extension({ "url" => F::DEMO_EXT_URL }).results }
  end

  private

  def name_status(name)
    patient = { "resourceType" => "Patient", "id" => "P-EDGE-1", "birthDate" => "1970-01-15",
                "name" => name, "extension" => [ F.demo_extension(false) ] }
    Rook::Crs::Population.new([ patient ]).record("P-EDGE-1").demo_status(F::PERIOD.end)
  end

  def report_with_extension(extension)
    resources = F.qualifying_patient("P-EDGE-2").map do |resource|
      resource["resourceType"] == "Patient" ? resource.merge("extension" => extension) : resource
    end
    Rook::Crs::NationalGpraReport.new(resources: resources, period: F::PERIOD)
  end
end
