# frozen_string_literal: true

# Steps for features/harness/shipped_population_seeding.feature (rook#215 slice 2).

require "fileutils"
require "json"
require "yaml"
require_relative "../../parity/support/golden_master_recorder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/seed_renderer"

module ShippedPopulationSeedingRecording
  class << self
    attr_accessor :memo
  end
end

module ShippedPopulationSeedingWorld
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  RECORDER = ParityHarness::GoldenMasterRecorder
  SHIPPED_PATH = POP::DEFAULT_PATH
  RP018 = "RP018"
  RP020 = "RP020"
  CHARLIE = "ZZROOKPARITY CHARLIE"
  POOR_GLYCEMIC = "Poor Glycemic Control"
  MAPPED_MEASURES = [
    POOR_GLYCEMIC,
    "Controlling High Blood Pressure",
    "Depression Screening 18+"
  ].freeze

  def shipped_assert(condition, message)
    raise "shipped population seeding assertion failed: #{message}" unless condition
  end

  def shipped_assert_equal(expected, actual, label)
    shipped_assert(expected == actual, "#{label}: expected #{expected.inspect}, got #{actual.inspect}")
  end

  def shipped_measure_entry(measures, label)
    entry = measures[label]
    shipped_assert(entry, "recording measures missing #{label.inspect}")
    entry
  end

  def shipped_population_copy_with_suffix(dir)
    path = File.join(dir, "population.yml")
    data = YAML.safe_load_file(SHIPPED_PATH, permitted_classes: [ Date ], aliases: false)
    suffix = Array.new(4) { ("A".."Z").to_a.sample }.join
    data.fetch("patients").each do |patient|
      family, given = patient.fetch("name").split(",", 2)
      patient["name"] = "#{family},#{given}#{suffix}"
    end
    File.write(path, YAML.dump(data))
    path
  end

  def parity_community_from_calls(calls)
    calls.each_with_object({}) do |call, map|
      next unless call.fetch(:method) == :seed_patient

      map[call.fetch(:parity_id)] = call.fetch(:args).fetch(:community)
    end
  end

  def apply_shipped_recording_memo(memo)
    @shipped_recording_dir = memo.fetch(:recording_dir)
    @shipped_seeded_parity_ids = memo.fetch(:seeded_parity_ids)
    @shipped_parity_community = memo.fetch(:parity_community)
    @shipped_recorder_error = memo.fetch(:error)
    @shipped_written_path = memo.fetch(:written_path)
    @shipped_payload = memo.fetch(:payload)
  end

  def run_shipped_live_recording
    twin_image = ENV.fetch("ROOK_CRS_TWIN_IMAGE", "").strip
    shipped_assert !twin_image.empty?, "ROOK_CRS_TWIN_IMAGE must be set for a live replay"

    recording_dir = Dir.mktmpdir("rook-shipped-seeding-")
    population_path = shipped_population_copy_with_suffix(recording_dir)
    population = POP.load(population_path)
    calls = RENDERER.new(population).render
    seeded_parity_ids = calls.select { |c| c.fetch(:method) == :seed_patient }.map { |c| c.fetch(:parity_id) }
    parity_community = parity_community_from_calls(calls)

    recorder_error = nil
    written_path = nil
    payload = nil
    begin
      recorder = RECORDER.new(
        population_path: population_path,
        out_dir: recording_dir,
        twin_image: twin_image
      )
      written_path = recorder.record
      payload = JSON.parse(File.read(written_path))
    rescue RECORDER::Error => error
      recorder_error = error
    end

    {
      recording_dir: recording_dir,
      seeded_parity_ids: seeded_parity_ids,
      parity_community: parity_community,
      error: recorder_error,
      written_path: written_path,
      payload: payload
    }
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
  memo = ShippedPopulationSeedingRecording.memo
  unless memo
    memo = run_shipped_live_recording
    ShippedPopulationSeedingRecording.memo = memo
  end
  apply_shipped_recording_memo(memo)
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
    entry = shipped_measure_entry(measures, label)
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
  community = @shipped_parity_community&.fetch(ShippedPopulationSeedingWorld::RP020)
  ShippedPopulationSeedingWorld.shipped_assert_equal(ShippedPopulationSeedingWorld::CHARLIE, community, "RP020 seeded community")

  measures = @shipped_payload.fetch("measures")
  shipped_assert measures.any?, "recording must include at least one measure"

  poor_entry = shipped_measure_entry(measures, ShippedPopulationSeedingWorld::POOR_GLYCEMIC)
  poor_denom = poor_entry.fetch("denominator")
  shipped_assert poor_denom.is_a?(Array) && poor_denom.include?(ShippedPopulationSeedingWorld::RP018),
    "RP018 must appear in the #{ShippedPopulationSeedingWorld::POOR_GLYCEMIC} denominator"

  ShippedPopulationSeedingWorld::MAPPED_MEASURES.each do |label|
    entry = shipped_measure_entry(measures, label)
    denom = entry.fetch("denominator")
    shipped_assert !denom.include?(ShippedPopulationSeedingWorld::RP020),
      "RP020 must not appear in the #{label} denominator"
  end
end
