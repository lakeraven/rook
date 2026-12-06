# frozen_string_literal: true

# Steps for features/harness/seed_rendering.feature (rook#170).

require "date"
require "yaml"
require_relative "../../parity/support/fileman_seeder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/seed_renderer"

module SeedRenderingHarnessWorld
  SEEDABLE_FIXTURE = File.expand_path("../../../test/parity/fixtures/seedable_population.yml", __dir__).freeze
  SEEDER = ParityHarness::FilemanSeeder
  RENDERER = ParityHarness::SeedRenderer

  def seed_assert(condition, message)
    raise "seed rendering assertion failed: #{message}" unless condition
  end

  def seedable_document
    @seedable_document ||= YAML.safe_load_file(SEEDABLE_FIXTURE, permitted_classes: [ Date ], aliases: false)
  end

  def seed_population
    @seed_population ||= ParityHarness::ParityPopulation.load(SEEDABLE_FIXTURE)
  end

  def seed_calls
    @seed_calls
  end
end

World(SeedRenderingHarnessWorld)

Given("a population fact that no FilemanSeeder method writes") do
  data = Marshal.load(Marshal.dump(seedable_document))
  patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
  seed_assert(patient, "fixture must include RP801")
  patient["labs"] = [
    { "loinc" => "4548-4", "value" => 9.5, "unit" => "%", "resulted" => "2025-05-01T09:00:00Z" }
  ]
  @expected_unseedable_parity_id = patient.fetch("parity_id")
  @expected_unseedable_fact = "labs"
  @seed_population = ParityHarness::ParityPopulation.new(data)
  @seed_calls = nil
  @seed_render_error = nil
end

When("the parity population is rendered as RPMS seeds") do
  population = @seed_population || seed_population
  begin
    @seed_calls = SeedRenderingHarnessWorld::RENDERER.new(population).render
    @seed_render_error = nil
  rescue SeedRenderingHarnessWorld::RENDERER::UnseedableFact => error
    @seed_render_error = error
    @seed_calls = nil
  end
end

Then("every parity id has exactly one seed_patient call") do
  seed_assert(@seed_render_error.nil?, "render raised #{@seed_render_error.inspect}")
  calls = seed_calls
  seed_assert(calls.is_a?(Array) && calls.any?, "expected seed calls")
  population = @seed_population || seed_population
  allowed_ids = population.parity_ids
  by_id = calls.select { |call| call.fetch(:method) == :seed_patient }
    .group_by { |call| call.fetch(:parity_id) }
  by_id.each_key do |parity_id|
    seed_assert(allowed_ids.include?(parity_id),
      "seed_patient call names parity id #{parity_id.inspect} not in the population")
  end
  allowed_ids.each do |parity_id|
    patient_calls = by_id[parity_id]
    seed_assert(patient_calls&.size == 1,
      "expected exactly one seed_patient for #{parity_id}, got #{patient_calls&.size.inspect}")
  end
end

Then("every call names a public method of FilemanSeeder") do
  seed_assert(@seed_render_error.nil?, "render raised #{@seed_render_error.inspect}")
  seed_methods = SeedRenderingHarnessWorld::SEEDER.public_instance_methods(false)
    .select { |name| name.to_s.start_with?("seed_") }
  seed_calls.each do |call|
    method = call.fetch(:method)
    seed_assert(seed_methods.include?(method),
      "call #{call.fetch(:ref)} method #{method.inspect} is not a public seed_* method on FilemanSeeder")
  end
end

Then("rendering fails naming the fact and its parity id") do
  error = @seed_render_error
  seed_assert(error.is_a?(SeedRenderingHarnessWorld::RENDERER::UnseedableFact),
    "expected UnseedableFact, got #{error.inspect}")
  seed_assert(@seed_calls.nil?, "render must not return calls when a fact is unseedable")
  parity_id = @expected_unseedable_parity_id
  fact = @expected_unseedable_fact
  seed_assert(parity_id && fact, "Given step must set expected parity id and fact name")
  seed_assert(error.message.include?(parity_id), "message #{error.message.inspect} must name #{parity_id}")
  seed_assert(error.message.include?(fact), "message #{error.message.inspect} must name #{fact}")
  pairs = error.facts
  seed_assert(pairs.include?([ parity_id, fact ]),
    "error.facts #{pairs.inspect} must include [#{parity_id.inspect}, #{fact.inspect}]")
end
