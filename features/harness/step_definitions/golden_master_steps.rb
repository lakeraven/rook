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
require_relative "../../parity/support/parity_table"
require_relative "../../parity/support/seed_renderer"

module HarnessGoldenMasterWorld
  ROOT = File.expand_path("../../..", __dir__).freeze
  SEEDABLE_TEMPLATE = File.expand_path("../../../test/parity/fixtures/seedable_population.yml", __dir__).freeze
  RECORDER = ParityHarness::GoldenMasterRecorder
  REPORT = ParityHarness::CrsReport
  POP = ParityHarness::ParityPopulation
  TABLE = ParityHarness::ParityTable
  CRS_TOP_KEYS = TABLE::CRS_TOP_KEYS
  PARITY_MEASURES = TABLE::MEASURES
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

  def prepare_offline_golden_recorder(full_measures: false)
    @golden_dir = Dir.mktmpdir("rook-golden-harness-")
    @golden_file_path = golden_target_path(@golden_dir)
    @golden_bytes_before = "{ \"schema\": \"pinned before refuse\" }\n"
    File.write(@golden_file_path, @golden_bytes_before)
    @golden_entries_before = Dir.children(@golden_dir).sort

    population_path = File.join(Dir.mktmpdir("rook-golden-population-"), "seedable.yml")
    FileUtils.cp(SEEDABLE_TEMPLATE, population_path)

    twin = ClosableHarnessTwin.new
    @golden_live_twin = twin
    seeder = HarnessGoldenSeeder.new
    report = HarnessGoldenReport.new(
      hrns: seeder.hrns,
      printed_name_by_hrn: seeder.printed_name_by_hrn,
      omit_measure: nil,
      full_measures: full_measures
    )

    @golden_recorder = RECORDER.new(
      population_path: population_path,
      out_dir: @golden_dir,
      twin_image: "example.test/rook-parity:offline",
      twin_source: -> { twin },
      site_setup: ->(_opened) { },
      seeder_for: ->(_opened) { seeder },
      report_for: ->(_opened) { report },
      bgp_build_for: ->(_opened) { @golden_bgp_build }
    )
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
  @golden_population_path = population_path
  @golden_population = HarnessGoldenMasterWorld::POP.load(population_path)

  @golden_recorder = HarnessGoldenMasterWorld::RECORDER.new(
    population_path: population_path,
    out_dir: @golden_dir,
    twin_image: twin_image
  )
  @golden_written_path = @golden_recorder.record
  @golden_payload = JSON.parse(File.read(@golden_written_path))
end

Then("the file names a non-blank BGP build, the twin image and the population hash") do
  harness_assert HarnessGoldenMasterWorld::CRS_TOP_KEYS.sort == @golden_payload.keys.sort,
    "golden master top-level keys must be #{HarnessGoldenMasterWorld::CRS_TOP_KEYS.inspect} " \
    "(got #{@golden_payload.keys.sort.inspect})"
  harness_assert @golden_payload.fetch("source") == "crs", 'source must be the string "crs"'
  bgp_build = @golden_payload.fetch("bgp_build").to_s.strip
  harness_assert !bgp_build.empty?, "bgp_build must be non-blank"
  twin_image = @golden_payload.fetch("twin_image").to_s.strip
  harness_assert !twin_image.empty?, "twin_image must be non-blank"
  sha = @golden_payload.fetch("population_hash").to_s
  harness_assert sha.match?(/\Asha256:[0-9a-f]{64}\z/), "population_hash must be a sha256 digest"
  harness_assert sha == @golden_population.content_hash,
    "population_hash must be the population content_hash " \
    "(expected #{@golden_population.content_hash.inspect}, got #{sha.inspect})"
end

Given("a twin whose BGP build is 26.0") do
  @golden_rake_mode = false
  @golden_bgp_build = "IHS CLINICAL REPORTING 26.0"
  prepare_offline_golden_recorder(full_measures: true)
end

Given("a twin whose BGP build is not 26.0") do
  @golden_rake_mode = false
  @golden_bgp_build = "IHS CLINICAL REPORTING 25.1"
  @golden_expected_wrong_crs_message =
    "#{HarnessGoldenMasterWorld::RECORDER::PREFIX}: twin runs CRS 25.1, harness targets 26.0"
  prepare_offline_golden_recorder(full_measures: false)
end

When("the golden master is recorded") do
  if @influenza_recorder
    begin
      @influenza_recorder.record
      raise "influenza parity assertion failed: expected GoldenMasterRecorder::Error"
    rescue ParityHarness::GoldenMasterRecorder::Error => error
      @influenza_record_error = error
    end
  else
    harness_assert @golden_recorder, "offline recorder must be configured"
    @golden_written_path = @golden_recorder.record
  end
end

Then("the file is named crs-v26-2025-01-01_2025-12-31.json") do
  harness_assert @golden_written_path, "expected a recorded golden master path"
  harness_assert File.basename(@golden_written_path) == "crs-v26-2025-01-01_2025-12-31.json",
    "expected basename crs-v26-2025-01-01_2025-12-31.json, got #{File.basename(@golden_written_path).inspect}"
end

Then("it exits non-zero naming the twin's release and 26.0") do
  harness_assert @golden_recorder_error, "expected GoldenMasterRecorder::Error, got success"
  harness_assert @golden_recorder_error.message == @golden_expected_wrong_crs_message,
    "expected exact message #{@golden_expected_wrong_crs_message.inspect}, " \
    "got #{@golden_recorder_error.message.inspect}"
end

Then("every mapped measure is either recorded or named as left out") do
  golden = ParityHarness::ParityTable.load_golden_master(@golden_written_path, population: @golden_population)
  harness_assert golden.measures.any?, "ParityTable.load_golden_master must return at least one measure"

  mapped_labels = ParityHarness::GoldenMasterRecorder::MEASURE_LABELS.values
  measures = @golden_payload.fetch("measures")
  recorded = measures.keys
  omitted = @golden_recorder.omitted_measures

  harness_assert (recorded & omitted).empty?,
    "recorded measures and omitted_measures must not overlap " \
    "(recorded=#{recorded.inspect}, omitted=#{omitted.inspect})"
  union = (recorded + omitted).uniq.sort
  harness_assert union == mapped_labels.sort,
    "recorded plus omitted must equal mapped labels " \
    "(expected #{mapped_labels.sort.inspect}, got #{union.inspect})"

  measures.each_key do |label|
    entry = measures.fetch(label)
    %w[denominator numerator exclusion].each do |field|
      harness_assert entry.fetch(field).is_a?(Array),
        "#{label} #{field} must be a flat parity-id array (got #{entry.fetch(field).class})"
    end
  end

  depression_denominator = measures.dig("Depression Screening 18+", "denominator")
  harness_assert depression_denominator&.include?("RP801"),
    "Depression Screening 18+ denominator must include RP801 (got #{depression_denominator.inspect})"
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
  def initialize(hrns:, printed_name_by_hrn:, omit_measure:, full_measures: false)
    @hrns = hrns
    @printed_name_by_hrn = printed_name_by_hrn
    @omit_measure = omit_measure
    @full_measures = full_measures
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
      denominator = if @full_measures
        @hrns.values.dup
      elsif measure.name == "Depression Screening"
        first_hrn = @hrns.values.first
        first_hrn ? [ first_hrn ] : []
      else
        []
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
