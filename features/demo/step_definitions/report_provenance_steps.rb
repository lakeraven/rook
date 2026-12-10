# frozen_string_literal: true

require "cgi/escape"
require "date"
require "fileutils"
require "json"
require "tmpdir"
require_relative "crs_gpra_report_steps"

module ReportProvenanceSteps
  module_function

  def provenance_assert(condition, message)
    raise "BDD assertion failed: #{message}" unless condition
  end

  def build_provenance(env: ENV.to_hash)
    require "rook/provenance"

    source_ids = @fixture_feeds.map { |feed| feed.source.id }
    Rook::Provenance.new(
      source_ids: source_ids,
      data_set: @fixture_set_name,
      clock: -> { @fixed_clock },
      env: env
    )
  end

  def render_crs_report(provenance)
    require "rook/crs/national_gpra_report"
    require "rook/crs/report_renderer"

    resources = Rook::Ingest.load(*@fixture_feeds)
    period = Rook::Demo::Report::DEFAULT_PERIOD
    report = Rook::Crs::NationalGpraReport.new(resources: resources, period: period)
    sources = @fixture_feeds.map(&:source)
    table = JSON.parse(File.read(CrsGpraReportSteps::COMMITTED_TABLE, encoding: "UTF-8"))
    renderer = Rook::Crs::ReportRenderer.new(
      report,
      sources: sources,
      parity_table: table,
      provenance: provenance
    )
    @text_output = renderer.to_text
    @html_output = renderer.to_html
  end

  def render_demo_uds_report(provenance)
    require "rook/demo/report_renderer"

    population = Rook::Demo::SyntheticPopulation.ingest(*@fixture_feeds)
    report = Rook::Demo::Report.uds(population: population)
    renderer = Rook::Demo::ReportRenderer.new(report, provenance: provenance)
    @text_output = renderer.to_text
    @html_output = renderer.to_html
  end

  def render_demo_gpra_report(provenance)
    require "rook/demo/gpra_report_renderer"

    population = Rook::Demo::SyntheticPopulation.ingest(*@fixture_feeds)
    report = Rook::Demo::Report.gpra(population: population)
    renderer = Rook::Demo::GPRAReportRenderer.new(report, provenance: provenance)
    @text_output = renderer.to_text
    @html_output = renderer.to_html
  end

  def render_consortium_dashboard(provenance)
    require "rook/demo/consortium_dashboard_renderer"

    consortium = Rook::Demo::Consortium.build
    renderer = Rook::Demo::ConsortiumDashboardRenderer.new(consortium, provenance: provenance)
    @text_output = renderer.to_text
    @html_output = renderer.to_html
  end

  def render_named_report(report_name, provenance)
    case report_name
    when "CRS National GPRA report"
      render_crs_report(provenance)
    when "demo UDS report"
      render_demo_uds_report(provenance)
    when "demo GPRA report"
      render_demo_gpra_report(provenance)
    when "consortium dashboard"
      render_consortium_dashboard(provenance)
    else
      raise "unknown report name #{report_name.inspect}"
    end
  end
end

World(ReportProvenanceSteps)

Given(/^the clock reads (\S+)$/) do |iso|
  @fixed_clock = Time.iso8601(iso)
end

Given("ROOK_GIT_SHA is unset and git is not available") do
  @saved_rook_git_sha = ENV.delete("ROOK_GIT_SHA")
  @saved_path = ENV.fetch("PATH", nil)
  @empty_path_dir = Dir.mktmpdir
  ENV["PATH"] = @empty_path_dir
end

After do
  next unless @empty_path_dir

  ENV["PATH"] = @saved_path if @saved_path
  ENV["ROOK_GIT_SHA"] = @saved_rook_git_sha if @saved_rook_git_sha
  FileUtils.rm_rf(@empty_path_dir)
  @empty_path_dir = nil
  @saved_path = nil
  @saved_rook_git_sha = nil
end

When(/^I render the (CRS National GPRA report|demo UDS report|demo GPRA report|consortium dashboard) as text and HTML$/) do |report_name|
  provenance_assert(@fixture_feeds, "run the synthetic fixture set Given first")
  provenance = build_provenance
  render_named_report(report_name, provenance)
end

When("I render the CRS National GPRA report with provenance") do
  provenance_assert(@fixture_feeds, "run the synthetic fixture set Given first")
  env = ENV.to_hash
  env.delete("ROOK_GIT_SHA")
  provenance = build_provenance(env: env)
  render_crs_report(provenance)
end

Then("both outputs contain the source descriptor id") do
  primary_id = @fixture_feeds.first.source.id
  provenance_assert(@text_output && @html_output, "render a report first")
  [ @text_output, @html_output ].each do |output|
    provenance_assert(output.include?(primary_id),
      "output missing primary source id #{primary_id.inspect}")
  end
end

Then("both outputs contain the fixture set name") do
  name = @fixture_set_name
  provenance_assert(name, "fixture set name not recorded")
  provenance_assert(@text_output && @html_output, "render a report first")
  [ @text_output, @html_output ].each do |output|
    provenance_assert(output.include?(name), "output missing fixture set name #{name.inspect}")
  end
end

Then('both outputs contain "Rook <version>"') do
  needle = "Rook #{Rook::VERSION}"
  provenance_assert(@text_output && @html_output, "render a report first")
  [ @text_output, @html_output ].each do |output|
    provenance_assert(output.include?(needle), "output missing #{needle.inspect}")
  end
end

Then("both outputs contain {string}") do |fragment|
  provenance_assert(@text_output && @html_output, "render a report first")
  [ @text_output, @html_output ].each do |output|
    provenance_assert(output.include?(fragment), "output missing #{fragment.inspect}")
  end
end

Then('the provenance line shows "unknown" for the commit') do
  provenance_assert(@text_output && @html_output, "render a report first")
  [ @text_output, @html_output ].each do |output|
    provenance_assert(output.include?("commit unknown"),
      "output missing commit unknown: #{output.lines.last&.chomp.inspect}")
  end
end
