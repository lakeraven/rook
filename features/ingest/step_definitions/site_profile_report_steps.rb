# frozen_string_literal: true

require "rook/crs/national_gpra_report"
require "rook/crs/report_renderer"
require_relative "../../../test/crs/site_profile_report_support"

# Steps for the site profile on the CRS National GPRA report (rook#173).
# The profile itself comes from the Background step in site_profile_steps.rb.
module SiteProfileReportWorld
  include SiteProfileReportSupport

  def add_patient(resources)
    @resources = (@resources || []) + resources
  end

  def render_site_profile_report(report)
    @report = report
    renderer = Rook::Crs::ReportRenderer.new(report, sources: report_sources, parity_table: nil)
    @report_text = renderer.to_text
    @report_html = renderer.to_html
  end

  def report_text_lines
    site_assert @report_text, "the report must be rendered first"
    @report_text.lines.map(&:chomp)
  end

  # The report rendered its measure rows, so an absence is not an empty page.
  def assert_measures_rendered
    site_assert report_text_lines.any? { |line| line.start_with?("Diabetes: Glycemic Control") },
                "expected the rendered report to carry its measure rows"
    site_assert @report_html.include?("<table>"), "expected the rendered HTML to carry its measure table"
  end
end

World(SiteProfileReportWorld)

Given(%(a qualifying GPRA diabetic patient {string} seen at department {string})) do |id, department|
  add_patient(gpra_diabetic(id, departments: [ department, department ]))
end

Given(%(a qualifying GPRA diabetic patient {string} seen at department {string} and once at department {string})) do |id, department, other|
  add_patient(gpra_diabetic(id, departments: [ department, department ], extra: [ [ other, "finished" ] ]))
end

When("the profile is applied and the National GPRA report is rendered") do
  site_assert @profile, "profile must be loaded before apply"
  site_assert @resources, "patients must be set before apply"
  @application = @profile.apply(@resources)
  render_site_profile_report(
    Rook::Crs::NationalGpraReport.new(site_profile: @application, period: SiteProfileReportSupport::PERIOD)
  )
end

When("the National GPRA report is rendered without a profile") do
  site_assert @resources, "patients must be set before the report"
  render_site_profile_report(
    Rook::Crs::NationalGpraReport.new(resources: @resources, period: SiteProfileReportSupport::PERIOD)
  )
end

Then(%(the rendered report shows site profile version {string})) do |version|
  site_assert @report.site_profile_version == version,
              "expected report version #{version.inspect}, got #{@report.site_profile_version.inspect}"
  line = "Site profile version: #{version}"
  site_assert report_text_lines.include?(line), "expected the text line #{line.inspect}"
  site_assert @report_html.include?("<p>#{line}</p>"), "expected the HTML paragraph #{line.inspect}"
end

Then("the rendered report shows no site profile version") do
  assert_measures_rendered
  site_assert !@report_text.include?("Site profile"), "text names a site profile"
  site_assert !@report_html.include?("Site profile"), "HTML names a site profile"
end

Then(%(the rendered report counts {string} in the {string} denominator)) do |id, label|
  site_assert @report.in_denominator?(id, label), "expected #{id} in the #{label} denominator"
end

Then(%({string} is neither in nor out of any measure)) do |id|
  site_assert @report.undetermined_patients.include?(id),
              "expected #{id} among the undetermined patients, got #{@report.undetermined_patients.inspect}"
  SiteProfileReportSupport::ALL_LABELS.each do |label|
    site_assert !@report.in_denominator?(id, label), "#{id} is in the #{label} denominator"
    site_assert !@report.in_numerator?(id, label), "#{id} is in the #{label} numerator"
  end
  site_assert !@report.on_patient_list?(id, SiteProfileReportSupport::NO_A1C_LIST), "#{id} is on the no-A1c list"
  assert_measures_rendered
end

Then(%(the could-not-determine bucket shows {string} {string} with count {int})) do |code, reason, count|
  row = Rook::SiteProfile::Undetermined.new(code: code, reason: reason, count: count)
  site_assert @report.undetermined_encounters.include?(row),
              "expected #{row.inspect}, got #{@report.undetermined_encounters.inspect}"
  lines = report_text_lines
  heading_at = lines.index("Could not determine")
  site_assert heading_at, "expected a Could not determine line in the text"
  site_assert lines[heading_at + 1] == "#{code} #{reason} #{count}",
              "expected #{"#{code} #{reason} #{count}".inspect} under the heading, got #{lines[heading_at + 1].inspect}"
  site_assert @report_html.include?("<h2>Could not determine</h2>"), "expected the HTML heading"
  site_assert @report_html.include?("<li>#{code} #{reason} #{count}</li>"), "expected the HTML row"
end

Then(/^the report holds out (\d+) patients?$/) do |count|
  site_assert @report.undetermined_patients.size == count.to_i,
              "expected #{count} held-out patients, got #{@report.undetermined_patients.inspect}"
  line = "Patients held out of every measure: #{count}"
  site_assert report_text_lines.include?(line), "expected the text line #{line.inspect}"
  site_assert @report_html.include?(line), "expected #{line.inspect} in the HTML"
end
