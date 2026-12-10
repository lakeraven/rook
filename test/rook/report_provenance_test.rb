# frozen_string_literal: true

require "cgi/escape"
require "fileutils"
require "test_helper"
require "rook/provenance"
require "rook/demo"
require_relative "../crs/report_renderer_support"

class Rook::ReportProvenanceTest < Minitest::Test
  include CrsReportRendererTestSupport

  FIXED_UTC = Time.utc(2025, 6, 30, 12, 0, 0)

  def setup
    flunk("missing rook/crs/report_renderer") unless report_renderer_available?
    @report, @sources, @period, @root, @resources = load_rpms_report
    @parity_table = committed_parity_table
    @uds_report = Rook::Demo::Report.uds
    @gpra_report = Rook::Demo::Report.gpra
    @consortium = Rook::Demo::Consortium.build
  end

  def teardown
    FileUtils.rm_rf(@root) if @root
  end

  def fixed_provenance(**overrides)
    defaults = {
      source_ids: @sources.map(&:id),
      data_set: "rpms-parity",
      clock: -> { FIXED_UTC },
      env: { "ROOK_GIT_SHA" => "abc1234" },
      git: -> { raise Errno::ENOENT, "git" }
    }
    Rook::Provenance.new(**defaults.merge(overrides))
  end

  def test_crs_text_last_line_is_provenance
    provenance = fixed_provenance
    renderer = renderer_for(@report, @sources, @parity_table, provenance: provenance)
    lines = renderer.to_text.lines

    assert_equal provenance.to_s, lines.last.chomp
  end

  def test_crs_html_footer_contains_escaped_provenance
    provenance = fixed_provenance(data_set: "<b>x</b>")
    renderer = renderer_for(@report, @sources, @parity_table, provenance: provenance)
    html = renderer.to_html
    footer = html[%r{<footer>.*?</footer>}m]

    refute_nil footer, "HTML missing footer"
    assert_includes footer, CGI.escapeHTML(provenance.to_s)
    refute_includes footer, "<b>x</b>"
  end

  def test_crs_default_provenance_uses_source_ids
    renderer = renderer_for(@report, @sources, @parity_table)
    last = renderer.to_text.lines.last.chomp

    @sources.each { |source| assert_includes last, source.id }
    assert_match(/source .+;/, last)
  end

  def test_crs_body_unchanged_except_footer
    p1 = fixed_provenance(data_set: "set-a")
    p2 = fixed_provenance(data_set: "set-b")
    t1 = renderer_for(@report, @sources, @parity_table, provenance: p1).to_text
    t2 = renderer_for(@report, @sources, @parity_table, provenance: p2).to_text

    assert_equal text_without_last_line(t1), text_without_last_line(t2)
  end

  def test_demo_uds_text_last_line_is_provenance
    provenance = fixed_provenance(source_ids: [], data_set: "uds-demo")
    renderer = Rook::Demo::ReportRenderer.new(@uds_report, provenance: provenance)

    assert_equal provenance.to_s, renderer.to_text.lines.last.chomp
  end

  def test_demo_uds_html_footer_contains_escaped_provenance
    provenance = fixed_provenance(source_ids: [], data_set: "<script>")
    renderer = Rook::Demo::ReportRenderer.new(@uds_report, provenance: provenance)
    footer = renderer.to_html[%r{<footer>.*?</footer>}m]

    refute_nil footer
    assert_includes footer, CGI.escapeHTML(provenance.to_s)
    refute_includes footer, "<script>"
  end

  def test_demo_uds_default_provenance_is_unknown_source_and_data_set
    last = Rook::Demo::ReportRenderer.new(@uds_report).to_text.lines.last.chomp

    assert_includes last, "source unknown"
    assert_includes last, "data set unknown"
  end

  def test_demo_uds_default_provenance_survives_invalid_utf8_rook_git_sha_env
    saved = ENV["ROOK_GIT_SHA"]
    ENV["ROOK_GIT_SHA"] = "\xFF".dup.force_encoding("UTF-8")
    begin
      text = Rook::Demo::ReportRenderer.new(@uds_report).to_text
      last = text.lines.last.chomp

      assert_includes last, "commit unknown"
    ensure
      saved.nil? ? ENV.delete("ROOK_GIT_SHA") : ENV["ROOK_GIT_SHA"] = saved
    end
  end

  def test_demo_uds_body_unchanged_except_footer
    p1 = fixed_provenance(source_ids: [], data_set: "a")
    p2 = fixed_provenance(source_ids: [], data_set: "b")
    t1 = Rook::Demo::ReportRenderer.new(@uds_report, provenance: p1).to_text
    t2 = Rook::Demo::ReportRenderer.new(@uds_report, provenance: p2).to_text

    assert_equal text_without_last_line(t1), text_without_last_line(t2)
  end

  def test_demo_gpra_text_last_line_is_provenance
    provenance = fixed_provenance(source_ids: [], data_set: "gpra-demo")
    renderer = Rook::Demo::GPRAReportRenderer.new(@gpra_report, provenance: provenance)

    assert_equal provenance.to_s, renderer.to_text.lines.last.chomp
  end

  def test_demo_gpra_html_footer_contains_escaped_provenance
    provenance = fixed_provenance(source_ids: [], data_set: "<i>y</i>")
    renderer = Rook::Demo::GPRAReportRenderer.new(@gpra_report, provenance: provenance)
    footer = renderer.to_html[%r{<footer>.*?</footer>}m]

    refute_nil footer
    assert_includes footer, CGI.escapeHTML(provenance.to_s)
    refute_includes footer, "<i>y</i>"
  end

  def test_demo_gpra_default_provenance_is_unknown_source_and_data_set
    last = Rook::Demo::GPRAReportRenderer.new(@gpra_report).to_text.lines.last.chomp

    assert_includes last, "source unknown"
    assert_includes last, "data set unknown"
  end

  def test_demo_gpra_body_unchanged_except_footer
    p1 = fixed_provenance(source_ids: [], data_set: "a")
    p2 = fixed_provenance(source_ids: [], data_set: "b")
    t1 = Rook::Demo::GPRAReportRenderer.new(@gpra_report, provenance: p1).to_text
    t2 = Rook::Demo::GPRAReportRenderer.new(@gpra_report, provenance: p2).to_text

    assert_equal text_without_last_line(t1), text_without_last_line(t2)
  end

  def test_consortium_dashboard_text_last_line_is_provenance
    provenance = fixed_provenance(source_ids: [], data_set: "consortium")
    renderer = Rook::Demo::ConsortiumDashboardRenderer.new(@consortium, provenance: provenance)

    assert_equal provenance.to_s, renderer.to_text.lines.last.chomp
  end

  def test_consortium_dashboard_html_footer_contains_escaped_provenance
    provenance = fixed_provenance(source_ids: [], data_set: "<b>c</b>")
    renderer = Rook::Demo::ConsortiumDashboardRenderer.new(@consortium, provenance: provenance)
    footer = renderer.to_html[%r{<footer>.*?</footer>}m]

    refute_nil footer
    assert_includes footer, CGI.escapeHTML(provenance.to_s)
    refute_includes footer, "<b>c</b>"
  end

  def test_consortium_dashboard_default_provenance_is_unknown_source_and_data_set
    last = Rook::Demo::ConsortiumDashboardRenderer.new(@consortium).to_text.lines.last.chomp

    assert_includes last, "source unknown"
    assert_includes last, "data set unknown"
  end

  def test_consortium_dashboard_body_unchanged_except_footer
    p1 = fixed_provenance(source_ids: [], data_set: "a")
    p2 = fixed_provenance(source_ids: [], data_set: "b")
    t1 = Rook::Demo::ConsortiumDashboardRenderer.new(@consortium, provenance: p1).to_text
    t2 = Rook::Demo::ConsortiumDashboardRenderer.new(@consortium, provenance: p2).to_text

    assert_equal text_without_last_line(t1), text_without_last_line(t2)
  end

  private

  def renderer_for(report, sources, parity_table, provenance: nil)
    kwargs = { sources: sources, parity_table: parity_table }
    kwargs[:provenance] = provenance unless provenance.nil?
    renderer_constants.new(report, **kwargs)
  end

  def text_without_last_line(text)
    lines = text.lines
    return "" if lines.empty?

    lines[0..-2].join
  end
end
