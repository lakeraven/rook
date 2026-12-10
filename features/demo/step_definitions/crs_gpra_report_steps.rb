# frozen_string_literal: true

require "cgi/escape"
require "date"
require "fileutils"
require "json"
require "tmpdir"
require "rook/ingest"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/population_renderer"

module CrsGpraReportSteps
  COMMITTED_TABLE = File.expand_path("../../parity/report/parity_table.json", __dir__).freeze
  NO_A1C = "diabetic patients without a documented A1c"
  NO_A1C_HEADING = "Diabetic patients without a documented A1c"
  CONTROL_TITLE = "Controlling High Blood Pressure — Million Hearts"

  def renderer_constants
    require "rook/crs/report_renderer"
    Rook::Crs::ReportRenderer
  end

  def crs_assert(condition, message)
    raise "BDD assertion failed: #{message}" unless condition
  end

  def parity_label_for(result)
    measure = result.measure
    case measure
    when Rook::Crs::Measures::PoorGlycemicControl then "Poor Glycemic Control"
    when Rook::Crs::Measures::GoodGlycemicControl then "Good Glycemic Control"
    when Rook::Crs::Measures::ControllingHighBloodPressure then "Controlling High Blood Pressure"
    when Rook::Crs::Measures::DepressionScreening
      measure.stratum_label == "12-17" ? "Depression Screening 12-17" : "Depression Screening 18+"
    else
      raise "unknown measure #{measure.class}"
    end
  end

  # The committed table awaits a CRS recording, so its cells are not determined.
  # These scenarios need a complete crs-sourced table whose rpms counts match
  # the report being rendered.
  def verified_table(base)
    table = JSON.parse(JSON.generate(base))
    table["complete"] = true
    table["incomplete_reasons"] = []
    table["golden_master"] = (table["golden_master"] || {}).merge("source" => "crs")
    table["measures"] = verified_measure_rows(table.fetch("platforms"))
    table
  end

  def verified_measure_rows(platforms)
    require "rook/crs/national_gpra_report"
    report = Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period)
    report.results.map { |result| verified_measure_row(report, result, platforms) }
  end

  def verified_measure_row(report, result, platforms)
    counts = {
      "numerator" => result.numerator,
      "denominator" => result.denominator,
      "exclusion" => nil
    }
    {
      "measure" => report.parity_label(result),
      "golden" => counts,
      "cells" => platforms.to_h { |platform| [ platform, verified_cell(counts) ] }
    }
  end

  def verified_cell(counts)
    {
      "status" => "determined",
      "numerator" => counts.fetch("numerator"),
      "denominator" => counts.fetch("denominator"),
      "exclusion" => nil,
      "mismatch_count" => 0,
      "mismatches" => []
    }
  end

  def load_parity_fixture(platform)
    population = ParityHarness::ParityPopulation.load
    root = Dir.mktmpdir
    feeds = ParityHarness::PopulationRenderer.new(population).render(platform, root: root)
    resources = Rook::Ingest.load(*feeds)
    [ population, resources, feeds.map(&:source), root ]
  end

  def render_report
    require "rook/crs/report_renderer"
    crs_assert(@resources && @period, "missing resources or period")
    @crs_report = Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period)
    table = @parity_table || JSON.parse(File.read(COMMITTED_TABLE, encoding: "UTF-8"))
    @crs_renderer = Rook::Crs::ReportRenderer.new(
      @crs_report,
      sources: @fixture_sources,
      parity_table: table
    )
    @text_output = @crs_renderer.to_text
    @html_output = @crs_renderer.to_html
  end

  def output_both
    crs_assert(@text_output && @html_output, "render the CRS report first")
    [ @text_output, @html_output ]
  end

  def html_body_plain(html)
    body = html[/\<body\>(.*)\<\/body\>/m, 1]
    crs_assert(body, "HTML missing body")
    CGI.unescapeHTML(body.gsub(/<[^>]*>/, " ")).squeeze(" ").strip
  end

  def text_measure_row(title)
    row = @text_output.lines.find { |line| line.include?(title) }
    crs_assert(row, "no single-line text row for #{title.inspect}")
    row.chomp
  end

  def html_measure_row_html(title)
    escaped = CGI.escapeHTML(title)
    row = @html_output.scan(/<tr[^>]*>.*?<\/tr>/mi).find { |tr| tr.include?(escaped) }
    crs_assert(row, "no HTML table row for #{title.inspect}")
    row
  end

  def row_tokens_after_title(line, title)
    line.sub(title, "").strip.split(/\s+/)
  end

  def tokens_immediately_num_then_den?(tokens, numerator, denominator)
    tokens.size >= 2 && tokens[0] == numerator.to_s && tokens[1] == denominator.to_s
  end

  def assert_text_row_counts(line, title, numerator, denominator)
    tokens = row_tokens_after_title(line, title)
    crs_assert(tokens_immediately_num_then_den?(tokens, numerator, denominator),
      "expected numerator #{numerator} then denominator #{denominator} on row #{line.inspect}, tokens: #{tokens.inspect}")
  end

  def rate_text_for(result)
    result.denominator.zero? ? "n/a" : format("%.1f%%", result.rate_percent)
  end

  def assert_text_row_rate(line, title, result)
    rate = rate_text_for(result)
    tokens = row_tokens_after_title(line, title)
    crs_assert(tokens.include?(rate), "row #{line.inspect} missing rate #{rate.inspect}")
  end

  def html_measure_cells_fragment(numerator, denominator, rate_text, status)
    num = numerator.to_s
    den = denominator.to_s
    rate = CGI.escapeHTML(rate_text)
    st = CGI.escapeHTML(status)
    "<td>#{num}</td><td>#{den}</td><td>#{rate}</td><td>#{st}</td>"
  end

  def assert_html_row_cells(tr_html, result, status)
    fragment = html_measure_cells_fragment(result.numerator, result.denominator,
      rate_text_for(result), status)
    crs_assert(tr_html.include?(fragment),
      "HTML row missing ordered cells #{fragment.inspect} in #{tr_html.inspect}")
  end

  def result_for_title(title)
    result = @crs_report.results.find { |r| r.measure.title == title }
    crs_assert(result, "no CRS measure titled #{title.inspect}")
    result
  end

  def age_on(date, birth_date)
    years = date.year - birth_date.year
    years -= 1 if date < birth_date.next_year(years)
    years
  end

  def prune_patients_aged_12_through_17(resources, period)
    remove_ids = resources.select { |r| r["resourceType"] == "Patient" }.filter_map do |patient|
      birth = Date.parse(patient.fetch("birthDate"))
      patient.fetch("id") if age_on(period.end, birth).between?(12, 17)
    end
    resources.reject do |resource|
      if resource["resourceType"] == "Patient"
        remove_ids.include?(resource.fetch("id"))
      else
        ref = resource.dig("subject", "reference") ||
              resource.dig("beneficiary", "reference")
        remove_ids.include?(ref.to_s.split("/").last)
      end
    end
  end

  def text_no_a1c_section
    @text_output[/Diabetic patients without a documented A1c.*/m] || @text_output
  end

  def html_no_a1c_list_ids
    heading = CGI.escapeHTML(NO_A1C_HEADING)
    section = @html_output[/#{Regexp.escape("<h2>#{heading}</h2>")}(.*)/m, 1]
    crs_assert(section, "HTML missing no-A1c section")
    ul = section[%r{<ul>(.*?)</ul>}m, 1]
    return [] unless ul

    ul.scan(/<li>([^<]+)</).map { |cap| cap[0].strip.split.first }
  end
end

World(CrsGpraReportSteps)

Given(/^the "(rpms|epic|greenway)" synthetic parity fixture set$/) do |platform|
  population, resources, sources, root = load_parity_fixture(platform)
  @parity_fixture_root = root
  @fixture_platform = platform
  @period = population.period
  @resources = resources
  @fixture_sources = sources
end

Given("the reporting period {int}-{int}-{int} to {int}-{int}-{int}") do |ys, ms, ds, ye, me, de|
  @period = Date.new(ys, ms, ds)..Date.new(ye, me, de)
end

When("I render the CRS National GPRA report") do
  render_report
end

Then("the text and HTML output both begin with the CRS verification banner") do
  text, html = output_both
  banner = renderer_constants::BANNER
  crs_assert(text.lines.first.chomp == banner,
    "text first line was not the verification banner")
  crs_assert(html_body_plain(html).start_with?(banner),
    "HTML body plain text did not begin with the verification banner")
end

Then("the output names each parity fixture source") do
  output_both
  crs_assert(@fixture_sources, "missing parity fixture sources")
  @fixture_sources.each do |source|
    [ @text_output, @html_output ].each do |output|
      crs_assert(output.include?(source.id),
        "output did not include source id #{source.id.inspect}")
    end
  end
end

Then("the output shows the period {string} to {string}") do |start_date, end_date|
  output_both.each do |output|
    crs_assert(output.include?(start_date), "missing period start #{start_date}")
    crs_assert(output.include?(end_date), "missing period end #{end_date}")
  end
end

Then("the output does not contain {string}") do |phrase|
  output_both.each do |output|
    crs_assert(!output.downcase.include?(phrase.downcase),
      "output unexpectedly contained #{phrase.inspect}")
  end
end

Then("the output has a row for each of the 5 CRS measures") do
  crs_assert(@crs_report.results.size == 5,
    "expected 5 CRS measure results, got #{@crs_report.results.size}")
  @crs_report.results.each do |result|
    crs_assert(@text_output.include?(result.measure.title),
      "text missing #{result.measure.title}")
    crs_assert(@html_output.include?(CGI.escapeHTML(result.measure.title)),
      "HTML missing #{result.measure.title}")
  end
end

Then("each row shows the same numerator and denominator as NationalGpraReport#results") do
  not_verified = renderer_constants::NOT_VERIFIED
  @crs_report.results.each do |result|
    title = result.measure.title
    line = text_measure_row(title)
    assert_text_row_counts(line, title, result.numerator, result.denominator)
    assert_text_row_rate(line, title, result)
    crs_assert(line.include?(not_verified),
      "row #{line.inspect} missing #{not_verified.inspect}")
    tr = html_measure_row_html(title)
    assert_html_row_cells(tr, result, not_verified)
  end
end

Then("the output lists every patient for whom on_patient_list? {string} is true") do |list_name|
  expected = @crs_report.patient_list(list_name)
  expected.each do |patient|
    crs_assert(@text_output.include?(patient.id),
      "text missing patient id #{patient.id}")
    if patient.name.nil?
      crs_assert(@text_output.include?("(no name recorded)"),
        "text missing placeholder for #{patient.id}")
    else
      crs_assert(@text_output.include?(patient.name),
        "text missing patient name for #{patient.id}")
    end
  end
end

Then("no other patients appear in that list") do
  listed_ids = @crs_report.patient_list(CrsGpraReportSteps::NO_A1C).map(&:id)
  text_section = text_no_a1c_section
  text_ids = listed_ids.select { |id| text_section.include?(id) }
  crs_assert(text_ids.sort == listed_ids.sort,
    "text no-A1c section ids #{text_ids.inspect} != expected #{listed_ids.inspect}")

  html_ids = html_no_a1c_list_ids.sort
  crs_assert(html_ids == listed_ids.sort,
    "HTML no-A1c list ids #{html_ids.inspect} != expected #{listed_ids.inspect}")

  Rook::Crs::Population.new(@resources).patients.each do |patient|
    next if listed_ids.include?(patient.id)
    next unless @text_output.include?(patient.id)

    crs_assert(!text_section.include?(patient.id),
      "patient #{patient.id} appeared in no-A1c section but is not on patient_list")
  end
end

Given("a fixture set where no patient is in the {string} denominator") do |measure_label|
  population, resources, sources, root = load_parity_fixture("rpms")
  @parity_fixture_root = root
  @fixture_platform = "rpms"
  @fixture_sources = sources
  @period = population.period
  @resources = prune_patients_aged_12_through_17(resources, @period)
  report = Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period)
  dep12 = report.results.find { |r| r.measure.title == "Depression Screening (12-17)" }
  crs_assert(dep12, "Depression Screening (12-17) result missing")
  crs_assert(dep12.denominator.zero?,
    "expected zero Depression Screening 12-17 denominator after pruning, got #{dep12.denominator}")
end

Then("the {string} row shows {string} for its rate") do |title, rate_text|
  result = result_for_title(title)
  line = text_measure_row(title)
  crs_assert(line.include?(rate_text),
    "row #{line.inspect} did not show rate #{rate_text.inspect}")
  tr = html_measure_row_html(title)
  escaped = CGI.escapeHTML(rate_text)
  crs_assert(tr.include?("<td>#{escaped}</td>"),
    "HTML row for #{title} did not show rate cell #{rate_text.inspect}")
end

Given("the committed parity table for CRS verification scenarios") do
  @parity_table_base = JSON.parse(File.read(CrsGpraReportSteps::COMMITTED_TABLE, encoding: "UTF-8"))
end

Given("the CRS GPRA report is rendered from the rpms parity fixture set") do
  population, resources, sources, root = load_parity_fixture("rpms")
  @parity_fixture_root = root
  @fixture_sources = sources
  @period = population.period
  @resources = resources
end

Given("a complete CRS-sourced parity table with no mismatch on the rpms fixture set") do
  @parity_table = verified_table(@parity_table_base)
  @verification_measure_title = CrsGpraReportSteps::CONTROL_TITLE
end

Given("the parity table lists an unexplained mismatch for depression screening 18+") do
  @parity_table = verified_table(@parity_table_base)
  row = @parity_table.fetch("measures").find { |m| m.fetch("measure") == "Depression Screening 18+" }
  cell = row.fetch("cells").fetch("rpms")
  cell.fetch("mismatches") << {
    "parity_id" => "RP099",
    "population" => "denominator",
    "rook" => true,
    "golden" => false,
    "note" => "synthetic unexplained mismatch for scenario"
  }
  cell["mismatch_count"] = cell.fetch("mismatches").size
  @verification_measure_title = "Depression Screening (18+)"
end

Given("the parity table has no row for a measure in the report") do
  @parity_table = verified_table(@parity_table_base)
  @parity_table.fetch("measures").reject! { |m| m.fetch("measure") == "Poor Glycemic Control" }
  poor = Rook::Crs::NationalGpraReport::MEASURES.fetch("Poor Glycemic Control").call
  @verification_measure_title = poor.title
end

When("the CRS report renders") do
  render_report
end

Then("that measure reads {string}") do |status|
  title = @verification_measure_title
  result = result_for_title(title)
  line = text_measure_row(title)
  crs_assert(line.include?(status),
    "expected #{status.inspect} for #{title}, got #{line.inspect}")
  tr = html_measure_row_html(title)
  assert_html_row_cells(tr, result, status)
end

Then("every CRS measure reads {string}") do |status|
  @crs_report.results.each do |result|
    title = result.measure.title
    line = text_measure_row(title)
    crs_assert(line.include?(status), "expected #{status.inspect} for #{title}, got #{line.inspect}")
    tr = html_measure_row_html(title)
    assert_html_row_cells(tr, result, status)
  end
end

After do
  next unless @parity_fixture_root

  FileUtils.rm_rf(@parity_fixture_root)
  @parity_fixture_root = nil
end
