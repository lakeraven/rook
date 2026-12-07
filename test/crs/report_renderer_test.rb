# frozen_string_literal: true

require "cgi/escape"
require "fileutils"
require "test_helper"
require_relative "report_renderer_support"

class CrsReportRendererTest < Minitest::Test
  include CrsReportRendererTestSupport

  def setup
    flunk("missing rook/crs/report_renderer") unless report_renderer_available?
    @report, @sources, @period, @root, @resources = load_rpms_report
    @renderer = renderer_for(@report, @sources, committed_parity_table)
  end

  def teardown
    FileUtils.rm_rf(@root) if @root
  end

  def report_renderer_available?
    return @report_renderer_available if defined?(@report_renderer_available)

    @report_renderer_available = begin
      require "rook/crs/report_renderer"
      true
    rescue LoadError
      false
    end
  end

  def test_banner_constant_is_verbatim
    assert_equal BANNER, Rook::Crs::ReportRenderer::BANNER
  end

  def test_to_text_starts_with_banner
    text = @renderer.to_text
    assert_equal BANNER, text.lines.first.chomp
  end

  def test_to_html_is_full_document_with_escaped_banner_before_h1_and_measures
    html = @renderer.to_html
    assert html.start_with?("<!DOCTYPE html>")
    body = html[/\<body\>(.*)\<\/body\>/m, 1]
    refute_nil body
    escaped_banner = CGI.escapeHTML(BANNER)
    banner_at = body.index(escaped_banner)
    refute_nil banner_at, "HTML body missing escaped banner"
    h1_at = body.index("<h1")
    refute_nil h1_at
    assert_operator banner_at, :<, h1_at
    first_title = @report.results.first.measure.title
    title_at = body.index(CGI.escapeHTML(first_title))
    refute_nil title_at
    assert_operator banner_at, :<, title_at
  end

  def test_outputs_name_fixture_sources_and_period_without_fiscal_year
    text = @renderer.to_text
    html = @renderer.to_html
    @sources.each do |source|
      [ text, html ].each do |output|
        assert_includes output, source.id
        assert_includes output, source.platform.to_s
      end
    end
    [ text, html ].each do |output|
      assert_includes output, @period.begin.iso8601
      assert_includes output, @period.end.iso8601
      refute_match(/fiscal year/i, output)
    end
  end

  def test_each_measure_row_shows_counts_rate_and_not_verified_with_committed_table
    text = @renderer.to_text
    assert_equal 5, @report.results.size
    @report.results.each do |result|
      assert row_fragment(text, result), "text missing row for #{result.measure.title}"
      if result.denominator.zero?
        assert_includes text, "n/a"
        refute_includes text, "0.0%"
      else
        assert_includes text, format("%.1f%%", result.rate_percent)
      end
      assert_includes text, NOT_VERIFIED
    end
  end

  def test_measure_with_clear_parity_table_reads_matches
    table = verified_parity_table
    renderer = renderer_for(@report, @sources, table)
    label = "Controlling High Blood Pressure"
    text = renderer.to_text
    row = text.lines.find { |line| line.include?(label) }
    refute_nil row
    assert_includes row, MATCHES
    refute_includes row, NOT_VERIFIED
  end

  def test_measure_with_uncaused_mismatch_reads_not_verified
    table = verified_parity_table
    row = table.fetch("measures").find { |m| m.fetch("measure") == "Depression Screening 18+" }
    cell = row.fetch("cells").fetch("rpms")
    cell.fetch("mismatches") << {
      "parity_id" => "RP099",
      "population" => "denominator",
      "rook" => true,
      "golden" => false,
      "cause" => "",
      "note" => "synthetic unexplained"
    }
    cell["mismatch_count"] = cell.fetch("mismatches").size
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    line = text.lines.find { |l| l.include?("Depression Screening (18+)") }
    refute_nil line
    assert_includes line, NOT_VERIFIED
  end

  def test_measure_missing_from_table_reads_not_verified
    table = verified_parity_table
    table["measures"].reject! { |m| m.fetch("measure") == "Poor Glycemic Control" }
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    poor_title = @report.results.find { |r|
      parity_label_for(r) == "Poor Glycemic Control"
    }.measure.title
    line = text.lines.find { |l| l.include?(poor_title) }
    refute_nil line
    assert_includes line, NOT_VERIFIED
  end

  def test_nil_parity_table_never_raises_and_reads_not_verified
    renderer = renderer_for(@report, @sources, nil)
    assert_nothing_raised { renderer.to_text }
    assert_nothing_raised { renderer.to_html }
    @report.results.each do |result|
      assert_includes renderer.to_text, result.measure.title
      refute_includes renderer.to_text, MATCHES
    end
  end

  def test_no_a1c_section_lists_patient_ids_and_names_from_patient_list
    text = @renderer.to_text
    html = @renderer.to_html
    list = @report.patient_list("diabetic patients without a documented A1c")
    [ text, html ].each do |output|
      assert_includes output, NO_A1C_HEADING
    end
    list.each do |patient|
      [ text, html ].each do |output|
        assert_includes output, patient.id
        if patient.name.nil?
          assert_includes output, "(no name recorded)"
        else
          assert_includes text, patient.name
          assert_includes html, CGI.escapeHTML(patient.name)
        end
      end
    end
  end

  def test_html_escapes_patient_name_in_no_a1c_list
    resources = @resources + html_escape_patient_fixture_resources
    report = Rook::Crs::NationalGpraReport.new(resources: resources, period: @period)
    assert report.on_patient_list?("rpms-zzescape", "diabetic patients without a documented A1c")
    list = report.patient_list("diabetic patients without a documented A1c")
    assert list.any? { |p| p.id == "rpms-zzescape" }
    renderer = renderer_for(report, @sources, committed_parity_table)
    html = renderer.to_html
    refute_includes html, "<script>"
    assert_includes html, "&lt;script&gt;"
    assert_includes html, "&#39;"
    assert_includes html, "&quot;"
    assert_includes html, "&amp;"
  end

  def test_zero_denominator_row_shows_na_not_zero_percent
    remove_ids = @resources.select { |r| r["resourceType"] == "Patient" }.filter_map do |patient|
      birth = Date.parse(patient.fetch("birthDate"))
      age = @period.end.year - birth.year
      age -= 1 if @period.end < birth.next_year(age)
      patient.fetch("id") if age.between?(12, 17)
    end
    pruned = @resources.reject do |resource|
      if resource["resourceType"] == "Patient"
        remove_ids.include?(resource.fetch("id"))
      else
        ref = resource.dig("subject", "reference") ||
              resource.dig("beneficiary", "reference")
        remove_ids.include?(ref.to_s.split("/").last)
      end
    end
    report = Rook::Crs::NationalGpraReport.new(resources: pruned, period: @period)
    dep12 = report.results.find { |r| r.measure.title == DEP12_TITLE }
    refute_nil dep12
    assert_equal 0, dep12.denominator
    renderer = renderer_for(report, @sources, committed_parity_table)
    text = renderer.to_text
    row = text.lines.find { |line| line.include?(DEP12_TITLE) }
    refute_nil row
    assert_includes row, "n/a"
    refute_match(/0\.0%/, row)
  end
end
