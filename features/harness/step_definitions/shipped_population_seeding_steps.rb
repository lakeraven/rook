# frozen_string_literal: true

# Steps for features/harness/shipped_population_seeding.feature (rook#215 slice 2).

require "fileutils"
require "json"
require "yaml"
require_relative "../../parity/support/golden_master_recorder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/seed_renderer"

module ShippedPopulationSeedingWorld
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  RECORDER = ParityHarness::GoldenMasterRecorder
  SHIPPED_PATH = POP::DEFAULT_PATH
  RP020 = "RP020"
  CHARLIE = "ZZROOKPARITY CHARLIE"
  MAPPED_MEASURES = [
    "Poor Glycemic Control",
    "Controlling High Blood Pressure",
    "Depression Screening 18+"
  ].freeze

  def shipped_assert(condition, message)
    raise "shipped population seeding assertion failed: #{message}" unless condition
  end

  def shipped_assert_equal(expected, actual, label)
    shipped_assert(expected == actual, "#{label}: expected #{expected.inspect}, got #{actual.inspect}")
  end

  def shipped_population_copy_with_suffix(dir)
    path = File.join(dir, "population.yml")
    data = YAML.safe_load_file(SHIPPED_PATH, permitted_classes: [ Date ], aliases: false)
    suffix = Array.new(4) { ("A".."Z").to_a.sample }.join
    data.fetch("patients").each do |patient|
      family, given = patient.fetch("name").split(",", 2)
      patient["name"] = "#{family},#{given}#{suffix}"
    end
    data.fetch("patients").each do |patient|
      patient.fetch("visits").each { |visit| visit["clinic"] = "28" }
    end
    File.write(path, YAML.dump(data))
    path
  end
  module_function :shipped_assert_equal
end
World(ShippedPopulationSeedingWorld)

When("the shipped parity population is rendered for seeding") do
  @shipped_population = ShippedPopulationSeedingWorld::POP.load(ShippedPopulationSeedingWorld::SHIPPED_PATH)
  @shipped_render_error = nil
  @shipped_render_calls = nil
  begin
    @shipped_render_calls = ShippedPopulationSeedingWorld::RENDERER.new(@shipped_population).render
  rescue ShippedPopulationSeedingWorld::RENDERER::UnseedableFact => error
    @shipped_render_error = error
  end
end

Then("the renderer refuses no facts") do
  shipped_assert @shipped_render_error.nil?,
    "expected no UnseedableFact, got #{@shipped_render_error&.message}"
  shipped_assert @shipped_render_calls&.any?, "expected seed calls"
end

When("the shipped population is rendered and replayed on a fresh twin") do
  twin_image = ENV.fetch("ROOK_CRS_TWIN_IMAGE", "").strip
  shipped_assert !twin_image.empty?, "ROOK_CRS_TWIN_IMAGE must be set for a live replay"

  @shipped_recording_dir = Dir.mktmpdir("rook-shipped-seeding-")
  population_path = shipped_population_copy_with_suffix(@shipped_recording_dir)
  population = ShippedPopulationSeedingWorld::POP.load(population_path)
  calls = ShippedPopulationSeedingWorld::RENDERER.new(population).render
  @shipped_seeded_parity_ids = calls.select { |c| c.fetch(:method) == :seed_patient }.map { |c| c.fetch(:parity_id) }

  @shipped_recorder_error = nil
  @shipped_written_path = nil
  @shipped_payload = nil
  begin
    recorder = ShippedPopulationSeedingWorld::RECORDER.new(
      population_path: population_path,
      out_dir: @shipped_recording_dir,
      twin_image: twin_image
    )
    @shipped_written_path = recorder.record
    @shipped_payload = JSON.parse(File.read(@shipped_written_path))
  rescue ShippedPopulationSeedingWorld::RECORDER::Error => error
    @shipped_recorder_error = error
  end
end

Then("no seed call is refused") do
  shipped_assert @shipped_recorder_error.nil?,
    "expected recording without error, got #{@shipped_recorder_error&.message}"
  shipped_assert @shipped_written_path, "expected a golden master recording path"
end

When("the CRS report runs on the seeded twin") do
  shipped_assert @shipped_payload, "CRS report step requires a completed recording payload"
end

Then("Poor Glycemic Control, Controlling High Blood Pressure and Depression Screening 18+ each have at least one parity patient in the denominator") do
  shipped_assert @shipped_recorder_error.nil?, @shipped_recorder_error&.message.to_s
  measures = @shipped_payload.fetch("measures")
  ShippedPopulationSeedingWorld::MAPPED_MEASURES.each do |label|
    entry = measures.fetch(label)
    denom = entry.fetch("denominator")
    shipped_assert denom.is_a?(Array) && denom.any?, "#{label} denominator must list at least one parity patient"
  end
end

Given("the population's patient in a community outside the GPRA taxonomy") do
  population = ShippedPopulationSeedingWorld::POP.load(ShippedPopulationSeedingWorld::SHIPPED_PATH)
  patient = population.patients.find { |p| p.parity_id == ShippedPopulationSeedingWorld::RP020 }
  shipped_assert patient, "shipped population must include RP020 in #{ShippedPopulationSeedingWorld::CHARLIE}"
  ShippedPopulationSeedingWorld.shipped_assert_equal(ShippedPopulationSeedingWorld::CHARLIE, patient.community, "RP020 community")
  shipped_assert !population.gpra_communities.include?(patient.community),
    "RP020 community must not be in the population GPRA taxonomy list"
end

Then("that patient is in no User Population denominator") do
  shipped_assert @shipped_recorder_error.nil?, @shipped_recorder_error&.message.to_s
  shipped_assert @shipped_seeded_parity_ids&.include?(ShippedPopulationSeedingWorld::RP020),
    "recording must include a seed_patient call for RP020"
  measures = @shipped_payload.fetch("measures")
  shipped_assert measures.any?, "recording must include at least one measure"
  ShippedPopulationSeedingWorld::MAPPED_MEASURES.each do |label|
    entry = measures.fetch(label)
    denom = entry.fetch("denominator")
    shipped_assert !denom.include?(ShippedPopulationSeedingWorld::RP020),
      "RP020 must not appear in the #{label} denominator"
  end
end