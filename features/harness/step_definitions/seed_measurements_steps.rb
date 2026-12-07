# frozen_string_literal: true

# Steps for features/harness/seed_measurements.feature (rook#190).

require "date"
require "yaml"
require_relative "../../../test/parity/support/rpc_fake_twin"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/fileman_seeder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/seed_renderer"

module SeedMeasurementsHarnessWorld
  SHIPPED_PATH = ParityHarness::ParityPopulation::DEFAULT_PATH
  SEEDER = ParityHarness::FilemanSeeder
  RENDERER = ParityHarness::SeedRenderer

  def ms_assert(condition, message)
    raise "seed measurements assertion failed: #{message}" unless condition
  end

  def ms_assert_equal(expected, actual, message = nil)
    return if expected == actual

    detail = message || "expected #{expected.inspect}, got #{actual.inspect}"
    raise "seed measurements assertion failed: #{detail}"
  end

  def ms_twin = (@ms_twin ||= ParityHarness::RpcDoubles::FakeTwin.new)
  def ms_seeder = (@ms_seeder ||= SEEDER.new(ms_twin))
  def ms_stubbed(answers = {}, &) = ParityHarness::RpcDoubles.with_rpc_stubs(ms_twin, answers, &)
  def ms_live_twin = (@ms_live_twin ||= ParityHarness::CrsTwin.from_env)
  def ms_live_seeder = (@ms_live_seeder ||= SEEDER.new(ms_live_twin))

  def ms_unique_id
    "MSR#{Time.now.strftime('%H%M%S')}#{rand(100)}"
  end

  def ms_seedable_shipped_document
    data = YAML.safe_load_file(SHIPPED_PATH, permitted_classes: [ Date ], aliases: false)
    twin_communities = ParityHarness::CommunityTaxonomySetup::COMMUNITIES
    data.fetch("communities").each do |community|
      community["gpra_taxonomy"] = twin_communities.include?(community.fetch("name"))
    end
    data.fetch("patients").each do |patient|
      patient["povs"] = []
      patient["problems"] = []
      patient["labs"] = []
      patient.delete("deceased")
    end
    data
  end

  def ms_rendered_vital_value(vital)
    case vital.fetch("type")
    when "BP"
      "#{vital.fetch("systolic")}/#{vital.fetch("diastolic")}"
    when "PHQ9", "PHQ2"
      vital.fetch("score")
    else
      raise "unexpected vital type #{vital.fetch("type").inspect}"
    end
  end
end
World(SeedMeasurementsHarnessWorld)

# -- Live: BP round trip -------------------------------------------------------

When('a BP of {int}\/{int} is seeded on a visit') do |systolic, diastolic|
  ParityHarness::RpcDoubles.rpms_rpc!
  bp_value = "#{systolic}/#{diastolic}"
  @measurement_dfn = ms_live_seeder.seed_patient(
    id: ms_unique_id, sex: "F", dob: Date.new(1975, 7, 1)
  )
  @measurement_visit = ms_live_seeder.seed_visit(
    dfn: @measurement_dfn, date: Date.new(2025, 6, 1), clinic: "28"
  )
  @measurement_ien = ms_live_seeder.seed_measurement(
    visit_ien: @measurement_visit, dfn: @measurement_dfn, type: "BP", value: bp_value
  )
end

Then("the visit's V MEASUREMENT reads back BP {string}") do |expected_value|
  rows = ms_live_twin.as_provider { RpmsRpc::Measurement.for_visit(@measurement_visit) }
  ms_assert rows.is_a?(Array), "expected measurement rows, got #{rows.inspect}"
  bp_row = rows.find { |r| r[:type].to_s == "BP" && r[:value].to_s == expected_value }
  ms_assert bp_row, "no BP #{expected_value} on visit #{@measurement_visit}: #{rows.inspect}"
  ms_assert @measurement_ien.to_i == bp_row[:measurement_ien].to_i,
            "independent read must return the seeded measurement ien"
end

# -- Offline: unknown type -----------------------------------------------------

When("a measurement of type {string} is seeded") do |type|
  @ms_seed_error = nil
  @ms_rejected_type = type
  @ms_calls_before_rejection = nil
  ms_stubbed do
    dfn = ms_seeder.seed_patient(id: "MSR1", sex: "F", dob: Date.new(1975, 7, 1))
    visit = ms_seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "01")
    @ms_calls_before_rejection = ms_twin.calls.size
    begin
      ms_seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: type, value: "128/78")
    rescue ParityHarness::FilemanSeeder::SeedRejected => e
      @ms_seed_error = e
    end
  end
end

Then("seeding raises naming the type") do
  ms_assert @ms_seed_error.is_a?(ParityHarness::FilemanSeeder::SeedRejected),
            "expected SeedRejected, got #{@ms_seed_error.inspect}"
  ms_assert @ms_seed_error.message.include?(@ms_rejected_type), "message must name #{@ms_rejected_type.inspect}"
end

Then("nothing is sent to the twin") do
  ms_assert @ms_calls_before_rejection.is_a?(Integer),
            "seed step must record call count before the refused measurement"
  new_calls = ms_twin.calls.size - @ms_calls_before_rejection
  ms_assert_equal 0, new_calls,
                  "the refused measurement must send nothing after patient and visit were seeded"
end

# -- Population vitals rendering -----------------------------------------------

When("the shipped parity population is rendered as RPMS seeds") do
  population = ParityHarness::ParityPopulation.load(SeedMeasurementsHarnessWorld::SHIPPED_PATH)
  @ms_render_calls = nil
  @ms_render_error = nil
  begin
    @ms_render_calls = ParityHarness::SeedRenderer.new(population).render
  rescue ParityHarness::SeedRenderer::UnseedableFact => e
    @ms_render_error = e
  end
end

Then("no UnseedableFact names vitals") do
  shipped = ParityHarness::ParityPopulation.load(SeedMeasurementsHarnessWorld::SHIPPED_PATH)
  expected_vitals = shipped.patients.sum { |p| Array(p.vitals).size }
  ms_assert expected_vitals.positive?, "shipped population must carry vitals for this assertion"
  parity_ids_with_vitals = shipped.patients.select { |p| Array(p.vitals).any? }.map(&:parity_id)

  if @ms_render_error
    ms_assert @ms_render_error.is_a?(ParityHarness::SeedRenderer::UnseedableFact),
              "expected render or UnseedableFact, got #{@ms_render_error.inspect}"
    vital_fact_ids = @ms_render_error.facts.select { |(_id, fact)| fact == "vitals" }.map(&:first)
    ms_assert vital_fact_ids.empty?,
              "UnseedableFact must not name vitals; parity ids carrying vitals " \
              "#{parity_ids_with_vitals.inspect} must be absent from facts as vitals, " \
              "got vitals pairs for #{vital_fact_ids.inspect}: #{@ms_render_error.facts.inspect}"
  else
    ms_assert @ms_render_calls.is_a?(Array), "expected render to return calls"
    measurement_calls = @ms_render_calls.select { |c| c.fetch(:method) == :seed_measurement }
    ms_assert_equal expected_vitals, measurement_calls.size,
                   "expected one seed_measurement per population vital"
  end

  seedable = ParityHarness::ParityPopulation.new(ms_seedable_shipped_document)
  seedable_calls = ParityHarness::SeedRenderer.new(seedable).render
  seedable_measurements = seedable_calls.select { |c| c.fetch(:method) == :seed_measurement }
  ms_assert_equal expected_vitals, seedable_measurements.size,
                  "seedable shipped population must render one seed_measurement per shipped vital"

  shipped.patients.each do |patient|
    Array(patient.vitals).each_with_index do |vital, index|
      ref = "#{patient.parity_id}/vitals/#{index + 1}"
      call = seedable_measurements.find { |row| row.fetch(:ref) == ref }
      ms_assert call, "missing seed_measurement call #{ref}"
      args = call.fetch(:args)
      ms_assert_equal({ ref: patient.parity_id }, args.fetch(:dfn))
      ms_assert_equal({ ref: "#{patient.parity_id}/#{vital.fetch("visit")}" }, args.fetch(:visit_ien))
      ms_assert_equal vital.fetch("type"), args.fetch(:type)
      ms_assert_equal ms_rendered_vital_value(vital), args.fetch(:value)
    end
  end

  expected_refs = shipped.patients.flat_map { |patient|
    Array(patient.vitals).each_with_index.map { |_vital, index|
      "#{patient.parity_id}/vitals/#{index + 1}"
    }
  }
  ms_assert_equal expected_refs.sort, seedable_measurements.map { |call| call.fetch(:ref) }.sort,
                  "seedable render must contain only the shipped vital measurement refs"
end
