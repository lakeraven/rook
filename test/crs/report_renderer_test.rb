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
    @renderer = renderer_for(@report, @sources, incomplete_parity_table)
  end

  def teardown
    FileUtils.rm_rf(@root) if @root
    FileUtils.rm_rf(@extra_root) if @extra_root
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
    assert_equal banner, Rook::Crs::ReportRenderer::BANNER
  end

  def test_banner_constant_names_crs_26_not_v25
    constant = Rook::Crs::ReportRenderer::BANNER
    assert_includes constant, "CRS 26.0"
    refute_includes constant, "v25"
  end

  def test_rendered_text_banner_line_names_crs_26
    first_line = @renderer.to_text.lines.first.chomp
    assert_includes first_line, "CRS 26.0"
    refute_includes first_line, "v25"
  end

  def test_crs_sources_allowlist_is_crs_only
    assert_equal [ "crs" ], Rook::Crs::ReportRenderer::CRS_SOURCES
  end

  def test_to_text_starts_with_banner
    text = @renderer.to_text
    assert_equal banner, text.lines.first.chomp
  end

  def test_to_html_is_full_document_with_escaped_banner_before_h1_and_measures
    html = @renderer.to_html
    assert html.start_with?("<!DOCTYPE html>")
    body = html[/\<body\>(.*)\<\/body\>/m, 1]
    refute_nil body
    escaped_banner = CGI.escapeHTML(banner)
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

  def test_each_measure_row_shows_counts_rate_and_not_verified_with_incomplete_table
    text = @renderer.to_text
    html = @renderer.to_html
    assert_equal 5, @report.results.size
    @report.results.each do |result|
      title = result.measure.title
      line = text_measure_row(text, title)
      assert row_fragment(text, result), "text missing row tokens for #{title}"
      assert_text_row_rate(line, title, result)
      assert_text_row_status(line, not_verified_status)
      tr = html_measure_row(html, title)
      assert_html_row_cells(tr, result, not_verified_status)
    end
  end

  def test_verified_parity_table_rpms_cells_match_golden_and_rook_for_all_measures
    table = verified_parity_table
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    @report.results.each do |result|
      label = parity_label_for(result)
      row = table.fetch("measures").find { |m| m.fetch("measure") == label }
      refute_nil row, "missing table row for #{label}"
      cell = row.fetch("cells").fetch("rpms")
      golden = row.fetch("golden")
      assert_equal 0, cell.fetch("mismatch_count")
      assert_empty cell.fetch("mismatches")
      assert_equal golden.fetch("numerator"), cell.fetch("numerator")
      assert_equal golden.fetch("denominator"), cell.fetch("denominator")
      assert_equal result.numerator, cell.fetch("numerator")
      assert_equal result.denominator, cell.fetch("denominator")
      assert_operator result.denominator, :>, 0
      title = result.measure.title
      assert_measure_matches(text, html, title, result)
    end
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
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_not_verified(text, html, DEP18_TITLE, dep18)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
  end

  def test_measure_with_supplemental_fact_mismatch_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    cell = row.fetch("cells").fetch("rpms")
    cell.fetch("mismatches") << {
      "parity_id" => "RP099",
      "population" => "denominator",
      "rook" => true,
      "golden" => false,
      "cause" => "supplemental-fact",
      "note" => "explained mismatch still blocks match"
    }
    cell["mismatch_count"] = cell.fetch("mismatches").size
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_not_verified(text, html, DEP18_TITLE, dep18)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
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
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_not_verified(text, html, DEP18_TITLE, dep18)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
  end

  def test_measure_with_not_determined_cell_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    row.fetch("cells").fetch("rpms")["status"] = "not determined"
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_not_verified(text, html, DEP18_TITLE, dep18)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
  end

  def test_measure_with_missing_platform_cell_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    row.fetch("cells").delete("rpms")
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_not_verified(text, html, DEP18_TITLE, dep18)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
  end

  def test_measure_with_cell_numerator_differs_from_golden_reads_not_verified
    table = verified_parity_table
    row = dep18_table_row(table)
    golden = row.fetch("golden")
    cell = row.fetch("cells").fetch("rpms")
    cell["numerator"] = golden.fetch("numerator") + 1
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_not_verified(text, html, DEP18_TITLE, dep18)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
  end

  def test_measure_with_golden_and_cell_agree_but_not_rendered_reads_not_verified
    table = verified_parity_table
    row = control_table_row(table)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    bogus = control.numerator + 99
    row["golden"] = row.fetch("golden").merge("numerator" => bogus)
    row.fetch("cells").fetch("rpms")["numerator"] = bogus
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    assert_measure_not_verified(text, html, CONTROL_TITLE, control)
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_matches(text, html, DEP18_TITLE, dep18)
  end

  def test_duplicate_measure_labels_read_not_verified_for_that_measure
    table = verified_parity_table
    dup = JSON.parse(JSON.generate(dep18_table_row(table)))
    dup["golden"] = dup["golden"].merge("numerator" => 2)
    table.fetch("measures") << dup
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_not_verified(text, html, DEP18_TITLE, dep18)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
  end

  def test_measure_missing_from_table_reads_not_verified
    table = verified_parity_table
    table["measures"].reject! { |m| m.fetch("measure") == "Poor Glycemic Control" }
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    poor = @report.results.find { |r| parity_label_for(r) == "Poor Glycemic Control" }
    assert_measure_not_verified(text, html, poor.measure.title, poor)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
  end

  def test_measure_row_with_nil_golden_reads_not_verified
    table = verified_parity_table
    dep18_table_row(table)["golden"] = nil
    renderer = renderer_for(@report, @sources, table)
    text = renderer.to_text
    html = renderer.to_html
    dep18 = @report.results.find { |r| r.measure.title == DEP18_TITLE }
    assert_measure_not_verified(text, html, DEP18_TITLE, dep18)
    control = @report.results.find { |r| r.measure.title == CONTROL_TITLE }
    assert_measure_matches(text, html, CONTROL_TITLE, control)
  end

  %w[fixture Fixture crs-recording unknown].each do |bad_source|
    define_method("test_verified_table_source_#{bad_source.tr("-", "_")}_reads_not_verified_for_all_measures") do
      table = verified_parity_table
      table["golden_master"] = table.fetch("golden_master").merge("source" => bad_source)
      assert_all_measures_not_verified(renderer_for(@report, @sources, table), "source=#{bad_source.inspect}")
    end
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

  def test_golden_master_non_string_source_reads_not_verified_for_all_measures
    table = verified_parity_table
    table["golden_master"] = table.fetch("golden_master").merge("source" => 42)
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_platforms_without_rpms_reads_not_verified_for_all_measures
    table = verified_parity_table
    table["platforms"] = table.fetch("platforms") - [ "rpms" ]
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_table_period_mismatch_reads_not_verified_for_all_measures
    table = verified_parity_table
    table["period"] = { "start" => "2024-01-01", "end" => "2024-12-31" }
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_table_period_missing_reads_not_verified_for_all_measures
    table = verified_parity_table
    table.delete("period")
    assert_all_measures_not_verified(renderer_for(@report, @sources, table))
  end

  def test_sources_with_two_platforms_reads_not_verified_for_all_measures
    table = verified_parity_table
    base = @sources.first
    other = Rook::SourceDescriptor.new(
      id: "urn:lakeraven:source:synthetic-epic-primary",
      platform: :epic,
      channel: base.channel
    )
    assert_all_measures_not_verified(renderer_for(@report, @sources + [ other ], table))
  end

  def test_empty_sources_reads_not_verified_for_all_measures
    table = verified_parity_table
    assert_all_measures_not_verified(renderer_for(@report, [], table))
  end

  def test_empty_report_against_verified_table_reads_not_verified_for_all_measures
    table = verified_parity_table
    empty = Rook::Crs::NationalGpraReport.new(resources: [], period: @period)
    assert_all_measures_not_verified(renderer_for(empty, @sources, table), report: empty)
  end

  def test_epic_report_against_verified_table_reads_not_verified_for_all_measures
    table = verified_parity_table
    epic_report, epic_sources, _period, @extra_root, = load_platform_report("epic")
    assert_all_measures_not_verified(renderer_for(epic_report, epic_sources, table), report: epic_report)
  end

  def test_nil_parity_table_never_raises_and_reads_not_verified
    renderer = renderer_for(@report, @sources, nil)
    text = renderer.to_text
    html = renderer.to_html
    @report.results.each do |result|
      assert_includes text, result.measure.title
      refute_includes text_measure_row(text, result.measure.title), matches_status
      refute_includes html_measure_row(html, result.measure.title), CGI.escapeHTML(matches_status)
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

  def test_committed_table_on_disk_reads_matches_for_every_measure_on_rpms
    renderer = renderer_for(@report, @sources, committed_parity_table)
    text = renderer.to_text
    html = renderer.to_html
    @report.results.each do |result|
      title = result.measure.title
      assert_measure_matches(text, html, title, result)
    end
  end

  def test_committed_table_epic_fixture_reads_not_verified_for_all_measures
    epic_report, epic_sources, _period, @extra_root, = load_platform_report("epic")
    renderer = renderer_for(epic_report, epic_sources, committed_parity_table)
    assert_all_measures_not_verified(renderer, report: epic_report)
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
    renderer = renderer_for(report, @sources, incomplete_parity_table)
    html = renderer.to_html
    refute_includes html, "<script>"
    assert_includes html, "&lt;script&gt;"
    assert_includes html, "&#39;"
    assert_includes html, "&quot;"
    assert_includes html, "&amp;"
  end

  def test_injected_control_characters_in_patient_name_do_not_forge_measure_line
    resources = resources_with_rp015_injection_name(@resources)
    report = Rook::Crs::NationalGpraReport.new(resources: resources, period: @period)
    renderer = renderer_for(report, @sources, incomplete_parity_table)
    text = renderer.to_text
    refute text.lines.any? { |line| line.start_with?("Injected") },
      "newline in name forged a fake measure status line"
    html = renderer.to_html
    refute_includes html, "<li>rpms-rp015 Injected"
    assert_includes html, CGI.escapeHTML(injection_name_for_list.gsub(/\s+/, " "))
  end

  def test_injected_control_characters_in_source_id_render_on_one_line
    base = @sources.first
    messy_id = "rpms-primary\nInjected"
    source = Rook::SourceDescriptor.new(id: messy_id, platform: base.platform, channel: base.channel)
    renderer = renderer_for(@report, [ source ], incomplete_parity_table)
    text = renderer.to_text
    html = renderer.to_html
    refute text.lines.any? { |line| line.start_with?("Injected") }
    assert_includes text, messy_id.gsub(/[\n\r\t]/, " ")
    assert_includes html, CGI.escapeHTML(messy_id.gsub(/[\n\r\t]/, " "))
  end

  def test_zero_denominator_row_shows_na_not_zero_percent
    population = Rook::Crs::Population.new(@resources)
    remove_ids = population.patients.filter_map do |patient|
      patient.id if (12..17).cover?(patient.crs_age_on(@period.begin))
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
    renderer = renderer_for(report, @sources, incomplete_parity_table)
    text = renderer.to_text
    html = renderer.to_html
    line = text_measure_row(text, DEP12_TITLE)
    assert_includes line, "n/a"
    refute_match(/0\.0%/, line)
    tr = html_measure_row(html, DEP12_TITLE)
    assert_includes tr, "<td>n/a</td>"
    refute_includes tr, "0.0%"
  end

  private

  def assert_all_measures_not_verified(renderer, context = nil, report: @report)
    text = renderer.to_text
    html = renderer.to_html
    report.results.each do |result|
      title = result.measure.title
      msg = context.is_a?(String) ? "#{title} (#{context})" : title
      line = text_measure_row(text, title)
      assert_includes line, not_verified_status, msg
      refute_includes line, matches_status, msg
      tr = html_measure_row(html, title)
      assert_includes tr, CGI.escapeHTML(not_verified_status), msg
      refute_includes tr, CGI.escapeHTML(matches_status), msg
    end
  end
end
