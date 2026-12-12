# frozen_string_literal: true

# Steps for features/harness/golden_master_complete.feature (rook#242).

require "fileutils"
require "json"
require "yaml"
require_relative "../../parity/support/crs_report"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/golden_master_recorder"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/parity_table"
require_relative "golden_master_steps"

module HarnessGoldenMasterCompleteWorld
  RECORDER = ParityHarness::GoldenMasterRecorder
  REPORT = ParityHarness::CrsReport
  POP = ParityHarness::ParityPopulation
  TABLE = ParityHarness::ParityTable
  SEEDABLE_TEMPLATE = HarnessGoldenMasterWorld::SEEDABLE_TEMPLATE
  SHIPPED_POPULATION = POP::DEFAULT_PATH
  FULL_MEASURE_LABELS = {
    [ "Diabetes: Glycemic Control", "Poor Glycemic Control (GPRA)" ] =>
      "Poor Glycemic Control",
    [ "Good Glycemic Control", "Good Glycemic Control" ] =>
      "Good Glycemic Control",
    [ "Controlling High Blood Pressure - Million Hearts", "Controlled BP (GPRA)" ] =>
      "Controlling High Blood Pressure",
    [ "Depression Screening 12-17", "Documented Depression Screening (12-17 UP) (GPRA)" ] =>
      "Depression Screening 12-17",
    [ "Depression Screening", "Documented Depression Screening (18+ UP) (GPRA)" ] =>
      "Depression Screening 18+"
  }.freeze

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end
end
World(HarnessGoldenMasterCompleteWorld)

When("the golden master is recorded on the CRS 26.0 twin") do
  skip_this_scenario(ParityHarness::CrsTwin::OFFLINE_MESSAGE) if ParityHarness::CrsTwin.live_check == :offline

  twin_image = ENV.fetch("ROOK_CRS_TWIN_IMAGE", "").strip
  if twin_image.empty?
    raise HarnessGoldenMasterCompleteWorld::RECORDER::Error,
      "#{HarnessGoldenMasterCompleteWorld::RECORDER::PREFIX}: ROOK_CRS_TWIN_IMAGE not set"
  end

  @golden_dir = Dir.mktmpdir("rook-golden-complete-live-")
  population_path = File.join(@golden_dir, "population.yml")
  data = YAML.safe_load_file(HarnessGoldenMasterCompleteWorld::SHIPPED_POPULATION,
    permitted_classes: [ Date ], aliases: false)
  suffix = Array.new(4) { ("A".."Z").to_a.sample }.join
  data.fetch("patients").each do |patient|
    family, given = patient.fetch("name").split(",", 2)
    patient["name"] = "#{family},#{given}#{suffix}"
  end
  File.write(population_path, YAML.dump(data))
  @golden_population_path = population_path

  @golden_recorder = HarnessGoldenMasterCompleteWorld::RECORDER.new(
    population_path: population_path,
    out_dir: @golden_dir,
    twin_image: twin_image
  )
  @golden_written_path = @golden_recorder.record
  @golden_payload = JSON.parse(File.read(@golden_written_path))
end

Given("an implemented measure with no CRS patient list mapped") do
  @golden_unmap_label = "Good Glycemic Control"
  pair = [ "Good Glycemic Control", "Good Glycemic Control" ]
  @golden_measure_labels = HarnessGoldenMasterCompleteWorld::FULL_MEASURE_LABELS.reject { |key, _| key == pair }

  @golden_dir = Dir.mktmpdir("rook-golden-complete-offline-")
  population_path = File.join(Dir.mktmpdir("rook-golden-complete-pop-"), "seedable.yml")
  FileUtils.cp(HarnessGoldenMasterCompleteWorld::SEEDABLE_TEMPLATE, population_path)

  twin = ClosableHarnessTwin.new
  @golden_live_twin = twin
  seeder = HarnessGoldenSeeder.new
  report = HarnessGoldenCompleteReport.new(
    hrns: seeder.hrns,
    printed_name_by_hrn: seeder.printed_name_by_hrn
  )

  @golden_recorder = HarnessGoldenMasterCompleteWorld::RECORDER.new(
    population_path: population_path,
    out_dir: @golden_dir,
    twin_image: "example.test/rook-parity:offline",
    twin_source: -> { twin },
    site_setup: ->(_opened) { },
    seeder_for: ->(_opened) { seeder },
    report_for: ->(_opened) { report },
    bgp_build_for: ->(_opened) { "IHS CLINICAL REPORTING 26.0" },
    measure_labels: @golden_measure_labels
  )
end

When("the golden master completeness recorder runs") do
  harness_assert @golden_recorder, "offline recorder must be configured"
  @golden_written_path = @golden_recorder.record
  @golden_payload = JSON.parse(File.read(@golden_written_path))
end

Then(/^it lists membership for "(.*)" and "(.*)"$/) do |first_label, second_label|
  measures = @golden_payload.fetch("measures")
  committed = JSON.parse(
    File.read(HarnessGoldenMasterCompleteWorld::TABLE.crs_golden_path(HarnessGoldenMasterCompleteWorld::POP.load))
  )
  golden_measures = committed.fetch("measures")
  [ first_label, second_label ].each do |label|
    harness_assert measures.key?(label), "expected #{label.inspect} in golden master measures"
    harness_assert golden_measures.key?(label),
      "committed golden master missing #{label.inspect}"
    entry = measures.fetch(label)
    expected = golden_measures.fetch(label)
    %w[denominator numerator exclusion].each do |field|
      harness_assert entry.fetch(field).is_a?(Array),
        "#{label} #{field} must be a parity-id array (got #{entry.fetch(field).class})"
      harness_assert expected.fetch(field) == entry.fetch(field),
        "#{label} #{field} must match committed CRS golden master " \
        "(expected #{expected.fetch(field).inspect}, got #{entry.fetch(field).inspect})"
    end
    harness_assert entry.fetch("denominator").any?,
      "#{label} denominator must be non-empty on the twin"
  end
end

Then("the recording is marked complete") do
  harness_assert @golden_recorder.complete?, "expected golden master recording to be complete"
end

Then("the recording is marked incomplete and names that measure") do
  harness_assert @golden_recorder, "recorder must exist"
  harness_assert !@golden_recorder.complete?,
    "expected golden master recording to be incomplete " \
    "(incomplete_measures=#{@golden_recorder.incomplete_measures.inspect})"
  harness_assert @golden_recorder.incomplete_measures.include?(@golden_unmap_label),
    "expected incomplete_measures to include #{@golden_unmap_label.inspect} " \
    "(got #{@golden_recorder.incomplete_measures.inspect})"
end

Then("no membership is invented for it") do
  harness_assert !@golden_payload.fetch("measures").key?(@golden_unmap_label),
    "must not invent membership for unmapped #{@golden_unmap_label.inspect}"
end

# Offline CRS report with every measure populated for the seedable patients.
class HarnessGoldenCompleteReport
  def initialize(hrns:, printed_name_by_hrn:)
    @hrns = hrns
    @printed_name_by_hrn = printed_name_by_hrn
  end

  def hrn(dfn)
    @hrns.fetch(dfn)
  end

  def run(period:)
    all_hrns = @hrns.values
    hrn_rp804 = all_hrns.last
    HarnessGoldenMasterCompleteWorld::REPORT::MEASURES.each_with_object({}) do |measure, acc|
      numerator = measure.lists.fetch(:numerator).values.to_h { |name| [ name, [] ] }
      case measure.name
      when "Good Glycemic Control"
        numerator["Good Glycemic Control"] = [ hrn_rp804 ]
        denominator = all_hrns.dup
      when "Depression Screening 12-17"
        list_name = measure.lists.fetch(:numerator).values.first
        numerator[list_name] = [ hrn_rp804 ]
        denominator = [ hrn_rp804 ]
      when "Depression Screening"
        denominator = [ all_hrns.first ]
      else
        denominator = all_hrns.dup
      end
      acc[measure.name] = {
        "numerator" => numerator,
        "denominator" => denominator,
        "exclusion" => {},
        "patients" => patients_for_measure(measure, numerator, denominator)
      }
    end
  end

  def patients_for_measure(measure, numerator, denominator)
    code = measure.denominator_code
    hrns = denominator.dup
    numerator.each_value { |values| hrns.concat(values) }
    hrns.uniq.to_h do |hrn|
      name = @printed_name_by_hrn.fetch(hrn)
      in_denom = denominator.include?(hrn)
      [ hrn, { "name" => name, "denominators" => in_denom ? [ code ] : [] } ]
    end
  end
end
