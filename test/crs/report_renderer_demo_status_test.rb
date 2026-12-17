# frozen_string_literal: true

require "cgi/escape"
require "delegate"
require "test_helper"
require "rook/crs/national_gpra_report"
require_relative "report_renderer_support"
require_relative "../../features/crs/support/demo_patient_fixture"

# CRS 26.0 §1.2.1: a run whose DEMO status could not be read for a counted
# patient is incomplete, and the rendered report must say so. No measure of
# an incomplete run reads as matching CRS, whatever the parity table says.
class CrsReportRendererDemoStatusTest < Minitest::Test
  include CrsReportRendererTestSupport

  F = DemoPatientFixture
  PREFIX = "Incomplete: "
  HOSTILE_REASONS = [
    "first synthetic reason <b>bold</b> & \"quoted\"",
    "second synthetic reason O'Neil <script>"
  ].freeze

  # A report whose incomplete_reasons are fixed by the test.
  class ReportWithReasons < SimpleDelegator
    def initialize(report, reasons)
      super(report)
      @reasons = reasons
    end

    def complete? = @reasons.empty?

    def incomplete_reasons = @reasons
  end

  # A report that says it is incomplete and gives this value as its reasons.
  class IncompleteReportWithoutReasons < SimpleDelegator
    def initialize(report, reasons)
      super(report)
      @reasons = reasons
    end

    def complete? = false

    def incomplete_reasons = @reasons
  end

  def setup
    flunk("missing rook/crs/report_renderer") unless report_renderer_available?
    @sources = [ Rook::SourceDescriptor.new(id: "demo-status-rpms-fhir", platform: "rpms", channel: :primary_fhir) ]
  end

  # -- complete run: unchanged ------------------------------------------------

  def test_complete_run_still_reads_matches_for_every_verified_measure
    text, html = render(complete_resources)

    assert_equal true, @report.complete?
    refute_empty verifiable_results
    verifiable_results.each do |result|
      assert_measure_matches(text, html, result.measure.title, result)
    end
  end

  def test_complete_run_carries_no_incomplete_text
    text, html = render(complete_resources)

    refute_includes text, "Incomplete:"
    refute_includes html, "Incomplete:"
  end

  # -- incomplete run ---------------------------------------------------------

  def test_incomplete_run_reads_not_verified_for_every_measure_despite_a_verified_table
    text, html = render(incomplete_resources)

    assert_equal false, @report.complete?
    refute_empty verifiable_results, "fixture bug: no measure would otherwise read MATCHES"
    @report.results.each do |result|
      assert_measure_not_verified(text, html, result.measure.title, result)
    end
    refute_includes text, matches_status
    refute_includes html, CGI.escapeHTML(matches_status)
  end

  def test_incomplete_run_text_states_each_reason_on_an_incomplete_line
    text, = render(incomplete_resources)
    reasons = @report.incomplete_reasons

    assert_equal 1, reasons.size
    assert_text_states(text, reasons)
  end

  def test_incomplete_run_html_states_each_reason_in_an_incomplete_paragraph
    _, html = render(incomplete_resources)
    reasons = @report.incomplete_reasons

    assert_equal 1, reasons.size
    assert_html_states(html, reasons)
  end

  def test_every_reason_is_rendered_and_html_escaped
    build_report(complete_resources)
    report = ReportWithReasons.new(@report, HOSTILE_REASONS)
    renderer = renderer_for(report, @sources, verified_table)
    text = renderer.to_text
    html = renderer.to_html

    assert_text_states(text, HOSTILE_REASONS)
    assert_html_states(html, HOSTILE_REASONS)
    refute_includes html, "<b>bold</b>"
    refute_includes html, "<script>"
    @report.results.each do |result|
      assert_measure_not_verified(text, html, result.measure.title, result)
    end
  end

  def test_incomplete_report_with_a_failing_table_still_states_the_reasons
    build_report(incomplete_resources)
    renderer = renderer_for(@report, @sources, incomplete_parity_table(verified_table))

    assert_text_states(renderer.to_text, @report.incomplete_reasons)
    assert_html_states(renderer.to_html, @report.incomplete_reasons)
  end

  # An incomplete report that gives no reason is still incomplete: nothing
  # reads MATCHES, and the reader is told once that no reason was given.
  def test_incomplete_report_without_reasons_reads_not_verified_for_every_measure
    [ [], nil ].each do |reasons|
      text, html = render_without_reasons(reasons)

      refute_empty verifiable_results, "fixture bug: no measure would otherwise read MATCHES"
      @report.results.each do |result|
        assert_measure_not_verified(text, html, result.measure.title, result)
      end
      refute_includes text, matches_status, "reasons #{reasons.inspect}"
      refute_includes html, CGI.escapeHTML(matches_status), "reasons #{reasons.inspect}"
    end
  end

  def test_incomplete_report_without_reasons_text_carries_one_incomplete_line
    [ [], nil ].each do |reasons|
      text, = render_without_reasons(reasons)
      lines = text.lines.map(&:chomp).select { |line| line.start_with?(PREFIX) }

      assert_equal 1, lines.size, "reasons #{reasons.inspect}: #{PREFIX.inspect} lines of to_text: #{lines.inspect}"
      refute_empty lines.first.delete_prefix(PREFIX).strip, "the #{PREFIX.inspect} line says nothing"
    end
  end

  def test_incomplete_report_without_reasons_html_carries_one_incomplete_paragraph
    [ [], nil ].each do |reasons|
      _, html = render_without_reasons(reasons)
      paragraphs = html.scan(%r{<p[^>]*>(.*?)</p>}m).flatten.select { |body| body.start_with?(PREFIX) }

      assert_equal 1, paragraphs.size, "reasons #{reasons.inspect}: #{PREFIX.inspect} paragraphs of to_html"
      refute_empty paragraphs.first.delete_prefix(PREFIX).strip, "the #{PREFIX.inspect} paragraph says nothing"
    end
  end

  def test_incomplete_report_without_reasons_says_the_same_in_text_and_html
    text, html = render_without_reasons([])
    line = text.lines.map(&:chomp).find { |candidate| candidate.start_with?(PREFIX) }

    refute_nil line, "to_text has no line starting #{PREFIX.inspect}"
    assert_includes html, CGI.escapeHTML(line)
  end

  private

  def complete_resources
    F.qualifying_patient("P-DEMO-10", demo: false) + F.qualifying_patient("P-DEMO-11", demo: false)
  end

  # P-DEMO-2 carries no DPST flag: counted as before, status unreadable.
  def incomplete_resources
    F.qualifying_patient("P-DEMO-10", demo: false) + F.qualifying_patient("P-DEMO-2")
  end

  def build_report(resources)
    @report = Rook::Crs::NationalGpraReport.new(resources: resources, period: F::PERIOD)
  end

  def render(resources)
    build_report(resources)
    renderer = renderer_for(@report, @sources, verified_table)
    [ renderer.to_text, renderer.to_html ]
  end

  # Complete resources and a verified table, so only the double's own
  # complete? and incomplete_reasons keep the measures from reading MATCHES.
  def render_without_reasons(reasons)
    build_report(complete_resources)
    renderer = renderer_for(IncompleteReportWithoutReasons.new(@report, reasons), @sources, verified_table)
    [ renderer.to_text, renderer.to_html ]
  end

  # Complete, crs-sourced, rpms cells equal to this report's counts.
  def verified_table
    table = verified_parity_table
    table["platforms"] = [ "rpms" ] unless table["platforms"].include?("rpms")
    table["period"] = { "start" => F::PERIOD.begin.iso8601, "end" => F::PERIOD.end.iso8601 }
    table
  end

  # MATCHES needs a positive denominator (Depression Screening 12-17 has none here).
  def verifiable_results
    @report.results.select { |result| result.denominator.positive? }
  end

  def assert_text_states(text, reasons)
    lines = text.lines.map(&:chomp).select { |line| line.start_with?(PREFIX) }
    refute_empty lines, "to_text has no line starting #{PREFIX.inspect}"
    reasons.each do |reason|
      assert lines.any? { |line| line.include?(reason) },
        "no #{PREFIX.inspect} line of to_text carries the reason #{reason.inspect}: #{lines.inspect}"
    end
  end

  def assert_html_states(html, reasons)
    paragraphs = html.scan(%r{<p[^>]*>(.*?)</p>}m).flatten.select { |body| body.start_with?(PREFIX) }
    refute_empty paragraphs, "to_html has no paragraph starting #{PREFIX.inspect}"
    reasons.each do |reason|
      assert paragraphs.any? { |body| body.include?(CGI.escapeHTML(reason)) },
        "no #{PREFIX.inspect} paragraph of to_html carries the escaped reason #{reason.inspect}"
    end
  end
end
