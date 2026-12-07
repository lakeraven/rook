# frozen_string_literal: true

# Steps for features/harness/seed_death.feature (rook#191).

require "date"
require "yaml"
require_relative "../../../test/parity/support/rpc_fake_twin"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/fileman_seeder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/community_taxonomy_setup"
require_relative "../../parity/support/seed_renderer"

module Rook191SeedDeathHarnessWorld
  SHIPPED_PATH = ParityHarness::ParityPopulation::DEFAULT_PATH
  SEEDER = ParityHarness::FilemanSeeder
  RENDERER = ParityHarness::SeedRenderer

  def sd191_assert(condition, message)
    raise "seed death assertion failed: #{message}" unless condition
  end

  def sd191_assert_equal(expected, actual, message = nil)
    return if expected == actual

    detail = message || "expected #{expected.inspect}, got #{actual.inspect}"
    raise "seed death assertion failed: #{detail}"
  end

  def sd191_live_twin = (@sd191_live_twin ||= ParityHarness::CrsTwin.from_env)
  def sd191_live_seeder = (@sd191_live_seeder ||= SEEDER.new(sd191_live_twin))

  def sd191_unique_id
    "SDD#{Time.now.strftime('%H%M%S')}#{rand(100)}"
  end

  def sd191_seedable_shipped_document
    data = YAML.safe_load_file(SHIPPED_PATH, permitted_classes: [ Date ], aliases: false)
    twin_communities = ParityHarness::CommunityTaxonomySetup::COMMUNITIES
    data.fetch("communities").each do |community|
      community["gpra_taxonomy"] = twin_communities.include?(community.fetch("name"))
    end
    data.fetch("patients").each do |patient|
      patient["povs"] = []
      patient["problems"] = []
      patient["labs"] = []
    end
    data
  end
end
World(Rook191SeedDeathHarnessWorld)

When(/^a death on (\d{4}-\d{2}-\d{2}) is seeded for a patient$/) do |iso|
  ParityHarness::RpcDoubles.rpms_rpc!
  @sd191_death_date = Date.parse(iso)
  @sd191_dfn = sd191_live_seeder.seed_patient(
    id: sd191_unique_id, sex: "F", dob: Date.new(1975, 7, 1)
  )
  sd191_live_seeder.seed_death(dfn: @sd191_dfn, date: @sd191_death_date)
end

Then(/^the patient reads back date of death (\d{4}-\d{2}-\d{2})$/) do |iso|
  expected = Date.parse(iso)
  sd191_assert_equal expected, @sd191_death_date, "scenario death date"
  read = sd191_live_twin.as_registration { RpmsRpc::DgPatientSelect.date_of_death(@sd191_dfn) }
  sd191_assert_equal expected, read, "independent DgPatientSelect.date_of_death read-back"
end

Then("no UnseedableFact names deceased") do
  shipped = ParityHarness::ParityPopulation.load(Rook191SeedDeathHarnessWorld::SHIPPED_PATH)
  deceased_patients = shipped.patients.select { |p| !p.deceased.nil? }
  sd191_assert deceased_patients.any?, "shipped population must carry at least one deceased patient"

  if @ms_render_error
    sd191_assert @ms_render_error.is_a?(ParityHarness::SeedRenderer::UnseedableFact),
                 "expected render or UnseedableFact, got #{@ms_render_error.inspect}"
    deceased_pairs = @ms_render_error.facts.select { |(_id, fact)| fact == "deceased" }
    sd191_assert deceased_pairs.empty?,
                 "UnseedableFact must not name deceased; got #{deceased_pairs.inspect}"
  else
    sd191_assert @ms_render_calls.is_a?(Array), "expected render to return calls"
    death_calls = @ms_render_calls.select { |c| c.fetch(:method) == :seed_death }
    sd191_assert_equal deceased_patients.size, death_calls.size,
                       "expected one seed_death per deceased patient in shipped population"
  end

  seedable = ParityHarness::ParityPopulation.new(sd191_seedable_shipped_document)
  seedable_calls = ParityHarness::SeedRenderer.new(seedable).render
  seedable_deaths = seedable_calls.select { |c| c.fetch(:method) == :seed_death }
  sd191_assert_equal deceased_patients.size, seedable_deaths.size,
                     "seedable shipped population must render one seed_death per deceased patient"

  deceased_ids = deceased_patients.map(&:parity_id)
  deceased_ids.each do |parity_id|
    patient = deceased_patients.find { |p| p.parity_id == parity_id }
    call = seedable_deaths.find { |row| row.fetch(:ref) == "#{parity_id}/deceased" }
    sd191_assert call, "missing seed_death call #{parity_id}/deceased"
    args = call.fetch(:args)
    sd191_assert_equal({ ref: parity_id }, args.fetch(:dfn))
    sd191_assert_equal patient.deceased, args.fetch(:date)
  end

  unexpected = seedable_deaths.reject { |call| deceased_ids.include?(call.fetch(:parity_id)) }
  sd191_assert unexpected.empty?, "seed_death must not appear for patients without deceased dates"
end
