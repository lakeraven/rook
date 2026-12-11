# frozen_string_literal: true

# Steps for features/harness/crs_golden_master.feature (rook#206).

require "date"
require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/population_renderer"
require_relative "../../parity/support/parity_table"

module CrsGoldenMasterHarnessWorld
  TABLE = ParityHarness::ParityTable
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  REPO_FIXTURE = File.expand_path("../../parity/golden_master/fixture.yml", __dir__).freeze
  CRS_FIXTURE = File.expand_path("../../../test/fixtures/parity/crs-v26-2025-01-01_2025-12-31.json", __dir__).freeze

  def crs_assert(condition, message)
    raise "CRS golden master assertion failed: #{message}" unless condition
  end

  def crs_assert_equal(expected, actual, message = nil)
    return if expected == actual

    detail = message ? "#{message}: " : ""
    raise "CRS golden master assertion failed: #{detail}expected #{expected.inspect}, got #{actual.inspect}"
  end

  def crs_render_root
    @crs_render_root ||= Dir.mktmpdir("crs-golden-render-")
  end

  def crs_population
    @crs_population ||= POP.load
  end

  def crs_renderer
    @crs_renderer ||= RENDERER.new(crs_population)
  end

  def crs_empty_causes_path
    @crs_empty_causes_path ||= begin
      path = File.join(crs_render_root, "empty-causes.yml")
      File.write(path, YAML.dump({ "causes" => [] }))
      path
    end
  end

  def crs_golden_document_for(population)
    fixture = YAML.safe_load_file(REPO_FIXTURE, permitted_classes: [ Date ], aliases: false)
    measures = fixture.fetch("measures").to_h { |label, row|
      [
        label,
        {
          "denominator" => row.fetch("denominator"),
          "numerator" => row.fetch("numerator"),
          "exclusion" => []
        }
      ]
    }
    {
      "source" => "crs",
      "bgp_build" => "SYNTHETIC CLINICAL REPORTING 26.0",
      "twin_image" => "synthetic-twin-image",
      "population_hash" => population.content_hash,
      "period" => { "start" => "2025-01-01", "end" => "2025-12-31" },
      "measures" => measures
    }
  end

  def write_crs_golden(document)
    path = File.join(crs_render_root, "crs-golden.json")
    File.write(path, "#{JSON.pretty_generate(document)}\n")
    path
  end

  def run_parity_suite(expect_failure: false)
    @crs_generate_error = nil
    @crs_parity_table = TABLE.generate(
      population: crs_population,
      renderings_root: crs_render_root,
      golden_master_path: @crs_golden_path,
      causes_path: @crs_causes_path
    )
    crs_assert(!expect_failure, "expected parity suite to fail but it succeeded") if expect_failure
  rescue TABLE::Error, ArgumentError => error
    @crs_generate_error = error
    @crs_parity_table = nil
    crs_assert(expect_failure, "expected parity suite to succeed but got #{error.class}: #{error.message}") if !expect_failure
  end

  def crs_measure_row(label)
    @crs_parity_table.to_h.fetch("measures").find { |row| row.fetch("measure") == label }
  end
end

World(CrsGoldenMasterHarnessWorld)

Given("a golden master whose membership matches Rook's for {string}") do |measure|
  crs_renderer.render("rpms", root: crs_render_root)
  document = crs_golden_document_for(crs_population)
  crs_assert(document.fetch("measures").key?(measure), "fixture missing measure #{measure.inspect}")
  @crs_golden_path = write_crs_golden(document)
  @crs_causes_path = crs_empty_causes_path
  @crs_focus_measure = measure
end

Given("a golden master that puts parity patient {string} in the numerator and Rook does not") do |parity_id|
  crs_renderer.render("rpms", root: crs_render_root)
  document = crs_golden_document_for(crs_population)
  poor = document.fetch("measures").fetch("Poor Glycemic Control")
  poor["numerator"] = (poor.fetch("numerator") + [ parity_id ]).uniq.sort
  @crs_golden_path = write_crs_golden(document)
  @crs_causes_path = crs_empty_causes_path
  @crs_focus_measure = "Poor Glycemic Control"
  @crs_focus_parity_id = parity_id
end

Given("the parity population changed after the golden master was recorded") do
  data = YAML.safe_load_file(ParityHarness::ParityPopulation::DEFAULT_PATH, permitted_classes: [ Date ], aliases: false)
  data.fetch("patients").first.fetch("labs").first["value"] = 12.3
  @crs_population = ParityHarness::ParityPopulation.new(data)
  @crs_renderer = ParityHarness::PopulationRenderer.new(@crs_population)
  crs_renderer.render("rpms", root: crs_render_root)
  committed = ParityHarness::ParityPopulation.load
  document = crs_golden_document_for(committed)
  @crs_golden_path = write_crs_golden(document)
  @crs_causes_path = crs_empty_causes_path
end

Given("no golden master file for the period") do
  crs_renderer.render("rpms", root: crs_render_root)
  basename = File.basename(ParityHarness::ParityTable.crs_golden_path(crs_population))
  @crs_golden_path = File.join(crs_render_root, basename)
  crs_assert(!File.file?(@crs_golden_path), "expected no golden master file for the period")
  @crs_causes_path = crs_empty_causes_path
end

When("the parity suite runs") do
  run_parity_suite(expect_failure: false)
end

When("the parity suite runs expecting failure") do
  run_parity_suite(expect_failure: true)
end

Then("the parity table shows {string} as {string}") do |measure, status|
  crs_assert(@crs_parity_table, "expected parity table generation to succeed")
  row = crs_measure_row(measure)
  crs_assert(row, "missing measure row #{measure.inspect}")
  crs_assert_equal(status, row.fetch("crs_parity"))
end

Then("the suite fails naming {string} and the measure") do |parity_id|
  crs_assert(@crs_generate_error, "expected parity suite failure")
  message = @crs_generate_error.message
  crs_assert(message.include?(parity_id), "message missing parity id #{parity_id.inspect}: #{message}")
  crs_assert(message.include?(@crs_focus_measure), "message missing measure: #{message}")
end

Then("the parity table does not show that measure as {string}") do |forbidden_status|
  crs_assert(forbidden_status == "matches CRS", "step only models a forbidden match status")
  crs_assert(@crs_generate_error, "expected parity suite failure")
  crs_assert(@crs_parity_table.nil?, "expected no parity table when generation fails closed")
  crs_assert(
    @crs_generate_error.is_a?(ParityHarness::ParityTable::UnexplainedMismatch),
    "expected unexplained mismatch so the measure cannot read as matching CRS"
  )

  causes = {
    "causes" => [
      {
        "measure" => @crs_focus_measure,
        "platform" => "rpms",
        "population" => "numerator",
        "rook" => "out",
        "parity_ids" => [ @crs_focus_parity_id ],
        "cause" => "rook-bug",
        "note" => "Synthetic numerator disagreement for CRS golden master harness."
      }
    ]
  }
  causes_path = File.join(crs_render_root, "explained-causes.yml")
  File.write(causes_path, YAML.dump(causes))
  table = ParityHarness::ParityTable.generate(
    population: crs_population,
    renderings_root: crs_render_root,
    golden_master_path: @crs_golden_path,
    causes_path: causes_path
  )
  row = table.to_h.fetch("measures").find { |entry| entry.fetch("measure") == @crs_focus_measure }
  crs_assert(row, "missing measure row #{@crs_focus_measure.inspect}")
  crs_assert_equal("does not match CRS", row.fetch("crs_parity"))
end

Then("it fails, saying the golden master must be re-recorded") do
  crs_assert(@crs_generate_error, "expected stale golden master failure")
  crs_assert(
    /golden master must be re-recorded/i.match?(@crs_generate_error.message),
    "message missing re-recorded wording: #{@crs_generate_error.message}"
  )
end

Then("every measure shows {string}") do |status|
  crs_assert(@crs_parity_table, "expected parity table generation to succeed")
  ParityHarness::ParityTable::MEASURES.each do |label|
    row = crs_measure_row(label)
    crs_assert(row, "missing measure row #{label.inspect}")
    crs_assert_equal(status, row.fetch("crs_parity"), label)
  end
end
