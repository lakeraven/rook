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
  BANNER = "Synthetic data. CRS v25 logic for 5 measures, tested against scenarios written from the " \
           "CRS v25 specification. Not yet compared with an actual CRS run."
  MATCHES = "matches CRS on the synthetic parity population"
  NOT_VERIFIED = "not verified"
  COMMITTED_TABLE = File.expand_path("../../parity/report/parity_table.json", __dir__).freeze
  NO_A1C = "diabetic patients without a documented A1c"

  module_function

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

  def verified_table(base)
    table = JSON.parse(JSON.generate(base))
    table["complete"] = true
    table["incomplete_reasons"] = []
    table["golden_master"] = table.fetch("golden_master").merge("source" => "crs-recording")
    table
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
end

World(CrsGpraReportSteps)

Given(/^the "(rpms|epic|greenway)" synthetic fixture set$/) do |platform|
  population, resources, sources, root = CrsGpraReportSteps.load_parity_fixture(platform)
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
  CrsGpraReportSteps.render_report
end

Then("the text and HTML output both begin with the CRS verification banner") do
  CrsGpraReportSteps.output_both.each do |output|
    CrsGpraReportSteps.crs_assert(output.start_with?(CrsGpraReportSteps::BANNER),
      "output did not begin with the verification banner")
  end
end

Then("the output names the fixture set {string}") do |platform|
  CrsGpraReportSteps.output_both.each do |output|
    CrsGpraReportSteps.crs_assert(output.include?(platform),
      "output did not name fixture set #{platform.inspect}")
  end
end

Then("the output shows the period {string} to {string}") do |start_date, end_date|
  CrsGpraReportSteps.output_both.each do |output|
    CrsGpraReportSteps.crs_assert(output.include?(start_date), "missing period start #{start_date}")
    CrsGpraReportSteps.crs_assert(output.include?(end_date), "missing period end #{end_date}")
  end
end

Then("the output does not contain {string}") do |phrase|
  CrsGpraReportSteps.output_both.each do |output|
    CrsGpraReportSteps.crs_assert(!output.downcase.include?(phrase.downcase),
      "output unexpectedly contained #{phrase.inspect}")
  end
end

Then("the output has a row for each of the 5 CRS measures") do
  CrsGpraReportSteps.crs_assert(@crs_report.results.size == 5,
    "expected 5 CRS measure results, got #{@crs_report.results.size}")
  @crs_report.results.each do |result|
    CrsGpraReportSteps.crs_assert(@text_output.include?(result.measure.title),
      "text missing #{result.measure.title}")
    CrsGpraReportSteps.crs_assert(@html_output.include?(CGI.escapeHTML(result.measure.title)),
      "HTML missing #{result.measure.title}")
  end
end

Then("each row shows the same numerator and denominator as NationalGpraReport#results") do
  @crs_report.results.each do |result|
    title = result.measure.title
    CrsGpraReportSteps.crs_assert(@text_output.include?(title), "missing row for #{title}")
    CrsGpraReportSteps.crs_assert(@text_output.include?(result.numerator.to_s),
      "#{title}: numerator #{result.numerator} missing from text")
    CrsGpraReportSteps.crs_assert(@text_output.include?(result.denominator.to_s),
      "#{title}: denominator #{result.denominator} missing from text")
    unless result.denominator.zero?
      CrsGpraReportSteps.crs_assert(@text_output.include?(format("%.1f%%", result.rate_percent)),
        "#{title}: rate missing from text")
    end
  end
end

Then("the output lists every patient for whom on_patient_list? {string} is true") do |list_name|
  expected = @crs_report.patient_list(list_name)
  expected.each do |patient|
    CrsGpraReportSteps.crs_assert(@text_output.include?(patient.id),
      "text missing patient id #{patient.id}")
    if patient.name.nil?
      CrsGpraReportSteps.crs_assert(@text_output.include?("(no name recorded)"),
        "text missing placeholder for #{patient.id}")
    else
      CrsGpraReportSteps.crs_assert(@text_output.include?(patient.name),
        "text missing patient name for #{patient.id}")
    end
  end
end

Then("no other patients appear in that list") do
  section = @text_output[/Diabetic patients without a documented A1c.*/m] || @text_output
  listed_ids = @crs_report.patient_list(CrsGpraReportSteps::NO_A1C).map(&:id)
  Rook::Crs::Population.new(@resources).patients.each do |patient|
    next if listed_ids.include?(patient.id)
    next unless @text_output.include?(patient.id)

    CrsGpraReportSteps.crs_assert(!section.include?(patient.id),
      "patient #{patient.id} appeared in no-A1c section but is not on patient_list")
  end
end

Given("a fixture set where no patient is in the {string} denominator") do |measure_label|
  population, resources, sources, root = CrsGpraReportSteps.load_parity_fixture("rpms")
  @parity_fixture_root = root
  @fixture_platform = "rpms"
  @fixture_sources = sources
  @period = population.period
  @resources = CrsGpraReportSteps.prune_patients_aged_12_through_17(resources, @period)
  report = Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period)
  dep12 = report.results.find { |r| r.measure.title == "Depression Screening (12-17)" }
  CrsGpraReportSteps.crs_assert(dep12, "Depression Screening (12-17) result missing")
  CrsGpraReportSteps.crs_assert(dep12.denominator.zero?,
    "expected zero Depression Screening 12-17 denominator after pruning, got #{dep12.denominator}")
end

Then("the {string} row shows {string} for its rate") do |title, rate_text|
  row = @text_output.lines.find { |line| line.include?(title) }
  CrsGpraReportSteps.crs_assert(row, "no text row for #{title.inspect}")
  CrsGpraReportSteps.crs_assert(row.include?(rate_text),
    "row #{row.inspect} did not show rate #{rate_text.inspect}")
end

Given("the committed parity table for CRS verification scenarios") do
  @parity_table_base = JSON.parse(File.read(CrsGpraReportSteps::COMMITTED_TABLE, encoding: "UTF-8"))
end

Given("the CRS GPRA report is rendered from the rpms parity fixture set") do
  population, resources, sources, root = CrsGpraReportSteps.load_parity_fixture("rpms")
  @parity_fixture_root = root
  @fixture_sources = sources
  @period = population.period
  @resources = resources
  @parity_table = CrsGpraReportSteps.verified_table(@parity_table_base || @parity_table)
end

Given("the committed parity table has no unexplained mismatch for controlling high blood pressure") do
  @parity_table = CrsGpraReportSteps.verified_table(@parity_table_base)
  @verification_measure_label = "Controlling High Blood Pressure"
  @verification_measure_title = "Controlling High Blood Pressure — Million Hearts"
end

Given("the parity table lists an unexplained mismatch for depression screening 18+") do
  @parity_table = CrsGpraReportSteps.verified_table(@parity_table_base)
  row = @parity_table.fetch("measures").find { |m| m.fetch("measure") == "Depression Screening 18+" }
  cell = row.fetch("cells").fetch("rpms")
  cell.fetch("mismatches") << {
    "parity_id" => "RP099",
    "population" => "denominator",
    "rook" => true,
    "golden" => false,
    "cause" => "rook-bug",
    "note" => "synthetic unexplained mismatch for scenario"
  }
  cell["mismatch_count"] = cell.fetch("mismatches").size
  @verification_measure_label = "Depression Screening 18+"
  @verification_measure_title = "Depression Screening (18+)"
end

Given("the parity table has no row for a measure in the report") do
  @parity_table = CrsGpraReportSteps.verified_table(@parity_table_base)
  @parity_table.fetch("measures").reject! { |m| m.fetch("measure") == "Poor Glycemic Control" }
  @verification_measure_label = "Poor Glycemic Control"
  poor = Rook::Crs::NationalGpraReport::MEASURES.fetch("Poor Glycemic Control").call
  @verification_measure_title = poor.title
end

When("the CRS report renders") do
  CrsGpraReportSteps.render_report
end

Then("that measure reads {string}") do |status|
  title = @verification_measure_title
  line = @text_output.lines.find { |l| l.include?(title) }
  CrsGpraReportSteps.crs_assert(line, "no text row for #{title.inspect}")
  CrsGpraReportSteps.crs_assert(line.include?(status),
    "expected #{status.inspect} for #{title}, got #{line.inspect}")
end

After do
  next unless @parity_fixture_root

  FileUtils.rm_rf(@parity_fixture_root)
  @parity_fixture_root = nil
end
