# frozen_string_literal: true

require "cgi/escape"
require "test_helper"
require "rook/crs/report_renderer"
require_relative "site_profile_report_support"

# rook#173 slice 2: the rendered report names the site profile version and
# carries a "Could not determine" bucket; any held-out patient leaves every
# measure not verified.
class CrsReportRendererSiteProfileTest < Minitest::Test
  include SiteProfileReportSupport

  REPORT = Rook::Crs::NationalGpraReport
  RENDERER = Rook::Crs::ReportRenderer
  VERSION_LINE = "Site profile version: 1"
  HEADING = "Could not determine"
  NO_ROWS = "No undetermined encounters."
  NO_A1C_HEADING = "Diabetic patients without a documented A1c"
  POOR_TITLE = "Diabetes: Glycemic Control — Poor Control (A1c > 9)"

  def setup
    @application = fixture_profile.apply(mixed_population)
    @mapped_application = fixture_profile.apply(mapped_only_population)
  end

  # -- Version line ---------------------------------------------------------

  def test_text_names_the_profile_version_between_sources_and_period
    lines = text_lines(profile_report)

    version_at = lines.index(VERSION_LINE)
    refute_nil version_at, "text has no #{VERSION_LINE.inspect} line"
    assert_equal 1, lines.count(VERSION_LINE)
    assert_operator lines.index("synthetic-site rpms"), :<, version_at
    assert_operator version_at, :<, lines.index("Period: 2025-01-01 to 2025-12-31")
  end

  def test_html_names_the_profile_version_in_a_paragraph
    html = render(profile_report).to_html

    assert_includes html, "<p>Site profile version: 1</p>"
    assert_equal 1, html.scan("Site profile version").size
  end

  def test_version_is_escaped_and_cannot_add_a_text_line
    application = Rook::SiteProfile::Application.new(
      version: "v<1>&\nInjected 9 9", resources: @mapped_application.resources, undetermined: [].freeze
    )
    renderer = render(REPORT.new(site_profile: application, period: PERIOD))

    lines = renderer.to_text.lines.map(&:chomp)
    assert_includes lines, "Site profile version: v<1>& Injected 9 9"
    refute_includes lines, "Injected 9 9"
    assert_includes renderer.to_html, "<p>Site profile version: v&lt;1&gt;&amp; Injected 9 9</p>"
  end

  def test_report_without_a_profile_claims_no_version
    renderer = render(REPORT.new(resources: @mapped_application.resources, period: PERIOD))
    text = renderer.to_text
    html = renderer.to_html

    # The report rendered its measures, so the absence below is not an empty page.
    assert_includes text, "#{POOR_TITLE} 0 2 0.0%"
    assert_includes html, "<td>#{CGI.escapeHTML(POOR_TITLE)}</td><td>0</td><td>2</td>"
    refute_includes text, "Site profile"
    refute_includes html, "Site profile"
  end

  # -- Could not determine --------------------------------------------------

  def test_text_bucket_lists_each_undetermined_row_and_the_held_out_count
    lines = text_lines(profile_report)
    heading_at = lines.index(HEADING)
    refute_nil heading_at, "text has no #{HEADING.inspect} line"

    assert_equal [
      HEADING,
      "DEPT-IH no canonical service category 1",
      "(no code) no site code 1",
      "DEPT-XX unmapped 5",
      "Patients held out of every measure: 2"
    ], lines[heading_at, 5]
    assert_equal 1, lines.count(HEADING)
  end

  def test_text_bucket_sits_after_the_measure_rows_and_before_the_no_a1c_list
    lines = text_lines(profile_report)
    heading_at = lines.index(HEADING)
    refute_nil heading_at, "text has no #{HEADING.inspect} line"

    last_measure_at = lines.rindex { |line| line.start_with?("Depression Screening (18+) ") }
    assert_operator last_measure_at, :<, heading_at
    assert_operator heading_at + 4, :<, lines.index(NO_A1C_HEADING)
  end

  def test_html_bucket_lists_each_undetermined_row_and_the_held_out_count
    html = render(profile_report).to_html

    heading_at = html.index("<h2>Could not determine</h2>")
    refute_nil heading_at, "HTML has no Could not determine heading"
    assert_operator html.index("</table>"), :<, heading_at
    no_a1c_at = html.index("<h2>#{NO_A1C_HEADING}</h2>")
    assert_operator heading_at, :<, no_a1c_at

    section = html[heading_at...no_a1c_at]
    assert_equal [
      "<li>DEPT-IH no canonical service category 1</li>",
      "<li>(no code) no site code 1</li>",
      "<li>DEPT-XX unmapped 5</li>"
    ], section.scan(%r{<li>.*?</li>})
    assert_includes plain_text(section), "Patients held out of every measure: 2"
    refute_includes section, NO_ROWS
  end

  def test_profile_report_with_every_encounter_mapped_says_there_are_no_undetermined_encounters
    renderer = render(REPORT.new(site_profile: @mapped_application, period: PERIOD))
    lines = renderer.to_text.lines.map(&:chomp)
    heading_at = lines.index(HEADING)
    refute_nil heading_at, "text has no #{HEADING.inspect} line"

    assert_equal [ HEADING, NO_ROWS, "Patients held out of every measure: 0" ], lines[heading_at, 3]

    section = html_bucket(renderer.to_html)
    assert_includes plain_text(section), NO_ROWS
    assert_includes plain_text(section), "Patients held out of every measure: 0"
    refute_includes section, "<li>"
  end

  # Built from resources: no rows to show, but the patients are still held out.
  def test_report_without_a_profile_but_with_undetermined_patients_shows_the_bucket
    renderer = render(REPORT.new(resources: @application.resources, period: PERIOD))
    lines = renderer.to_text.lines.map(&:chomp)
    heading_at = lines.index(HEADING)
    refute_nil heading_at, "text has no #{HEADING.inspect} line"

    assert_equal [ HEADING, NO_ROWS, "Patients held out of every measure: 2" ], lines[heading_at, 3]
    assert_includes plain_text(html_bucket(renderer.to_html)), "Patients held out of every measure: 2"
    refute_includes renderer.to_text, "Site profile"
    refute_includes renderer.to_html, "Site profile"
  end

  def test_undetermined_rows_are_escaped_and_cannot_add_a_text_line
    rows = [ Rook::SiteProfile::Undetermined.new(code: "<D&1>\nInjected", reason: "unmapped", count: 3) ].freeze
    application = Rook::SiteProfile::Application.new(
      version: "1", resources: @mapped_application.resources, undetermined: rows
    )
    renderer = render(REPORT.new(site_profile: application, period: PERIOD))

    lines = renderer.to_text.lines.map(&:chomp)
    assert_includes lines, "<D&1> Injected unmapped 3"
    refute(lines.any? { |line| line.start_with?("Injected") })
    assert_includes renderer.to_html, "<li>&lt;D&amp;1&gt; Injected unmapped 3</li>"
  end

  def test_report_without_a_profile_or_undetermined_patients_has_no_bucket
    renderer = render(REPORT.new(resources: @mapped_application.resources, period: PERIOD))
    text = renderer.to_text
    html = renderer.to_html

    assert_includes text, "#{POOR_TITLE} 0 2 0.0%"
    assert_includes text, "P-NOA1C ZZTEST,P-NOA1C"
    assert_includes html, "<li>P-NOA1C ZZTEST,P-NOA1C</li>"
    [ text, html ].each do |output|
      refute_includes output, HEADING
      refute_includes output, "held out"
      refute_includes output, "undetermined"
    end
  end

  # -- Fail closed ----------------------------------------------------------

  def test_every_measure_reads_not_verified_when_a_patient_is_held_out
    assert_control_report_verifies

    [
      REPORT.new(site_profile: @application, period: PERIOD),
      REPORT.new(resources: @application.resources, period: PERIOD)
    ].each do |report|
      refute_empty report.undetermined_patients
      renderer = RENDERER.new(report, sources: report_sources, parity_table: verifying_parity_table(report))
      text = renderer.to_text
      html = renderer.to_html

      report.results.each do |result|
        row = text.lines.find { |line| line.start_with?("#{result.measure.title} ") }
        refute_nil row, "no text row for #{result.measure.title}"
        assert row.chomp.end_with?(" #{RENDERER::NOT_VERIFIED}"), "expected not verified: #{row.inspect}"
      end
      refute_includes text, RENDERER::MATCHES
      refute_includes html, CGI.escapeHTML(RENDERER::MATCHES)
      assert_equal report.results.size, html.scan("<td>#{RENDERER::NOT_VERIFIED}</td>").size
    end
  end

  private

  def profile_report
    @profile_report ||= REPORT.new(site_profile: @application, period: PERIOD)
  end

  def render(report)
    RENDERER.new(report, sources: report_sources, parity_table: nil)
  end

  def text_lines(report)
    render(report).to_text.lines.map(&:chomp)
  end

  def html_bucket(html)
    heading_at = html.index("<h2>Could not determine</h2>")
    refute_nil heading_at, "HTML has no Could not determine heading"
    html[heading_at...html.index("<h2>#{NO_A1C_HEADING}</h2>")]
  end

  def plain_text(fragment)
    CGI.unescapeHTML(fragment.gsub(/<[^>]*>/, " ")).squeeze(" ").strip
  end

  # The same table shape verifies a report in which nobody is held out, so
  # NOT_VERIFIED above comes from the held-out patients and not from the table.
  def assert_control_report_verifies
    control = REPORT.new(resources: @mapped_application.resources, period: PERIOD)
    text = RENDERER.new(control, sources: report_sources, parity_table: verifying_parity_table(control)).to_text
    row = text.lines.find { |line| line.start_with?("#{POOR_TITLE} ") }

    assert row.chomp.end_with?(" #{RENDERER::MATCHES}"), "control should verify: #{row.inspect}"
  end
end
