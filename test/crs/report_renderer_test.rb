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
    html = @renderer.to_html
    assert_equal 5, @report.results.size
    @report.results.each do |result|
      title = result.measure.title
      line = text_measure_row(text, title)
      assert row_fragment(text, result), "text missing row tokens for #{title}"
      assert_text_row_rate(line, title, result)
      assert_text_row_status(line, NOT_VERIFIED)
      tr = html_measure_row(html, title)
      assert_html_row_contains(tr, result.numerator.to_s, result.denominator.to_s,
        CGI.escapeHTML(rate_text_for(result)), CGI.escapeHTML(NOT_VERIFIED))
    end
  end

  def test_measure_with_clear_parity_table_reads_matches
    table = verified_parity_table
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_measure_with_uncaused_mismatch_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    cell = row.fetch("cells").fetch("rpms")
    cell.fetch("mismatches") << {
      "parity_id" => "RP099",
      "population" => "denominator",
      "rook" => true,
      "golden" => false,
      "note" => "synthetic unexplained"
    }
    cell["mismatch_count"] = cell.fetch("mismatches").size
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_not_verified(text, html, DEP18_TITLE)
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_measure_with_rook_bug_mismatch_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    cell = row.fetch("cells").fetch("rpms")
    cell.fetch("mismatches") << {
      "parity_id" => "RP099",
      "population" => "denominator",
      "rook" => true,
      "golden" => false,
      "cause" => "rook-bug",
      "note" => "known bug mismatch"
    }
    cell["mismatch_count"] = cell.fetch("mismatches").size
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_not_verified(text, html, DEP18_TITLE)
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_measure_with_unknown_cause_mismatch_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    cell = row.fetch("cells").fetch("rpms")
    cell.fetch("mismatches") << {
      "parity_id" => "RP099",
      "population" => "denominator",
      "rook" => true,
      "golden" => false,
      "cause" => "unknown-cause-token",
      "note" => "synthetic"
    }
    cell["mismatch_count"] = cell.fetch("mismatches").size
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_not_verified(text, html, DEP18_TITLE)
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_measure_with_not_determined_cell_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    row.fetch("cells").fetch("rpms")["status"] = "not determined"
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_not_verified(text, html, DEP18_TITLE)
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_measure_with_mismatch_count_mismatch_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    cell = row.fetch("cells").fetch("rpms")
    cell.fetch("mismatches") << {
      "parity_id" => "RP099",
      "population" => "denominator",
      "rook" => true,
      "golden" => false,
      "cause" => "supplemental-fact",
      "note" => "explained mismatch"
    }
    cell["mismatch_count"] = cell.fetch("mismatches").size + 1
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_not_verified(text, html, DEP18_TITLE)
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_measure_with_missing_platform_cell_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    row.fetch("cells").delete("rpms")
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_not_verified(text, html, DEP18_TITLE)
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_duplicate_measure_labels_read_not_verified_for_that_measure
    table = verified_parity_table
    dup = JSON.parse(JSON.generate(dep18_table_row(table)))
    dup["golden"] = dup["golden"].merge("numerator" => 2)
    table.fetch("measures") << dup
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_not_verified(text, html, DEP18_TITLE)
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_measure_missing_from_table_reads_not_verified
    table = verified_parity_table
    table["measures"].reject! { |m| m.fetch("measure") == "Poor Glycemic Control" }
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    poor_title = @report.results.find { |r|
      parity_label_for(r) == "Poor Glycemic Control"
    }.measure.title
    assert_measure_not_verified(text, html, poor_title)
    assert_measure_matches(text, html, CONTROL_TITLE)
  end

  def test_verified_table_source_fixture_reads_not_verified_for_all_measures
    table = verified_parity_table
    table["golden_master"] = table.fetch("golden_master").merge("source" => "fixture")
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_incomplete_table_reads_not_verified_for_all_measures
    table = verified_parity_table
    table["complete"] = false
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_complete_with_incomplete_reasons_reads_not_verified_for_all_measures
    table = verified_parity_table
    table["incomplete_reasons"] = [ "synthetic incomplete for spec" ]
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_golden_master_missing_reads_not_verified_for_all_measures
    table = verified_parity_table
    table.delete("golden_master")
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_golden_master_blank_source_reads_not_verified_for_all_measures
    [ nil, "" ].each do |source|
      table = verified_parity_table
      table["golden_master"] = table.fetch("golden_master").merge("source" => source)
      assert_all_measures_not_verified(renderer_for(@report, @sources, table),
        "source=#{source.inspect}")
    end
  end

  def test_empty_platforms_reads_not_verified_for_all_measures
    table = verified_parity_table
    table["platforms"] = []
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_nil_parity_table_never_raises_and_reads_not_verified
    renderer = renderer_for(@report, @sources, nil)
    text = renderer.to_text
    html = renderer.to_html
    @report.results.each do |result|
      assert_includes text, result.measure.title
      refute_includes text_measure_row(text, result.measure.title), MATCHES
      refute_includes html_measure_row(html, result.measure.title), CGI.escapeHTML(MATCHES)
    end
  end

  def test_malformed_parity_tables_do_not_raise
    malformed = [
      "not-a-table",
      [],
      { "measures" => "x" },
      verified_parity_table.tap do |table|
        table.fetch("measures") << {
          "measure" => "Poor Glycemic Control",
          "golden" => { "numerator" => 1, "denominator" => 1, "exclusion" => nil },
          "cells" => []
        }
      end
    ]
    malformed.each do |table|
      renderer = renderer_for(@report, @sources, table)
      renderer.to_text
      renderer.to_html
    end
  end

  def test_committed_table_on_disk_reads_not_verified_for_every_measure
    renderer = renderer_for(@report, @sources, committed_parity_table)
    assert_all_measures_not_verified(renderer)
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
    html = renderer.to_html
    line = text_measure_row(text, DEP12_TITLE)
    assert_includes line, "n/a"
    refute_match(/0\.0%/, line)
    tr = html_measure_row(html, DEP12_TITLE)
    assert_includes tr, "n/a"
    refute_includes tr, "0.0%"
  end

  private

  def assert_all_measures_not_verified(renderer, context = nil)
    text = renderer.to_text
    html = renderer.to_html
    @report.results.each do |result|
      title = result.measure.title
      msg = context ? "#{title} (#{context})" : title
      line = text_measure_row(text, title)
      assert_includes line, NOT_VERIFIED, msg
      refute_includes line, MATCHES, msg
      tr = html_measure_row(html, title)
      assert_includes tr, CGI.escapeHTML(NOT_VERIFIED), msg
      refute_includes tr, CGI.escapeHTML(MATCHES), msg
    end
  end
end
