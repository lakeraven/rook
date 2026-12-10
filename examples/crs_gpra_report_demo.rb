# frozen_string_literal: true

# Renders the CRS National GPRA report for one synthetic parity fixture set.
# Prints the text report to stdout and writes an HTML report. The population
# is the committed parity fixture (synthetic patients only).
#
# Usage:
#   ruby -Ilib examples/crs_gpra_report_demo.rb
#       # rpms, writes tmp/crs_gpra_report.html
#   ruby -Ilib examples/crs_gpra_report_demo.rb epic
#       # epic, writes tmp/crs_gpra_report.html
#   ruby -Ilib examples/crs_gpra_report_demo.rb greenway out.html
#       # writes out.html
#
# Accepted fixture sets: rpms, epic, greenway.

require "fileutils"
require "json"
require "tmpdir"

require "rook/crs"
require "rook/ingest"
require_relative "../features/parity/support/parity_population"
require_relative "../features/parity/support/population_renderer"

ROOT = File.expand_path("..", __dir__).freeze
ACCEPTED = %w[rpms epic greenway].freeze
TABLE_PATH = File.join(ROOT, "features/parity/report/parity_table.json").freeze

fixture_set = ARGV[0] || "rpms"
out_path = ARGV[1] || File.join(ROOT, "tmp/crs_gpra_report.html")

unless ACCEPTED.include?(fixture_set)
  abort "Unknown fixture set #{fixture_set}. Accepted names: #{ACCEPTED.join(", ")}."
end

population = ParityHarness::ParityPopulation.load
root = nil
begin
  root = Dir.mktmpdir
  feeds = ParityHarness::PopulationRenderer.new(population).render(fixture_set, root: root)
  resources = Rook::Ingest.load(*feeds)
  report = Rook::Crs::NationalGpraReport.new(resources: resources, period: population.period)
  table = JSON.parse(File.read(TABLE_PATH, encoding: "UTF-8"))
  sources = feeds.map(&:source)
  provenance = Rook::Provenance.new(source_ids: sources.map(&:id), data_set: fixture_set)
  renderer = Rook::Crs::ReportRenderer.new(
    report, sources: sources, parity_table: table, provenance: provenance
  )

  puts renderer.to_text
  puts
  puts "Fixture set: #{fixture_set}"
  sources.each { |source| puts source.id }
  FileUtils.mkdir_p(File.dirname(out_path))
  File.write(out_path, renderer.to_html)
  puts "HTML report written to: #{out_path}"
ensure
  FileUtils.rm_rf(root) if root
end
