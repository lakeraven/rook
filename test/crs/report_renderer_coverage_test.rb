# frozen_string_literal: true

require "cgi/escape"
require "fileutils"
require "test_helper"
require_relative "report_renderer_support"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each test then fails on the missing constant
end

# rook#158: the coverage report is part of the run output, beside the
# measure results, and a could-not-determine measure never prints a count,
# a rate, n/a or zero. Synthetic parity population and source ids only.
class CrsReportRendererCoverageTest < Minitest::Test
  include CrsReportRendererTestSupport

  REPORT = Rook::Crs::NationalGpraReport
  HEADING = "Source coverage"
  POOR_TITLE = "Diabetes: Glycemic Control — Poor Control (A1c > 9)"
  GOOD_TITLE = "Diabetes: Glycemic Control — Good Control (A1c < 8)"
  SITE = Rook::SourceDescriptor.new(id: "cov-site", platform: :rpms, channel: :primary_fhir)

  def setup
    @baseline, @sources, @period, @root, @resources = load_rpms_report
  end

  def teardown
    FileUtils.rm_rf(@root) if @root
  end

  def coverage_without(*missing, descriptor: SITE)
    elements = Rook::SourceCoverage::ELEMENTS.keys - missing
    Rook::SourceCoverage.new([ Rook::SourceCoverage::Source.new(descriptor: descriptor, elements: elements, loaded: true) ])
  end

  def render(coverage)
    report = REPORT.new(resources: @resources, period: @period, coverage: coverage)
    renderer_for(report, @sources, incomplete_parity_table)
  end

  def text_lines(text)
    text.lines.map(&:chomp)
  end

  # --- Source coverage section --------------------------------------------

  def test_text_has_a_source_coverage_heading_followed_by_the_coverage_lines
    coverage = coverage_without("lab-results")
    lines = text_lines(render(coverage).to_text)
    at = lines.index(HEADING)

    refute_nil at, "no #{HEADING.inspect} heading in the text"
    expected = coverage.to_s.split("\n")
    assert_equal expected, lines[at + 1, expected.size]
    assert_includes expected, "lab results: none"
    assert_includes expected, "encounters: cov-site"
  end

  def test_source_coverage_comes_after_the_measure_lines
    lines = text_lines(render(coverage_without("lab-results")).to_text)
    heading_at = lines.index(HEADING)
    last_measure_at = lines.rindex { |line| line.include?(DEP18_TITLE) }

    refute_nil heading_at
    refute_nil last_measure_at
    assert_operator last_measure_at, :<, heading_at
  end

  def test_text_lists_a_failed_source
    failed = Rook::SourceDescriptor.new(id: "cov-supplemental", platform: :rpms, channel: :supplemental)
    coverage = Rook::SourceCoverage.new([
      Rook::SourceCoverage::Source.new(descriptor: SITE, elements: Rook::SourceCoverage::ELEMENTS.keys, loaded: true),
      Rook::SourceCoverage::Source.new(descriptor: failed, elements: [ "ihs-beneficiary-class" ], loaded: false)
    ])

    assert_includes text_lines(render(coverage).to_text), "failed to load: cov-supplemental (supplies nothing)"
  end

  def test_html_shows_each_element_and_its_sources_or_none
    html = render(coverage_without("lab-results")).to_html
    body = html_body_plain(html)

    assert_includes body, HEADING
    Rook::SourceCoverage::ELEMENTS.each do |element, label|
      assert_includes html, CGI.escapeHTML(label), element
    end
    assert_match(/lab results:?\s+none/, body)
    assert_match(/encounters:?\s+cov-site/, body)
  end

  def test_html_escapes_source_ids
    odd = Rook::SourceDescriptor.new(id: "cov-<b>&\"x\"", platform: :rpms, channel: :primary_fhir)
    html = render(coverage_without(descriptor: odd)).to_html

    assert_includes html, CGI.escapeHTML("cov-<b>&\"x\"")
    refute_includes html, "cov-<b>"
  end

  # --- could-not-determine measure rows -------------------------------------

  def test_text_line_of_an_undetermined_measure_names_the_missing_elements
    lines = text_lines(render(coverage_without("lab-results")).to_text)

    assert_includes lines, "#{POOR_TITLE} could not determine (no source for lab results) not verified"
    assert_includes lines, "#{GOOD_TITLE} could not determine (no source for lab results) not verified"
  end

  def test_text_line_joins_several_missing_element_labels
    lines = text_lines(render(coverage_without("ihs-beneficiary-class", "lab-results")).to_text)

    assert_includes lines,
      "#{POOR_TITLE} could not determine (no source for IHS beneficiary classification, lab results) not verified"
  end

  def test_undetermined_text_line_has_no_count_or_rate
    line = text_measure_row(render(coverage_without("lab-results")).to_text, POOR_TITLE)
    tokens = row_tokens_after_title(line, POOR_TITLE)

    refute(tokens.any? { |token| token.match?(/\A\d+(\.\d+)?%?\z/) }, "count or rate on #{line.inspect}")
    refute_includes tokens, "n/a"
  end

  def test_html_row_of_an_undetermined_measure_shows_could_not_determine_and_no_count
    row = html_measure_row(render(coverage_without("lab-results")).to_html, POOR_TITLE)
    cells = row.scan(/<td>(.*?)<\/td>/m).flatten.map { |cell| CGI.unescapeHTML(cell) }

    assert_includes row, "could not determine"
    refute(cells.drop(1).any? { |cell| cell.strip.match?(/\A\d+(\.\d+)?%?\z/) }, "count or rate in #{row.inspect}")
    refute(cells.any? { |cell| cell.strip == "n/a" }, "n/a in #{row.inspect}")
  end

  def test_covered_measures_render_their_counts_as_today
    renderer = render(coverage_without("lab-results"))
    text = renderer.to_text
    html = renderer.to_html
    result = @baseline.results.find { |r| r.measure.title == CONTROL_TITLE }

    assert_measure_not_verified(text, html, CONTROL_TITLE, result)
  end

  # --- no-A1c list ----------------------------------------------------------

  def test_no_a1c_section_says_could_not_determine_when_glycemic_is_undetermined
    renderer = render(coverage_without("lab-results"))
    lines = text_lines(renderer.to_text)
    at = lines.index(NO_A1C_HEADING)

    refute_nil at
    assert_includes lines[at + 1], "could not determine"
    @baseline.patient_list(Rook::Crs::ReportRenderer::NO_A1C_LIST).each do |patient|
      refute(lines.drop(at + 1).any? { |line| line.start_with?("#{patient.id} ") }, "listed #{patient.id}")
    end

    html = renderer.to_html
    section = html[html.index(CGI.escapeHTML(NO_A1C_HEADING))..]
    assert_includes section, "could not determine"
  end

  # --- without coverage -----------------------------------------------------

  def test_a_report_without_coverage_has_no_source_coverage_section
    renderer = renderer_for(@baseline, @sources, incomplete_parity_table)

    refute_includes text_lines(renderer.to_text), HEADING
    refute_includes renderer.to_html, HEADING
  end

  def test_full_coverage_leaves_every_measure_line_as_without_coverage
    with = text_lines(render(coverage_without).to_text)
    without = text_lines(renderer_for(@baseline, @sources, incomplete_parity_table).to_text)

    @baseline.results.each do |result|
      title = result.measure.title
      assert_equal without.find { |l| l.include?(title) }, with.find { |l| l.include?(title) }, title
    end
  end
end
