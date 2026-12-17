# frozen_string_literal: true

# Steps for features/harness/seed_rendering.feature (rook#170).

require "date"
require "yaml"
require_relative "../../../test/parity/support/rpc_fake_twin"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/fileman_seeder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/seed_renderer"

module SeedRenderingHarnessWorld
  SEEDABLE_FIXTURE = File.expand_path("../../../test/parity/fixtures/seedable_population.yml", __dir__).freeze
  SNOMED_SEEDABLE_FIXTURE = File.expand_path("../../../test/parity/fixtures/snomed_seedable_population.yml", __dir__).freeze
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

  def seed_population_stub(patients, gpra_communities)
    stub = Object.new
    stub.define_singleton_method(:patients) { patients }
    stub.define_singleton_method(:gpra_communities) { gpra_communities }
    stub
  end

  def seed_assert_equal(expected, actual, label)
    seed_assert(expected == actual, "#{label}: expected #{expected.inspect}, got #{actual.inspect}")
  end

  def seed_assert_match(pattern, value, message)
    seed_assert(value.to_s.match?(pattern), "#{message}: #{value.inspect} does not match #{pattern.inspect}")
  end

  def seed_live_twin
    @seed_live_twin ||= ParityHarness::CrsTwin.from_env
  end
end

World(SeedRenderingHarnessWorld)

After("@harness") { @seed_live_twin&.close }

Given("a population fact that no FilemanSeeder method writes") do
  data = Marshal.load(Marshal.dump(seedable_document))
  patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
  seed_assert(patient, "fixture must include RP801")
  patient["labs"] = [
    {
      "loinc" => "99999-9", "value" => 7.2, "unit" => "%",
      "resulted" => "2025-03-01T09:00:00Z", "visit" => "v1"
    }
  ]
  @expected_unseedable_parity_id = patient.fetch("parity_id")
  @expected_unseedable_fact = "labs"
  @seed_population = ParityHarness::ParityPopulation.new(data)
  @seed_calls = nil
  @seed_render_error = nil
end

When("the SNOMED seedable population is rendered as RPMS seeds") do
  @seed_population = ParityHarness::ParityPopulation.load(SeedRenderingHarnessWorld::SNOMED_SEEDABLE_FIXTURE)
  begin
    @seed_calls = SeedRenderingHarnessWorld::RENDERER.new(@seed_population).render
    @seed_render_error = nil
  rescue SeedRenderingHarnessWorld::RENDERER::UnseedableFact => error
    @seed_render_error = error
    @seed_calls = nil
  rescue ArgumentError => error
    @seed_render_error = error
    @seed_calls = nil
  end
end

Then("every seed_problem call precedes every seed_pov call for each patient") do
  seed_assert(@seed_render_error.nil?, "render raised #{@seed_render_error.inspect}")
  calls = seed_calls
  seed_assert(calls.is_a?(Array), "expected seed calls")
  population = @seed_population
  calls.map { |c| c.fetch(:parity_id) }.uniq.each do |pid|
    problem_ix = calls.each_with_index.filter_map { |c, i| i if c.fetch(:parity_id) == pid && c.fetch(:method) == :seed_problem }
    pov_ix = calls.each_with_index.filter_map { |c, i| i if c.fetch(:parity_id) == pid && c.fetch(:method) == :seed_pov }
    patient = population&.patients&.find { |p| p.parity_id == pid }
    if patient && patient.problems.any? && patient.povs.any?
      seed_assert(problem_ix.any?, "for #{pid} expected at least one seed_problem call before ordering check")
      seed_assert(pov_ix.any?, "for #{pid} expected at least one seed_pov call before ordering check")
    else
      next if problem_ix.empty? || pov_ix.empty?
    end

    seed_assert(problem_ix.max < pov_ix.min,
      "for #{pid} seed_problem indices #{problem_ix.inspect} must all precede seed_pov #{pov_ix.inspect}")
  end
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

# Shared with features/harness/seed_measurements.feature (rook#190): one
# definition sets both scenarios' variables. An ArgumentError is not an
# UnseedableFact and fails the step.
When("the shipped parity population is rendered as RPMS seeds") do
  @seed_population = ParityHarness::ParityPopulation.load(ParityHarness::ParityPopulation::DEFAULT_PATH)
  @expected_render_error_class = SeedRenderingHarnessWorld::RENDERER::UnseedableFact
  @seed_calls = nil
  @seed_render_error = nil
  begin
    @seed_calls = SeedRenderingHarnessWorld::RENDERER.new(@seed_population).render
  rescue SeedRenderingHarnessWorld::RENDERER::UnseedableFact => error
    @seed_render_error = error
  end
  @ms_render_calls = @seed_calls
  @ms_render_error = @seed_render_error
end

Then("no UnseedableFact names a pov or problem for the shipped population") do
  error = @seed_render_error
  if error.nil?
    seed_assert(@seed_calls.is_a?(Array), "expected render to return calls")
  else
    seed_assert(error.is_a?(SeedRenderingHarnessWorld::RENDERER::UnseedableFact),
      "expected UnseedableFact, got #{error.inspect}")
    clinical = error.facts.select { |_, name| %w[povs problems].include?(name) }
    seed_assert clinical.empty?,
      "expected no pov or problem refusals on the shipped population, got #{clinical.inspect}"
  end
end

Then("no UnseedableFact names labs for the shipped population") do
  error = @seed_render_error
  if error.nil?
    seed_assert(@seed_calls.is_a?(Array), "expected render to return calls")
    lab_calls = @seed_calls.select { |call| call.fetch(:method) == :seed_lab }
    shipped = ParityHarness::ParityPopulation.load(ParityHarness::ParityPopulation::DEFAULT_PATH)
    expected = shipped.patients.sum { |patient| Array(patient.labs).size }
    seed_assert_equal expected, lab_calls.size, "one seed_lab per shipped lab"
  else
    seed_assert(error.is_a?(SeedRenderingHarnessWorld::RENDERER::UnseedableFact),
      "expected UnseedableFact, got #{error.inspect}")
    lab_facts = error.facts.select { |_, name| name == "labs" }
    seed_assert lab_facts.empty?, "expected no lab refusals, got #{lab_facts.inspect}"
  end
end

Given("a parity population with one seedable lab on visit v1") do
  data = Marshal.load(Marshal.dump(seedable_document))
  patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
  seed_assert(patient, "fixture must include RP801")
  patient["visits"] = [
    { "key" => "v1", "date" => Date.new(2025, 5, 1), "service_category" => "A", "clinic" => "28" }
  ]
  patient["labs"] = [
    {
      "loinc" => "4548-4", "value" => 9.5, "unit" => "%",
      "resulted" => "2025-05-01T09:00:00Z", "visit" => "v1"
    }
  ]
  @expected_lab_visit_ref = "RP801/v1"
  @seed_population = ParityHarness::ParityPopulation.new(data)
  @seed_calls = nil
  @seed_render_error = nil
end

Then("the seed_lab call visit_ien ref is that lab's visit") do
  seed_assert(@seed_render_error.nil?, "render raised #{@seed_render_error.inspect}")
  calls = seed_calls
  lab_call = calls.find { |call| call.fetch(:method) == :seed_lab }
  seed_assert(lab_call, "expected a seed_lab call among #{calls.map { |c| c.fetch(:ref) }.inspect}")
  seed_assert_equal({ ref: @expected_lab_visit_ref }, lab_call.fetch(:args).fetch(:visit_ien), "seed_lab visit_ien")
end

Given("a problem whose status is absent in the population") do
  @seed_problem_status = nil
  @seed_problem_parity_id = "RP189"
  visit = { "key" => "v1", "date" => Date.new(2025, 3, 1), "service_category" => "A", "clinic" => "01" }
  problem = {
    "code" => "E11.9",
    "status" => nil,
    "entered" => Date.new(2018, 6, 15),
    "snomed_ct" => "44054006"
  }
  fields = {
    parity_id: @seed_problem_parity_id,
    name: "ZZROOKPARITY,SEED",
    sex: "F",
    dob: Date.new(1975, 7, 1),
    beneficiary: "01",
    community: "ZZROOKPARITY ALPHA",
    cohorts: [ "baseline" ],
    visits: [ visit ],
    povs: nil,
    problems: [ problem ],
    labs: nil,
    vitals: nil,
    deceased: nil
  }
  # Other members (dentals and exams, rook#150) are absent: empty lists.
  (ParityHarness::ParityPopulation::Patient.members - fields.keys).each { |member| fields[member] = [] }
  patient = ParityHarness::ParityPopulation::Patient.new(**fields)
  @seed_population = seed_population_stub([ patient ], [ "ZZROOKPARITY ALPHA" ])
  @seed_calls = nil
  @seed_render_error = nil
end

Given(/^a problem with status "(.*)"$/) do |status|
  @seed_problem_status = status
  @seed_problem_parity_id = "RP188"
  visit = { "key" => "v1", "date" => Date.new(2025, 3, 1), "service_category" => "A", "clinic" => "01" }
  problem = {
    "code" => "E11.9",
    "status" => status,
    "entered" => Date.new(2018, 6, 15),
    "snomed_ct" => "44054006"
  }
  fields = {
    parity_id: @seed_problem_parity_id,
    name: "ZZROOKPARITY,SEED",
    sex: "F",
    dob: Date.new(1975, 7, 1),
    beneficiary: "01",
    community: "ZZROOKPARITY ALPHA",
    cohorts: [ "baseline" ],
    visits: [ visit ],
    povs: nil,
    problems: [ problem ],
    labs: nil,
    vitals: nil,
    deceased: nil
  }
  # Other members (dentals and exams, rook#150) are absent: empty lists.
  (ParityHarness::ParityPopulation::Patient.members - fields.keys).each { |member| fields[member] = [] }
  patient = ParityHarness::ParityPopulation::Patient.new(**fields)
  @seed_population = seed_population_stub([ patient ], [ "ZZROOKPARITY ALPHA" ])
  @seed_calls = nil
  @seed_render_error = nil
end

When("it is rendered as a seed call") do
  population = @seed_population
  seed_assert(population, "Given step must set @seed_population")
  begin
    calls = SeedRenderingHarnessWorld::RENDERER.new(population).render
    @seed_render_error = nil
    @seed_problem_call = calls.find { |call| call.fetch(:method) == :seed_problem }
    @seed_calls = calls
  rescue SeedRenderingHarnessWorld::RENDERER::UnseedableFact => error
    @seed_render_error = error
    @seed_calls = nil
    @seed_problem_call = nil
  rescue ArgumentError => error
    @seed_render_error = error
    @seed_calls = nil
    @seed_problem_call = nil
  end
end

Then(/^the call files status "(.*)"$/) do |status|
  seed_assert(@seed_render_error.nil?, "render raised #{@seed_render_error.inspect}")
  call = @seed_problem_call
  seed_assert(call, "expected a seed_problem call among #{@seed_calls&.map { |c| c.fetch(:ref) }.inspect}")
  seed_assert_equal status, call.fetch(:args).fetch(:status).to_s, "seed_problem status"
end

Then("rendering fails naming the patient and status nil") do
  error = @seed_render_error
  seed_assert(error.is_a?(ArgumentError), "expected ArgumentError, got #{error.inspect}")
  seed_assert(@seed_problem_parity_id, "Given step must set parity id")
  seed_assert(error.message.include?(@seed_problem_parity_id),
    "message #{error.message.inspect} must name #{@seed_problem_parity_id}")
  seed_assert(error.message.include?("status nil"),
    "message #{error.message.inspect} must include status nil")
end

Then("rendering fails naming the patient and the status") do
  error = @seed_render_error
  seed_assert(error.is_a?(ArgumentError), "expected ArgumentError, got #{error.inspect}")
  seed_assert(@seed_problem_parity_id, "Given step must set parity id")
  status = @seed_problem_status
  seed_assert(status, "Given step must set problem status")
  seed_assert(error.message.include?(@seed_problem_parity_id),
    "message #{error.message.inspect} must name #{@seed_problem_parity_id}")
  seed_assert(error.message.include?(status),
    "message #{error.message.inspect} must name status #{status.inspect}")
end

When(/^a problem is seeded with entered (.*)$/) do |iso_date|
  @seeded_entered = Date.iso8601(iso_date)
  @live_seeder = ParityHarness::FilemanSeeder.new(seed_live_twin)
  letters = ("A".."Z").to_a
  id = "ENT" + 5.times.map { letters.sample }.join
  @seeded_dfn = @live_seeder.seed_patient(id: id, sex: "F", dob: Date.new(1975, 7, 1))
  visit = @live_seeder.seed_visit(dfn: @seeded_dfn, date: Date.new(2025, 6, 10), clinic: "28")
  @seeded_problem_ien = @live_seeder.seed_problem(
    dfn: @seeded_dfn,
    icd_code: "E11.9",
    snomed_ct: "44054006",
    status: "Chronic",
    entered: @seeded_entered
  )
end

Then(/^the twin's problem reads back date entered (.*)$/) do |iso_date|
  expected = Date.iso8601(iso_date)
  seed_assert_equal expected, @seeded_entered, "When step must have seeded #{iso_date}"
  read = seed_live_twin.as_provider do
    RpmsRpc::DdrFileman.gets_entry(file: "9000011", iens: "#{@seeded_problem_ien},", fields: ".08", flags: "I")
  end
  seed_assert(!read[:error], "PROBLEM #{@seeded_problem_ien} .08 must be readable: #{read.inspect}")
  internal = read.dig(:fields, ".08", :internal).to_s
  seed_assert_match(/\A\d{7}/, internal, "expected FileMan internal date, got #{internal.inspect}")
  value = internal[/\A\d{7}/].to_i
  actual = Date.new((value / 10_000) + 1700, (value / 100) % 100, value % 100)
  seed_assert_equal expected, actual, "date entered read back through DDR GETS"
end
