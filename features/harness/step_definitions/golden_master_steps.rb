# frozen_string_literal: true

# Steps for features/harness/golden_master.feature (rook#205).

require "date"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "../../parity/support/crs_report"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/golden_master_recorder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/seed_renderer"

module HarnessGoldenMasterWorld
  ROOT = File.expand_path("../../..", __dir__).freeze
  SEEDABLE_TEMPLATE = File.expand_path("../../../test/parity/fixtures/seedable_population.yml", __dir__).freeze
  RECORDER = ParityHarness::GoldenMasterRecorder
  REPORT = ParityHarness::CrsReport
  POP = ParityHarness::ParityPopulation
  SHIPPED_POPULATION = POP::DEFAULT_PATH
  TWIN_ENV_KEYS = ParityHarness::CrsTwin::REQUEST_VARIABLES

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def isolated_twin_env(extra = {})
    env = ENV.to_h
    TWIN_ENV_KEYS.each { |key| env.delete(key) }
    extra.each { |key, value| env[key] = value }
    env
  end

  def golden_period
    POP.load(SHIPPED_POPULATION).period
  end

  def golden_target_path(dir)
    RECORDER.path_for(golden_period, dir: dir)
  end
end
World(HarnessGoldenMasterWorld)

After("@harness") do
  @golden_saved_env&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  @golden_live_twin&.close
end

Given("no twin is configured") do
  @golden_rake_mode = true
  @golden_saved_env = HarnessGoldenMasterWorld::TWIN_ENV_KEYS.to_h { |key| [ key, ENV.delete(key) ] }
  @golden_dir = Dir.mktmpdir("rook-golden-harness-")
  path = golden_target_path(@golden_dir)
  @golden_file_path = path
  @golden_bytes_before = "pinned placeholder for no-twin scenario\n"
  File.write(path, @golden_bytes_before)
  @golden_entries_before = Dir.children(@golden_dir).sort
end

Given("the CRS report returns no patient list for one measure") do
  @golden_rake_mode = false
  @golden_missing_measure = HarnessGoldenMasterWorld::REPORT::MEASURES.last.name
  @golden_dir = Dir.mktmpdir("rook-golden-harness-")
  @golden_file_path = golden_target_path(@golden_dir)
  @golden_bytes_before = nil
  @golden_entries_before = Dir.children(@golden_dir).sort

  population_path = File.join(Dir.mktmpdir("rook-golden-population-"), "seedable.yml")
  FileUtils.cp(HarnessGoldenMasterWorld::SEEDABLE_TEMPLATE, population_path)

  twin = ClosableHarnessTwin.new
  @golden_live_twin = twin
  site_setup_seen = false
  seeder = HarnessGoldenSeeder.new
  report = HarnessGoldenReport.new(
    hrns: seeder.hrns,
    printed_name_by_hrn: seeder.printed_name_by_hrn,
    omit_measure: @golden_missing_measure
  )

  @golden_recorder = HarnessGoldenMasterWorld::RECORDER.new(
    population_path: population_path,
    out_dir: @golden_dir,
    twin_image: "example.test/rook-parity:offline",
    twin_source: -> { twin },
    site_setup: lambda do |opened|
      site_setup_seen = true
      harness_assert opened.equal?(twin), "site_setup must receive the opened twin"
    end,
    seeder_for: lambda do |_opened|
      harness_assert site_setup_seen, "site_setup must run before seeding"
      seeder
    end,
    report_for: ->(_opened) { report },
    bgp_build_for: ->(_opened) { "IHS CLINICAL REPORTING 26.0" }
  )
end

When("the golden master task runs") do
  if @golden_rake_mode
    output, status = Open3.capture2e(
      isolated_twin_env("GOLDEN_DIR" => @golden_dir),
      "bundle", "exec", "rake", "parity:record_golden"
    )
    @golden_rake_output = output
    @golden_rake_status = status
  else
    @golden_recorder_error = nil
    begin
      @golden_recorder.record
    rescue HarnessGoldenMasterWorld::RECORDER::Error => error
      @golden_recorder_error = error
    end
  end
end

Then(/^it exits non-zero with "(.*)"$/) do |message|
  if @golden_rake_mode
    harness_assert !@golden_rake_status.success?, "expected rake parity:record_golden to fail:\n#{@golden_rake_output}"
    lines = @golden_rake_output.each_line.map(&:chomp)
    harness_assert lines.include?(message),
      "expected stderr/stdout to include its own line #{message.inspect}:\n#{@golden_rake_output}"
  else
    harness_assert @golden_recorder_error, "expected GoldenMasterRecorder::Error, got success"
    harness_assert @golden_recorder_error.message.include?(message),
      "expected #{message.inspect} in #{@golden_recorder_error.message.inspect}"
  end
end

Then("it exits non-zero, naming that measure") do
  harness_assert @golden_recorder_error, "expected GoldenMasterRecorder::Error"
  harness_assert @golden_recorder_error.message.include?(@golden_missing_measure),
    "expected the error to name #{@golden_missing_measure.inspect}: #{@golden_recorder_error.message}"
end

Then("no golden master file is written or changed") do
  path = @golden_file_path
  if @golden_bytes_before
    harness_assert File.exist?(path), "expected the placeholder file to still exist at #{path}"
    harness_assert @golden_bytes_before == File.binread(path), "golden master file must be unchanged"
  else
    harness_assert !File.exist?(path), "golden master file must not be created at #{path}"
  end
  entries_after = Dir.children(@golden_dir).sort
  harness_assert @golden_entries_before == entries_after,
    "golden directory entries must be unchanged (before=#{@golden_entries_before.inspect}, after=#{entries_after.inspect})"
end

When("the golden master is recorded on the twin for a seedable population") do
  twin_image = ENV.fetch("ROOK_CRS_TWIN_IMAGE", "").strip
  if twin_image.empty?
    raise HarnessGoldenMasterWorld::RECORDER::Error,
      "#{HarnessGoldenMasterWorld::RECORDER::PREFIX}: ROOK_CRS_TWIN_IMAGE not set"
  end

  @golden_dir = Dir.mktmpdir("rook-golden-live-")
  population_path = File.join(@golden_dir, "population.yml")
  data = YAML.safe_load_file(HarnessGoldenMasterWorld::SEEDABLE_TEMPLATE, permitted_classes: [ Date ], aliases: false)
  suffix = Array.new(4) { ("A".."Z").to_a.sample }.join
  data.fetch("patients").each do |patient|
    family, given = patient.fetch("name").split(",", 2)
    patient["name"] = "#{family},#{given}#{suffix}"
  end
  # Twin has no hospital location for clinic stop 01 (recorder fails closed naming it); live CRS seeds use clinic 28.
  data.fetch("patients").each do |patient|
    patient.fetch("visits").each { |visit| visit["clinic"] = "28" }
  end
  File.write(population_path, YAML.dump(data))
  @golden_seeded_parity_ids = data.fetch("patients").map { |patient| patient.fetch("parity_id") }.sort

  @golden_written_path = HarnessGoldenMasterWorld::RECORDER.new(
    population_path: population_path,
    out_dir: @golden_dir,
    twin_image: twin_image
  ).record
  @golden_payload = JSON.parse(File.read(@golden_written_path))
end

Then("the file names a non-blank BGP build, the twin image and the population hash") do
  source = @golden_payload.fetch("source")
  bgp_build = source.fetch("bgp_build").to_s.strip
  harness_assert !bgp_build.empty?, "source.bgp_build must be non-blank"
  twin_image = source.fetch("twin_image").to_s.strip
  harness_assert !twin_image.empty?, "source.twin_image must be non-blank"
  sha = @golden_payload.dig("population", "sha256").to_s
  harness_assert sha.match?(/\Asha256:[0-9a-f]{64}\z/), "population.sha256 must be a sha256 digest"
end

Then("it has numerator, denominator and exclusion entries for every CRS report measure") do
  measures = @golden_payload.fetch("measures")
  HarnessGoldenMasterWorld::REPORT::MEASURES.each do |measure|
    entry = measures.fetch(measure.name)
    harness_assert entry.key?("numerator") && entry.fetch("numerator").is_a?(Hash),
      "#{measure.name} must carry a numerator hash"
    harness_assert entry.key?("denominator") && entry.fetch("denominator").is_a?(Array),
      "#{measure.name} must carry a denominator array"
    harness_assert entry.key?("exclusion") && entry.fetch("exclusion").is_a?(Hash),
      "#{measure.name} must carry an exclusion hash"
  end

  seeded = @golden_payload.fetch("seeded")
  harness_assert seeded == @golden_seeded_parity_ids,
    "seeded must list every parity id from the population copy " \
    "(expected #{@golden_seeded_parity_ids.inspect}, got #{seeded.inspect})"
  depression_denominator = @golden_payload.dig("measures", "Depression Screening", "denominator")
  harness_assert depression_denominator.include?("RP801"),
    "Depression Screening denominator must include RP801 (got #{depression_denominator.inspect})"
end

# Offline doubles used by the measure read-back scenario.
class ClosableHarnessTwin
  attr_reader :close_count

  def initialize
    @close_count = 0
  end

  def close
    @close_count += 1
  end
end

class HarnessGoldenSeeder
  attr_reader :hrns, :calls, :printed_name_by_hrn

  def initialize
    @calls = []
    @hrns = {}
    @printed_name_by_hrn = {}
    @next_dfn = 10_001
  end

  def seed_patient(**args)
    @calls << [ :seed_patient, args.dup ]
    dfn = (@next_dfn += 1)
    hrn = format("%06d", dfn)
    @hrns[dfn] = hrn
    @printed_name_by_hrn[hrn] = "#{ParityHarness::ParityPopulation::NAME_PREFIX}#{args.fetch(:id)}"[0, 23].strip
    dfn
  end

  def seed_visit(**args)
    @calls << [ :seed_visit, args.dup ]
    @next_dfn += 1
  end
end

class HarnessGoldenReport
  def initialize(hrns:, printed_name_by_hrn:, omit_measure:)
    @hrns = hrns
    @printed_name_by_hrn = printed_name_by_hrn
    @omit_measure = omit_measure
  end

  def hrn(dfn)
    @hrns.fetch(dfn)
  end

  def run(period:)
    HarnessGoldenMasterWorld::REPORT::MEASURES.each_with_object({}) do |measure, acc|
      next acc if measure.name == @omit_measure

      numerator = measure.lists.fetch(:numerator).values.to_h { |name| [ name, [] ] }
      exclusion = measure.lists.fetch(:exclusion)
      exclusion_lists = exclusion.empty? ? {} : exclusion.values.to_h { |name| [ name, [] ] }
      denominator = []
      if measure.name == "Depression Screening"
        first_hrn = @hrns.values.first
        denominator << first_hrn if first_hrn
      end
      acc[measure.name] = {
        "numerator" => numerator,
        "denominator" => denominator,
        "exclusion" => exclusion_lists,
        "patients" => patients_for_measure(measure, numerator, denominator, exclusion_lists)
      }
    end
  end

  def patients_for_measure(measure, numerator, denominator, exclusion)
    hrns = denominator.dup
    numerator.each_value { |values| hrns.concat(values) }
    exclusion.each_value { |values| hrns.concat(values) }
    code = measure.denominator_code
    hrns.uniq.to_h do |hrn|
      name = @printed_name_by_hrn.fetch(hrn)
      in_denom = denominator.include?(hrn)
      [ hrn, { "name" => name, "denominators" => in_denom ? [ code ] : [] } ]
    end
  end
end
