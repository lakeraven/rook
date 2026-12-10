# frozen_string_literal: true

# Steps for features/harness/shipped_population_seeding.feature (rook#215 slice 2).

require "fileutils"
require "json"
require "yaml"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/golden_master_recorder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/seed_renderer"

module ShippedPopulationSeedingRecording
  class << self
    attr_reader :memo

    def memo=(value)
      @memo = value
      register_at_exit_cleanup!
    end

    def register_at_exit_cleanup!
      return if @at_exit_cleanup_registered

      @at_exit_cleanup_registered = true
      at_exit do
        dir = @memo&.fetch(:recording_dir, nil)
        FileUtils.rm_rf(dir) if dir && Dir.exist?(dir)
      end
    end
  end
end

module ShippedPopulationSeedingWorld
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  RECORDER = ParityHarness::GoldenMasterRecorder
  SHIPPED_PATH = POP::DEFAULT_PATH
  RP001 = "RP001"
  RP008 = "RP008"
  RP014 = "RP014"
  RP015 = "RP015"
  RP018 = "RP018"
  RP020 = "RP020"
  ALPHA = "ZZROOKPARITY ALPHA"
  CHARLIE = "ZZROOKPARITY CHARLIE"
  PATIENT_FILE = "2"
  IHS_PATIENT_FILE = "9000001"
  COMMUNITY_FILE = "9999999.05"
  POOR_GLYCEMIC_NUMERATOR_IN = [ RP001, RP018 ].freeze
  # RP008 (17856-6, 7.2) is outside the > 9 numerator whether or not CRS
  # recognises 17856-6; it pins membership, not the LOINC path. RP015 and
  # RP014 are the real controls for which test files the A1c result.
  POOR_GLYCEMIC_NUMERATOR_OUT = [ RP015, RP014, RP008 ].freeze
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
    suffixed_names = {}
    data.fetch("patients").each do |patient|
      family, given = patient.fetch("name").split(",", 2)
      patient["name"] = "#{family},#{given}#{suffix}"
      suffixed_names[patient.fetch("parity_id")] = patient["name"]
    end
    File.write(path, YAML.dump(data))
    [ path, suffixed_names ]
  end

  def shipped_exact_list_entry(file, name, parity_id)
    rows = RpmsRpc::DdrFileman.list_all(file: file, fields: "@;.01", part: name, xref: "B")
      .select { |entry| entry[:pieces].first == name }
    shipped_assert rows.size == 1,
      "#{parity_id}: expected exactly one ##{file} entry named #{name.inspect}, got #{rows.size}"
    rows.first
  end

  def shipped_gets_internal!(reply, field, parity_id)
    shipped_assert reply && !reply[:error], "#{parity_id}: IHS PATIENT field #{field} read failed"
    fields = reply.fetch(:fields)
    shipped_assert fields.key?(field), "#{parity_id}: IHS PATIENT reply missing field #{field}"
    internal = fields.fetch(field)[:internal]
    shipped_assert !internal.to_s.strip.empty?, "#{parity_id}: IHS PATIENT field #{field} is empty"
    internal.to_s
  end

  def shipped_verify_patient_community_on_twin!(twin, suffixed_name, parity_id, expected_community)
    twin.as_registration do
      patient = shipped_exact_list_entry(PATIENT_FILE, suffixed_name, parity_id)
      dfn = patient.fetch(:ien)
      reply = RpmsRpc::DdrFileman.gets_entry(
        file: IHS_PATIENT_FILE, iens: "#{dfn},", fields: "1117;1118", flags: "I"
      )
      name_1118 = shipped_gets_internal!(reply, "1118", parity_id)
      shipped_assert_equal(expected_community, name_1118, "#{parity_id} community name (1118)")
      ien_1117 = shipped_gets_internal!(reply, "1117", parity_id)
      community = shipped_exact_list_entry(COMMUNITY_FILE, expected_community, parity_id)
      shipped_assert_equal(community.fetch(:ien).to_s, ien_1117, "#{parity_id} community IEN (1117)")
    end
  end

  def run_shipped_twin_community_readback(suffixed_names)
    twin = nil
    twin = ParityHarness::CrsTwin.from_env
    shipped_verify_patient_community_on_twin!(twin, suffixed_names.fetch(RP020), RP020, CHARLIE)
    shipped_verify_patient_community_on_twin!(twin, suffixed_names.fetch(RP018), RP018, ALPHA)
    { error: nil }
  rescue StandardError => error
    { error: error }
  ensure
    twin&.close
  end

  def apply_shipped_recording_memo(memo)
    @shipped_recording_dir = memo.fetch(:recording_dir)
    @shipped_seeded_parity_ids = memo.fetch(:seeded_parity_ids)
    @shipped_suffixed_names = memo.fetch(:suffixed_names)
    @shipped_twin_community_readback = memo.fetch(:twin_community_readback)
    @shipped_recorder_error = memo.fetch(:error)
    @shipped_written_path = memo.fetch(:written_path)
    @shipped_payload = memo.fetch(:payload)
  end

  def run_shipped_live_recording
    twin_image = ENV.fetch("ROOK_CRS_TWIN_IMAGE", "").strip
    shipped_assert !twin_image.empty?, "ROOK_CRS_TWIN_IMAGE must be set for a live replay"

    recording_dir = Dir.mktmpdir("rook-shipped-seeding-")
    population_path, suffixed_names = shipped_population_copy_with_suffix(recording_dir)
    population = POP.load(population_path)
    calls = RENDERER.new(population).render
    seeded_parity_ids = calls.select { |c| c.fetch(:method) == :seed_patient }.map { |c| c.fetch(:parity_id) }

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
    twin_community_readback = run_shipped_twin_community_readback(suffixed_names)

    {
      recording_dir: recording_dir,
      seeded_parity_ids: seeded_parity_ids,
      suffixed_names: suffixed_names,
      twin_community_readback: twin_community_readback,
      error: recorder_error,
      written_path: written_path,
      payload: payload
    }
  end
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
  poor_entry = shipped_measure_entry(measures, ShippedPopulationSeedingWorld::POOR_GLYCEMIC)
  poor_denom = poor_entry.fetch("denominator")
  shipped_assert poor_denom.is_a?(Array),
    "#{ShippedPopulationSeedingWorld::POOR_GLYCEMIC} denominator must be a parity patient list"
  (
    ShippedPopulationSeedingWorld::POOR_GLYCEMIC_NUMERATOR_IN +
    ShippedPopulationSeedingWorld::POOR_GLYCEMIC_NUMERATOR_OUT
  ).each do |parity_id|
    shipped_assert poor_denom.include?(parity_id),
      "#{parity_id} must appear in the #{ShippedPopulationSeedingWorld::POOR_GLYCEMIC} denominator"
  end
  numer = poor_entry.fetch("numerator")
  shipped_assert numer.is_a?(Array), "#{ShippedPopulationSeedingWorld::POOR_GLYCEMIC} numerator must be a parity patient list"
  ShippedPopulationSeedingWorld::POOR_GLYCEMIC_NUMERATOR_IN.each do |parity_id|
    shipped_assert numer.include?(parity_id),
      "#{parity_id} must appear in the #{ShippedPopulationSeedingWorld::POOR_GLYCEMIC} numerator"
  end
  ShippedPopulationSeedingWorld::POOR_GLYCEMIC_NUMERATOR_OUT.each do |parity_id|
    shipped_assert !numer.include?(parity_id),
      "#{parity_id} must not appear in the #{ShippedPopulationSeedingWorld::POOR_GLYCEMIC} numerator"
  end
end

Given("the population's patient in a community outside the GPRA taxonomy") do
  population = ShippedPopulationSeedingWorld::POP.load(ShippedPopulationSeedingWorld::SHIPPED_PATH)
  patient = population.patients.find { |p| p.parity_id == ShippedPopulationSeedingWorld::RP020 }
  shipped_assert patient, "shipped population must include RP020 in #{ShippedPopulationSeedingWorld::CHARLIE}"
  shipped_assert_equal(ShippedPopulationSeedingWorld::CHARLIE, patient.community, "RP020 community")
  shipped_assert !population.gpra_communities.include?(patient.community),
    "RP020 community must not be in the population GPRA taxonomy list"
end

Then("that patient is in no User Population denominator") do
  shipped_assert @shipped_recorder_error.nil?, @shipped_recorder_error&.message.to_s
  shipped_assert @shipped_seeded_parity_ids&.include?(ShippedPopulationSeedingWorld::RP020),
    "recording must include a seed_patient call for RP020"
  readback = @shipped_twin_community_readback
  shipped_assert readback.fetch(:error).nil?, readback.fetch(:error)&.message.to_s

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
