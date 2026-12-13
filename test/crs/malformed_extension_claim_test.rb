# frozen_string_literal: true

require "test_helper"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# Pins the malformed `extension` claim in docs/measures/populations.md: the
# pre-existing beneficiary-class and GPRA-community reads raise only when
# reached (qualifying visit, alive) and only for some shapes; otherwise the
# run completes and the patient is counted as the reads find.
class MalformedExtensionClaimTest < Minitest::Test
  F = DemoPatientFixture
  BENEFICIARY = { "url" => F::BENEFICIARY_EXT_URL, "valueCode" => "01" }.freeze
  OTHER_BENEFICIARY = { "url" => F::BENEFICIARY_EXT_URL, "valueCode" => "02" }.freeze
  COMMUNITY = { "url" => F::GPRA_COMMUNITY_EXT_URL, "valueBoolean" => true }.freeze

  RAISING = {
    "non-empty object" => { "url" => "x" }, "integer" => 7, "float" => 0.5, "true" => true, "false" => false,
    "array with null" => [ nil ], "array with a number" => [ 7 ], "array with a boolean" => [ true ],
    "array with an array" => [ [ 1 ] ], "null after the beneficiary entry" => [ BENEFICIARY, nil ]
  }.freeze

  NO_DENOMINATOR = {
    "null" => nil, "string" => "stray", "empty string" => "", "empty object" => {}, "empty array" => [],
    "array with a string" => [ "stray" ], "null after a non-01 beneficiary entry" => [ OTHER_BENEFICIARY, nil ]
  }.freeze

  def test_raises_when_the_reads_are_reached_and_meet_a_bad_shape
    RAISING.each do |label, extension|
      assert_raises(StandardError, label) { report_for(extension).results }
    end
  end

  def test_no_denominator_and_complete_for_shapes_that_do_not_raise
    NO_DENOMINATOR.each do |label, extension|
      report = report_for(extension)
      assert report.results.all? { |result| result.denominator.zero? }, label
      assert report.complete?, label
    end
  end

  def test_nothing_raises_when_the_reads_are_not_reached
    RAISING.merge(NO_DENOMINATOR).each do |label, extension|
      report = report_for(extension, visits: false)
      assert report.results.all? { |result| result.denominator.zero? }, label
      assert report.complete?, label
    end
  end

  def test_entries_after_the_sought_ones_are_not_read
    report = report_for([ BENEFICIARY, COMMUNITY, nil ])
    assert report.results.any? { |result| result.denominator.positive? }
  end

  private

  def report_for(extension, visits: true)
    resources = F.qualifying_patient("ext-probe")
    resources = resources.reject { |resource| resource["resourceType"] == "Encounter" } unless visits
    resources.first["extension"] = extension
    Rook::Crs::NationalGpraReport.new(resources: resources, period: F::PERIOD)
  end
end
