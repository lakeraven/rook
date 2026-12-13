# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../../../lib", __dir__)

require "json"
require "rook"
require "rook/crs/national_gpra_report"
require_relative "../support/demo_patient_fixture"

module DemoPatientExclusionWorld
  FIXTURE = DemoPatientFixture
  GLYCEMIC = "Diabetes: Glycemic Control"

  def demo_assert(condition, message)
    raise "DEMO exclusion assertion failed: #{message}" unless condition
  end

  def demo_report(resources)
    Rook::Crs::NationalGpraReport.new(resources: resources, period: FIXTURE::PERIOD)
  end

  # The same patient, not flagged, must be in the glycemic control
  # denominator; otherwise "in no denominator" would prove nothing.
  def demo_assert_fixture_qualifies(id)
    control = demo_report(FIXTURE.qualifying_patient(id, demo: false))
    demo_assert(control.in_denominator?(id, GLYCEMIC),
      "fixture bug: the unflagged patient does not meet the glycemic control denominator")
  end

  def demo_report_api(method)
    demo_assert(@demo_report.respond_to?(method), "NationalGpraReport##{method} is not defined")
    @demo_report.public_send(method)
  end
end

World(DemoPatientExclusionWorld)

Given("a synthetic patient flagged as a DEMO patient who otherwise meets the glycemic control denominator") do
  @demo_patient_id = "P-DEMO-1"
  demo_assert_fixture_qualifies(@demo_patient_id)
  @demo_resources = DemoPatientFixture.qualifying_patient(@demo_patient_id, demo: true)
end

Given("a synthetic patient whose DEMO status cannot be read") do
  @demo_patient_id = "P-DEMO-2"
  demo_assert_fixture_qualifies(@demo_patient_id)
  @demo_resources = DemoPatientFixture.qualifying_patient(@demo_patient_id)
  @demo_unreadable_expected = 1
end

# Raw Patient.name (JSON) beside a readable false DPST flag, so only the
# names decide.
Given("a synthetic patient with a false DEMO flag and these names:") do |names_json|
  @demo_patient_id = "P-SPEC-1"
  demo_assert_fixture_qualifies(@demo_patient_id)
  names = JSON.parse(names_json)
  @demo_resources = DemoPatientFixture.qualifying_patient(@demo_patient_id, demo: false).map do |resource|
    resource["resourceType"] == "Patient" ? resource.merge("name" => names) : resource
  end
  @demo_unreadable_expected = 1
end

When("the measures run") do
  @demo_report = demo_report(@demo_resources)
  @demo_results = @demo_report.results
end

Then("the patient is in no denominator") do
  labels = Rook::Crs::NationalGpraReport::MEASURES.keys
  demo_assert(labels.any?, "the report runs no measures")
  included = labels.select { |label| @demo_report.in_denominator?(@demo_patient_id, label) }
  demo_assert(included.empty?, "DEMO patient #{@demo_patient_id} is in the denominator of: #{included.join(', ')}")
  counted = @demo_results.reject { |result| result.denominator.zero? }
                         .map { |result| @demo_report.parity_label(result) }
  demo_assert(counted.empty?, "DEMO patient is counted in the denominator of: #{counted.join(', ')}")
end

Then("the run is marked incomplete") do
  demo_assert(demo_report_api(:complete?) == false, "expected complete? to be false for unreadable DEMO status")
  demo_assert(@demo_report.in_denominator?(@demo_patient_id, DemoPatientExclusionWorld::GLYCEMIC),
    "the patient with unreadable DEMO status was silently excluded")
end

Then("it reports how many patients had unreadable DEMO status") do
  count = demo_report_api(:demo_status_unreadable_count)
  demo_assert(count == @demo_unreadable_expected,
    "expected #{@demo_unreadable_expected} unreadable, got #{count.inspect}")
  reasons = demo_report_api(:incomplete_reasons)
  demo_assert(reasons.is_a?(Array) && reasons.size == 1, "expected one incomplete reason, got #{reasons.inspect}")
  reason = reasons.first
  demo_assert(reason.match?(/(?<![\d.])#{count}(?!\.?\d)/), "reason does not state the count #{count}: #{reason.inspect}")
  demo_assert(reason.include?("DEMO status") && reason.include?("§1.2.1"),
    "reason must name DEMO status and cite §1.2.1: #{reason.inspect}")
end
