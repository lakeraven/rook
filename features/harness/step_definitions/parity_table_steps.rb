# frozen_string_literal: true

# Steps for features/harness/parity_table.feature (rook#149).

require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/population_renderer"
require_relative "../../parity/support/parity_table"

module ParityTableHarnessWorld
  TABLE = ParityHarness::ParityTable
  FIXTURE_GOLDEN = File.expand_path("../../parity/golden_master/fixture.yml", __dir__).freeze
  COMMITTED_CAUSES = File.expand_path("../../parity/mismatch_causes.yml", __dir__).freeze

  def parity_table_assert(condition, message)
    raise "parity table assertion failed: #{message}" unless condition
  end

  def harness_population
    @harness_population ||= ParityHarness::ParityPopulation.load
  end

  def harness_renderer
    @harness_renderer ||= ParityHarness::PopulationRenderer.new(harness_population)
  end

  def render_root
    @render_root ||= Dir.mktmpdir("parity-table-render-")
  end

  def render_all_platforms_except(skip_platform: nil)
    ParityHarness::PopulationRenderer::PLATFORMS.each do |platform|
      next if skip_platform && platform == skip_platform

      harness_renderer.render(platform, root: render_root)
    end
  end

  def supplemental_note
    @supplemental_note ||= begin
      data = YAML.safe_load_file(COMMITTED_CAUSES, permitted_classes: [ Date ], aliases: false)
      data.fetch("causes").first.fetch("note")
    end
  end

  def commercial_causes_yaml
    commercial = ParityHarness::PopulationRenderer::PLATFORMS - %w[rpms]
    golden = YAML.safe_load_file(golden_master_path, permitted_classes: [ Date ], aliases: false)
    entries = []
    TABLE::MEASURES.product(commercial).each do |measure, platform|
      row = golden.fetch("measures").fetch(measure)
      denom = row.fetch("denominator").sort
      numer = row.fetch("numerator").sort
      unless denom.empty?
        entries << {
          "measure" => measure,
          "platform" => platform,
          "population" => "denominator",
          "rook" => "out",
          "parity_ids" => denom,
          "cause" => "supplemental-fact",
          "note" => supplemental_note
        }
      end
      next if numer.empty?

      entries << {
        "measure" => measure,
        "platform" => platform,
        "population" => "numerator",
        "rook" => "out",
        "parity_ids" => numer,
        "cause" => "supplemental-fact",
        "note" => supplemental_note
      }
    end
    { "causes" => entries }
  end

  def golden_master_path
    @golden_master_path ||= FIXTURE_GOLDEN
  end

  def causes_path
    @causes_path ||= begin
      path = File.join(render_root, "causes.yml")
      File.write(path, YAML.dump(commercial_causes_yaml))
      path
    end
  end

  def generate_parity_table
    @generate_error = nil
    @parity_table = TABLE.generate(
      population: harness_population,
      renderings_root: render_root,
      golden_master_path: golden_master_path,
      causes_path: causes_path
    )
  rescue TABLE::Error, ArgumentError => error
    @generate_error = error
    @parity_table = nil
  end
end

World(ParityTableHarnessWorld)

Given("a golden master and the six platform renderings") do
  render_all_platforms_except
  @golden_master_path = ParityTableHarnessWorld::FIXTURE_GOLDEN
  @causes_path = nil
end

Given("rook's membership differs from CRS for one patient with no recorded cause") do
  harness_renderer.render("rpms", root: render_root)
  golden = YAML.safe_load_file(ParityTableHarnessWorld::FIXTURE_GOLDEN, permitted_classes: [ Date ], aliases: false)
  dep = golden.fetch("measures").fetch("Depression Screening 18+")
  dep["numerator"] = (dep.fetch("numerator") + [ "RP009" ]).uniq
  path = File.join(render_root, "golden-extra-numerator.yml")
  File.write(path, YAML.dump(golden))
  @golden_master_path = path
  @causes_path = File.join(render_root, "empty-causes.yml")
  File.write(@causes_path, YAML.dump({ "causes" => [] }))
end

Given("no rendering exists for {string}") do |platform|
  render_all_platforms_except(skip_platform: platform)
  @skipped_rendering_platform = platform
  @golden_master_path = ParityTableHarnessWorld::FIXTURE_GOLDEN
  @causes_path = File.join(render_root, "causes.yml")
  File.write(@causes_path, YAML.dump(commercial_causes_yaml))
end

Given("the committed table") do
  render_all_platforms_except
  @golden_master_path = ParityTableHarnessWorld::FIXTURE_GOLDEN
  @causes_path = File.join(render_root, "causes.yml")
  File.write(@causes_path, YAML.dump(commercial_causes_yaml))
  table = ParityTableHarnessWorld::TABLE.generate(
    population: harness_population,
    renderings_root: render_root,
    golden_master_path: @golden_master_path,
    causes_path: @causes_path
  )
  @committed_dir = Dir.mktmpdir("parity-table-committed-")
  table.write(@committed_dir)
  @generate_args = {
    population: harness_population,
    renderings_root: render_root,
    golden_master_path: @golden_master_path,
    causes_path: @causes_path
  }
end

When("the parity table is generated") do
  generate_parity_table
end

When("a regenerated cell differs") do
  json_path = File.join(@committed_dir, "parity_table.json")
  data = JSON.parse(File.read(json_path))
  cell_tampered = false
  data.fetch("measures").each do |row|
    row.fetch("cells").each_value do |cell|
      next unless cell["status"] == "determined"

      cell["numerator"] = cell.fetch("numerator", 0) + 1
      cell_tampered = true
      break
    end
    break if cell_tampered
  end
  parity_table_assert(cell_tampered, "expected a determined cell to tamper with")
  File.write(json_path, "#{JSON.pretty_generate(data)}\n")
  @check_error = nil
  begin
    ParityTableHarnessWorld::TABLE.check!(committed_dir: @committed_dir, **@generate_args)
  rescue ParityTableHarnessWorld::TABLE::Drift => error
    @check_error = error
  end
end

Then("it has one row per implemented measure and one column per platform") do
  parity_table_assert(@parity_table, "expected generation to succeed")
  hash = @parity_table.to_h
  parity_table_assert(hash.fetch("measures").size == ParityTableHarnessWorld::TABLE::MEASURES.size,
    "expected #{ParityTableHarnessWorld::TABLE::MEASURES.size} measure rows")
  parity_table_assert(hash.fetch("platforms") == ParityTableHarnessWorld::TABLE::PLATFORMS, "platform list mismatch")
  hash.fetch("measures").each do |row|
    parity_table_assert(row.key?("golden"), "measure row missing golden counts for #{row.fetch('measure')}")
    parity_table_assert(!row.key?("crs"), "measure row must not use crs key for #{row.fetch('measure')}")
    parity_table_assert(row.fetch("cells").keys.sort == ParityTableHarnessWorld::TABLE::PLATFORMS.sort,
      "cells missing a platform for #{row.fetch('measure')}")
    row.fetch("cells").each_value do |cell|
      next unless cell["status"] == "determined"

      cell.fetch("mismatches", []).each do |mismatch|
        parity_table_assert(mismatch.key?("golden"), "mismatch row missing golden flag")
        parity_table_assert(!mismatch.key?("crs"), "mismatch row must not use crs flag")
      end
    end
  end
end

Then("the build fails naming the measure, platform and parity id") do
  parity_table_assert(@generate_error, "expected parity table generation to fail")
  parity_table_assert(@generate_error.is_a?(ParityHarness::ParityTable::UnexplainedMismatch),
    "expected UnexplainedMismatch, got #{@generate_error.class}")
  message = @generate_error.message
  [ "Depression Screening 18+", "rpms", "RP009" ].each do |token|
    parity_table_assert(message.include?(token), "message missing #{token.inspect}: #{message}")
  end
end

Then("the {word} column reads {string}") do |platform, text|
  parity_table_assert(@parity_table, "expected generation to succeed")
  ParityTableHarnessWorld::TABLE::MEASURES.each do |measure|
    cell = @parity_table.cell(measure, platform)
    parity_table_assert(cell.fetch("status") == "not determined", "#{measure}/#{platform} should be not determined")
    expected = "no rendering for #{platform}"
    parity_table_assert(cell.fetch("reason").to_s.include?(expected),
      "expected reason to include #{expected.inspect} for #{measure}/#{platform}")
  end
  md = @parity_table.to_markdown
  parity_table_assert(md.include?(text), "markdown missing #{text.inspect}")
end

Then("the table is marked incomplete") do
  parity_table_assert(@parity_table, "expected generation to succeed")
  parity_table_assert(!@parity_table.complete?, "expected table to be incomplete")
  parity_table_assert(@parity_table.incomplete_reasons.any?, "expected incomplete reasons")
end

Then("the build fails") do
  parity_table_assert(@check_error, "expected parity:check style drift failure")
  parity_table_assert(@check_error.is_a?(ParityHarness::ParityTable::Drift),
    "expected Drift, got #{@check_error.class}")
end
