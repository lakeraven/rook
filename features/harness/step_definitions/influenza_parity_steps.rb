# frozen_string_literal: true

# Steps for features/harness/influenza_parity.feature (rook#257).
#
# Scenario 1 reads the committed golden master and regenerates the table with
# committed mismatch causes. It checks crs_parity "matches CRS" and zero rpms
# mismatches; the five commercial platforms carry supplemental-fact causes, so for
# them it checks only that every mismatch is explained by a recorded cause, not that
# every commercial cell is 0. The issue's "for every platform" is read that way.
# Scenario 2 drives the recorder with fakes only.

require "date"
require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../parity/support/crs_report"
require_relative "../../parity/support/golden_master_recorder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/population_renderer"
require_relative "../../parity/support/parity_table"
require_relative "golden_master_steps"

module InfluenzaParityHarnessWorld
  TABLE = ParityHarness::ParityTable
  RENDERER = ParityHarness::PopulationRenderer
  RECORDER = ParityHarness::GoldenMasterRecorder
  POP = ParityHarness::ParityPopulation
  LABELS = [ "Influenza 6 months-17", "Influenza 18+" ].freeze
  COMMITTED_TABLE = File.expand_path("../../parity/report/parity_table.json", __dir__).freeze
  COMMITTED_CAUSES = File.expand_path("../../parity/mismatch_causes.yml", __dir__).freeze

  def influenza_assert(condition, message)
    raise "influenza parity assertion failed: #{message}" unless condition
  end

  def influenza_population
    @influenza_population ||= POP.load
  end

  def influenza_committed_golden
    path = TABLE.crs_golden_path(influenza_population)
    influenza_assert(File.file?(path), "committed CRS golden master #{File.basename(path)} is missing")
    JSON.parse(File.read(path, encoding: "UTF-8"))
  end
end

# CRS result with every measure except the two influenza lists (scenario 2).
class InfluenzaOmittingHarnessReport < HarnessGoldenReport
  SKIP = [ "Influenza", "Influenza 6 months-17" ].freeze

  def run(period:)
    HarnessGoldenMasterWorld::REPORT::MEASURES.each_with_object({}) do |measure, acc|
      next acc if SKIP.include?(measure.name)

      numerator = measure.lists.fetch(:numerator).values.to_h { |name| [ name, [] ] }
      exclusion = measure.lists.fetch(:exclusion)
      exclusion_lists = exclusion.empty? ? {} : exclusion.values.to_h { |name| [ name, [] ] }
      denominator = @hrns.values.dup
      acc[measure.name] = {
        "numerator" => numerator,
        "denominator" => denominator,
        "exclusion" => exclusion_lists,
        "patients" => patients_for_measure(measure, numerator, denominator, exclusion_lists)
      }
    end
  end

  def initialize(hrns:, printed_name_by_hrn:)
    super(hrns: hrns, printed_name_by_hrn: printed_name_by_hrn, omit_measure: nil, full_measures: true)
  end
end

World(InfluenzaParityHarnessWorld)

Given("the CRS 26.0 golden master recorded from the twin includes influenza") do
  golden = influenza_committed_golden
  influenza_assert(golden.fetch("source") == "crs", "golden master must be CRS-recorded")
  influenza_assert(golden.fetch("bgp_build").end_with?("26.0"), "golden master must be CRS 26.0")
  measures = golden.fetch("measures")
  InfluenzaParityHarnessWorld::LABELS.each do |label|
    row = measures[label]
    influenza_assert(row.is_a?(Hash), "golden master lacks #{label}")
    influenza_assert(row.fetch("denominator").any?, "#{label} CRS denominator is empty")
  end
  @influenza_golden_path = InfluenzaParityHarnessWorld::TABLE.crs_golden_path(influenza_population)
  @influenza_render_root = Dir.mktmpdir("influenza-parity-render-")
  InfluenzaParityHarnessWorld::RENDERER.new(influenza_population).render("rpms", root: @influenza_render_root)
  ParityHarness::PopulationRenderer::PLATFORMS.each do |platform|
    next if platform == "rpms"

    InfluenzaParityHarnessWorld::RENDERER.new(influenza_population).render(platform, root: @influenza_render_root)
  end
end

When("the parity table is regenerated") do
  @influenza_table = InfluenzaParityHarnessWorld::TABLE.generate(
    population: influenza_population,
    renderings_root: @influenza_render_root,
    golden_master_path: @influenza_golden_path,
    causes_path: InfluenzaParityHarnessWorld::COMMITTED_CAUSES
  )
end

Then("{string} and {string} read {string} on rpms with every other platform's mismatch explained by a recorded cause") do |first, second, expected_parity|
  table = InfluenzaParityHarnessWorld::TABLE
  influenza_assert(expected_parity == table::MATCHES_CRS, "step expects matches CRS")
  [ first, second ].each do |label|
    row = @influenza_table.to_h.fetch("measures").find { |entry| entry.fetch("measure") == label }
    influenza_assert(row, "regenerated table lacks #{label}")
    influenza_assert(row.fetch("crs_parity") == table::MATCHES_CRS, "#{label} crs_parity")
    table::PLATFORMS.each do |platform|
      cell = row.fetch("cells").fetch(platform)
      mismatches = cell.fetch("mismatches")
      influenza_assert(cell.fetch("mismatch_count").zero? == mismatches.empty?,
        "#{label} #{platform}: mismatch_count disagrees with the mismatches list")
      if platform == "rpms"
        influenza_assert(mismatches.empty?, "#{label} rpms: #{mismatches.size} mismatches")
      end
      causes = YAML.safe_load_file(InfluenzaParityHarnessWorld::COMMITTED_CAUSES, permitted_classes: [ Date ], aliases: false)
        .fetch("causes")
      mismatches.each do |entry|
        cause = entry["cause"]
        influenza_assert(cause.is_a?(String) && !cause.empty?,
          "#{label} #{platform} #{entry["parity_id"]}: mismatch carries no cause")
      end
      unexplained = mismatches.reject { |entry|
        rook = entry.fetch("rook") ? "in" : "out"
        causes.any? { |cause|
          cause["measure"] == label && cause["platform"] == platform &&
            cause["population"] == entry.fetch("population") && cause["rook"] == rook &&
            Array(cause["parity_ids"]).include?(entry.fetch("parity_id"))
        }
      }.map { |entry| entry.fetch("parity_id") }
      influenza_assert(unexplained.empty?,
        "#{label} #{platform}: unexplained mismatches #{unexplained.inspect}")
    end
  end
end

Given("a twin CRS output with no influenza rows") do
  recorder = InfluenzaParityHarnessWorld::RECORDER
  @influenza_recorder_dir = Dir.mktmpdir("influenza-recorder-")
  @influenza_golden_path_before = recorder.path_for(influenza_population.period, dir: @influenza_recorder_dir)
  File.write(@influenza_golden_path_before, @influenza_pinned_bytes = "{ \"pinned\": true }\n")

  population_path = File.join(Dir.mktmpdir("influenza-pop-"), "seedable.yml")
  FileUtils.cp(HarnessGoldenMasterWorld::SEEDABLE_TEMPLATE, population_path)
  twin = ClosableHarnessTwin.new
  seeder = HarnessGoldenSeeder.new
  report = InfluenzaOmittingHarnessReport.new(
    hrns: seeder.hrns,
    printed_name_by_hrn: seeder.printed_name_by_hrn
  )
  @influenza_recorder = recorder.new(
    population_path: population_path,
    out_dir: @influenza_recorder_dir,
    twin_image: "example.test/rook-parity:offline-influenza",
    twin_source: -> { twin },
    site_setup: ->(_t) { },
    seeder_for: ->(_t) { seeder },
    report_for: ->(_t) { report },
    bgp_build_for: ->(_t) { "IHS CLINICAL REPORTING 26.0" }
  )
end

Then("the recording fails naming the missing influenza measures") do
  influenza_assert(@influenza_record_error, "expected recorder to refuse")
  message = @influenza_record_error.message
  influenza_assert(message.start_with?("could not determine CRS membership: "), message)
  InfluenzaParityHarnessWorld::LABELS.each { |label| influenza_assert(message.include?(label), message) }
  influenza_assert(File.read(@influenza_golden_path_before) == @influenza_pinned_bytes,
    "existing golden file must stay byte-identical")
end
