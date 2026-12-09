# frozen_string_literal: true

# Steps for features/harness/crs_release_names.feature (rook#213).

require "fileutils"
require "json"
require "tmpdir"
require "rook/ingest"
require_relative "../../../test/support/crs_release_names_scan"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/population_renderer"

module CrsReleaseNamesHarnessWorld
  COMMITTED_TABLE = File.expand_path("../../parity/report/parity_table.json", __dir__).freeze

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end
end

World(CrsReleaseNamesHarnessWorld)

Before do
  @crs_release_render_root = nil
end

After do
  FileUtils.rm_rf(@crs_release_render_root) if @crs_release_render_root
end

When(/\Athe repo is searched for "crs-v25", "@crs-v25" and "v25\.1" outside docs\/measures\/evidence\/crs-v25\/\z/) do
  files = CrsReleaseNamesScan.tracked_files
  harness_assert files.any?, "git ls-files must list tracked paths"
  harness_assert CrsReleaseNamesScan.evidence_dir_exists?,
                  "v25 evidence directory must exist under docs/measures/evidence/crs-v25/"
  @crs_release_scan_offenses = CrsReleaseNamesScan.offenses
end

Then("nothing is found except history notes that say v25 is superseded") do
  offenses = @crs_release_scan_offenses || []
  harness_assert offenses.empty?,
                  "lines must cite superseded history or drop v25 naming:\n#{offenses.join("\n")}"
end

When("the National GPRA report renders") do
  @crs_release_render_root = Dir.mktmpdir
  population = ParityHarness::ParityPopulation.load
  feeds = ParityHarness::PopulationRenderer.new(population).render("rpms", root: @crs_release_render_root)
  resources = Rook::Ingest.load(*feeds)
  require "rook/crs/national_gpra_report"
  require "rook/crs/report_renderer"
  report = Rook::Crs::NationalGpraReport.new(resources: resources, period: population.period)
  table = JSON.parse(File.read(CrsReleaseNamesHarnessWorld::COMMITTED_TABLE, encoding: "UTF-8"))
  renderer = Rook::Crs::ReportRenderer.new(
    report,
    sources: feeds.map(&:source),
    parity_table: table
  )
  @crs_release_report_text = renderer.to_text
end

Then("its banner names CRS 26.0") do
  banner_line = @crs_release_report_text.lines.first.chomp
  harness_assert banner_line.include?("CRS 26.0"),
                 "expected banner to name CRS 26.0, got #{banner_line.inspect}"
  harness_assert !banner_line.include?("v25"),
                 "banner must not name v25, got #{banner_line.inspect}"
end
