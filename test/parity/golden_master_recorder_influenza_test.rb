# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "json"
require "date"
require_relative "../../features/parity/support/crs_report"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/parity_table"
require_relative "golden_master_recorder_shared_harness"

# Fail-closed influenza recording (rook#257).
class GoldenMasterRecorderInfluenzaTest < Minitest::Test
  RECORDER = ParityHarness::GoldenMasterRecorder
  ERROR = RECORDER::Error
  POP = ParityHarness::ParityPopulation
  ClosableTwin = GoldenMasterRecorderSharedHarness::ClosableTwin
  FakeReport = GoldenMasterRecorderSharedHarness::FakeReport
  ReplaySeeder = GoldenMasterRecorderSharedHarness::ReplaySeeder
  SEEDABLE_PATH = GoldenMasterRecorderSharedHarness::SEEDABLE_PATH
  BGP_BUILD = GoldenMasterRecorderSharedHarness::BGP_BUILD

  INFLUENZA_LABELS = [ "Influenza 6 months-17", "Influenza 18+" ].freeze

  def setup
    @out_dir = Dir.mktmpdir("rook-golden-influenza-")
    @population_path = File.join(@out_dir, "population.yml")
    FileUtils.cp(SEEDABLE_PATH, @population_path)
    @population = POP.load(@population_path)
    @period = @population.period
    @five_measure_fixture = GoldenMasterRecorderSharedHarness::FiveMeasureFixture.new(@population)
  end

  def teardown
    FileUtils.remove_entry(@out_dir) if @out_dir && Dir.exist?(@out_dir)
  end

  def test_record_raises_when_crs_output_has_no_influenza_measures
    path = RECORDER.path_for(@period, dir: @out_dir)
    File.write(path, @original = "{ \"pinned\": true }\n")
    recorder = build_recorder(report_for: ->(_t) { FakeReport.new(hrns: default_hrns, run_result: report_missing_influenza_measures) })
    error = assert_raises(ERROR) { recorder.record }
    assert_match(/\Acould not determine CRS membership: /, error.message)
    assert_includes error.message, "Influenza 6 months-17"
    assert_includes error.message, "Influenza 18+"
    assert_equal @original, File.read(path)
    assert_empty Dir.glob(File.join(@out_dir, "*.tmp.json"))
  end

  def test_record_raises_when_both_influenza_denominators_are_empty
    path = RECORDER.path_for(@period, dir: @out_dir)
    File.write(path, @original = "{ \"pinned\": true }\n")
    report = base_report_with_influenza_shells
    recorder = build_recorder(report_for: ->(_t) { FakeReport.new(hrns: default_hrns, run_result: report) })
    error = assert_raises(ERROR) { recorder.record }
    assert_match(/\Acould not determine CRS membership: /, error.message)
    assert_includes error.message, "Influenza 6 months-17"
    assert_includes error.message, "Influenza 18+"
    assert_equal @original, File.read(path)
  end

  def test_record_raises_naming_only_18_plus_when_peds_has_members
    hrn = default_hrns.fetch(11_801)
    report = base_report_with_influenza_shells
    report["Influenza 6 months-17"]["denominator"] = [ hrn ]
    attach_patients!(report)
    recorder = build_recorder(report_for: ->(_t) { FakeReport.new(hrns: default_hrns, run_result: report) })
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Influenza 18+"
    refute_includes error.message, "Influenza 6 months-17"
    refute_path_exists RECORDER.path_for(@period, dir: @out_dir)
  end

  def test_happy_path_includes_influenza_when_denominators_are_seeded
    hrn = default_hrns.fetch(11_801)
    report = base_report_with_influenza_shells
    report["Influenza 6 months-17"]["denominator"] = [ hrn ]
    report["Influenza"]["denominator"] = [ hrn ]
    attach_patients!(report)
    recorder = build_recorder(report_for: ->(_t) { FakeReport.new(hrns: default_hrns, run_result: report) })
    path = recorder.record
    payload = JSON.parse(File.read(path))
    INFLUENZA_LABELS.each { |label| assert payload.fetch("measures").key?(label), label }
  end

  private

  def build_recorder(report_for:)
    twin = ClosableTwin.new
    RECORDER.new(
      population_path: @population_path,
      out_dir: @out_dir,
      twin_image: GoldenMasterRecorderSharedHarness::TWIN_IMAGE,
      twin_source: -> { twin },
      site_setup: ->(_t) { },
      seeder_for: ->(_t) { ReplaySeeder.new(default_dfn_map) },
      report_for: report_for,
      bgp_build_for: ->(_t) { BGP_BUILD }
    )
  end

  def default_dfn_map
    { "RP801" => 11_801, "RP802" => 11_802, "RP803" => 11_803, "RP804" => 11_804 }
  end

  def default_hrns
    default_dfn_map.values.to_h { |dfn| [ dfn, format("%06d", dfn) ] }
  end

  def base_report
    @five_measure_fixture.five_measure_success_report
  end

  def report_missing_influenza_measures
    report = base_report
    report.delete("Influenza 6 months-17")
    report.delete("Influenza")
    report
  end

  def base_report_with_influenza_shells
    report = base_report
    report.fetch("Influenza 6 months-17")["denominator"] = []
    report.fetch("Influenza")["denominator"] = []
    attach_patients!(report)
    report
  end

  def attach_patients!(report)
    @five_measure_fixture.attach_patients!(report)
  end
end
