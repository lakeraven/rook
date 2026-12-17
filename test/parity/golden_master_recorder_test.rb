# frozen_string_literal: true

require "test_helper"
require "digest"
require "fileutils"
require "json"
require "date"
require "yaml"
require "rpms_rpc/api/ddr_fileman"
require_relative "../../features/parity/support/crs_report"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/parity_table"
require_relative "../../features/parity/support/seed_renderer"

class GoldenMasterRecorderTest < Minitest::Test
  RECORDER = ParityHarness::GoldenMasterRecorder
  ERROR = RECORDER::Error
  PREFIX = RECORDER::PREFIX
  NO_TWIN = RECORDER::NO_TWIN
  REPORT = ParityHarness::CrsReport
  POP = ParityHarness::ParityPopulation
  TABLE = ParityHarness::ParityTable
  RENDERER = ParityHarness::SeedRenderer
  SEEDABLE_PATH = File.expand_path("fixtures/seedable_population.yml", __dir__).freeze
  LIVE_VARIABLES = ParityHarness::CrsTwin::LIVE_VARIABLES
  TWIN_ENV_KEYS = ParityHarness::CrsTwin::REQUEST_VARIABLES
  TWIN_IMAGE = "registry.example.test/rook/openrpms:pin"
  TWIN_IMAGE_PIPE = "registry.example.test/rook|parity:pin"
  TWIN_IMAGE_NONE = "<none>:<none>"
  BGP_BUILD = "IHS CLINICAL REPORTING 26.0"
  BGP_BUILD_25_1 = "IHS CLINICAL REPORTING 25.1"
  BGP_BUILD_WITH_NEWLINE = "IHS CLINICAL REPORTING 26.0\nx"
  WRONG_CRS_MSG = ->(version) { "#{PREFIX}: twin runs CRS #{version}, harness targets 26.0" }
  CRS_TOP_KEYS = TABLE::CRS_TOP_KEYS
  MAPPED_MEASURES = ParityHarness::ParityTable::MEASURES.freeze

  def setup
    @saved_env = TWIN_ENV_KEYS.to_h { |key| [ key, ENV.delete(key) ] }
    ENV.delete("ROOK_CRS_TWIN_IMAGE")
    @out_dir = Dir.mktmpdir("rook-golden-test-")
    @population_path = File.join(@out_dir, "population.yml")
    FileUtils.cp(SEEDABLE_PATH, @population_path)
    @population = POP.load(@population_path)
    @period = @population.period
  end

  def teardown
    @saved_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    ENV.delete("ROOK_CRS_TWIN_IMAGE")
    FileUtils.remove_entry(@out_dir) if @out_dir && Dir.exist?(@out_dir)
  end

  def test_path_for_includes_period_bounds_in_the_filename
    dir = @out_dir
    expected = File.join(dir, "crs-v26-2025-01-01_2025-12-31.json")
    assert_equal expected, RECORDER.path_for(@period, dir: dir)
    refute_includes RECORDER.path_for(@period, dir: dir), "crs-v25" # v25 stem is superseded
    pop = @population
    table_path = TABLE.crs_golden_path(pop)
    assert_equal RECORDER.path_for(pop.period, dir: TABLE::GOLDEN_DIR), table_path
    refute_includes table_path, "crs-v25" # v25 stem is superseded
  end

  def test_path_for_uses_crs_v26_stem_and_default_dir
    dir = @out_dir
    period = Date.new(2026, 1, 1)..Date.new(2026, 12, 31)
    expected = File.join(dir, "crs-v26-2026-01-01_2026-12-31.json")
    assert_equal expected, RECORDER.path_for(period, dir: dir)
    refute_includes RECORDER.path_for(period, dir: dir), "crs-v25" # v25 stem is superseded
    assert_equal File.join(RECORDER::DEFAULT_DIR, "crs-v26-2026-01-01_2026-12-31.json"),
      RECORDER.path_for(period)
    refute_includes RECORDER.path_for(period), "crs-v25" # v25 stem is superseded
  end

  def test_population_hash_is_sha256_of_exact_file_bytes
    digest = RECORDER.population_hash(@population_path)
    assert_match(/\Asha256:[0-9a-f]{64}\z/, digest)
    expected = "sha256:#{Digest::SHA256.file(@population_path).hexdigest}"
    assert_equal expected, digest

    tweaked = File.join(@out_dir, "tweaked.yml")
    bytes = File.binread(@population_path)
    File.binwrite(tweaked, bytes.sub("RP801", "RP899"))
    refute_equal digest, RECORDER.population_hash(tweaked)
  end

  def test_record_writes_golden_master_json_on_happy_path
    hrn_map = {
      "RP801" => "880801",
      "RP802" => "880802",
      "RP803" => "880803",
      "RP804" => "880804"
    }
    twin = ClosableTwin.new
    seeder = ReplaySeeder.new(hrn_map.transform_values(&:to_i))
    name_by_hrn = hrn_map.to_h { |parity_id, hrn| [ hrn.to_s, printed_name_for_parity(parity_id) ] }
    report = FakeReport.new(
      hrns: seeder.dfn_hrns,
      run_result: success_report(
        glycemic_numerator: { "Poor Glycemic Control (GPRA)" => [ "880801" ] },
        good_glycemic_numerator: { "Good Glycemic Control" => [] },
        glycemic_denominator: %w[880803 880801 880804 880802],
        bp_numerator: { "Controlled BP (GPRA)" => [ "880802" ] },
        bp_denominator: %w[880802 880804],
        depression_numerator: { "Documented Depression Screening (18+ UP) (GPRA)" => [] },
        depression_denominator: %w[880801],
        depression_12_17_numerator: { "Documented Depression Screening (12-17 UP) (GPRA)" => [] },
        depression_12_17_denominator: %w[880804],
        dental_access_denominator: %w[880801 880804],
        dental_sealants_denominator: %w[880804],
        topical_fluoride_denominator: %w[880804],
        influenza_6mo_17_denominator: %w[880801],
        influenza_18_denominator: %w[880801],
        name_by_hrn: name_by_hrn
      )
    )
    order = []

    recorder = build_recorder(
      twin: twin,
      site_setup: lambda do |opened|
        order << :site_setup
        assert_same twin, opened
      end,
      seeder_for: lambda do |opened|
        order << :seeder
        assert_same twin, opened
        seeder
      end,
      report_for: lambda do |opened|
        order << :report
        assert_same twin, opened
        report
      end,
      bgp_build_for: lambda do |opened|
        order << :bgp
        assert_same twin, opened
        BGP_BUILD
      end,
      twin_opened: -> { order << :open }
    )

    path = recorder.record
    assert_equal RECORDER.path_for(@period, dir: @out_dir), path
    assert_equal 1, twin.close_count

    payload = JSON.parse(File.read(path))
    assert_equal CRS_TOP_KEYS.sort, payload.keys.sort
    assert_equal "crs", payload.fetch("source")
    assert_equal BGP_BUILD, payload.fetch("bgp_build")
    assert_equal TWIN_IMAGE, payload.fetch("twin_image")
    assert_equal POP.load(@population_path).content_hash, payload.fetch("population_hash")
    assert_equal({ "start" => "2025-01-01", "end" => "2025-12-31" }, payload.fetch("period"))
    assert_equal MAPPED_MEASURES.sort, payload.fetch("measures").keys.sort

    glycemic = payload.dig("measures", "Poor Glycemic Control")
    assert_equal %w[RP801], glycemic.fetch("numerator")
    assert_equal %w[RP801 RP802 RP803 RP804], glycemic.fetch("denominator")
    assert_equal [], glycemic.fetch("exclusion")

    good_glycemic = payload.dig("measures", "Good Glycemic Control")
    refute_nil good_glycemic
    assert_equal glycemic.fetch("denominator"), good_glycemic.fetch("denominator")

    teen = payload.dig("measures", "Depression Screening 12-17")
    refute_nil teen
    assert_equal [], teen.fetch("numerator")
    assert_equal %w[RP804], teen.fetch("denominator")

    assert recorder.complete?

    bp = payload.dig("measures", "Controlling High Blood Pressure")
    assert_equal %w[RP802], bp.fetch("numerator")
    assert_equal %w[RP802 RP804], bp.fetch("denominator")
    assert_equal [], bp.fetch("exclusion")

    depression = payload.dig("measures", "Depression Screening 18+")
    assert_equal [], depression.fetch("numerator")
    assert_equal %w[RP801], depression.fetch("denominator")
    assert_equal [], depression.fetch("exclusion")

    payload.fetch("measures").each_value do |measure|
      assert_sorted_unique(measure.fetch("denominator"))
      assert_sorted_unique(measure.fetch("numerator"))
      assert_equal [], measure.fetch("exclusion")
    end

    assert_equal [], recorder.omitted_measures

    golden = TABLE.load_golden_master(path, population: POP.load(@population_path))
    assert_equal glycemic.fetch("denominator"), golden.measures.fetch("Poor Glycemic Control").denominator
    assert_equal glycemic.fetch("numerator"), golden.measures.fetch("Poor Glycemic Control").numerator
    assert_equal bp.fetch("denominator"), golden.measures.fetch("Controlling High Blood Pressure").denominator
    assert_equal depression.fetch("denominator"), golden.measures.fetch("Depression Screening 18+").denominator

    refute_includes payload.to_s, "patients"
    refute_match(/880\d{3}/, payload.to_s)
    assert path.end_with?(".json")
    assert File.read(path).end_with?("\n")
    assert_operator File.read(path), :include?, "\n  "
    assert_equal %i[open bgp site_setup seeder report], order.take(5)

    dfn_by_parity = hrn_map.transform_values(&:to_i)
    assert_equal expected_replay_calls(dfn_by_parity), seeder.calls
  end

  # Influenza 6 months-17 and Influenza 18+ are REQUIRED_MEASURES (rook#257):
  # a recording carries them with a seeded denominator or raises, so they can
  # never be omitted. What this test protects is the omission of every other
  # mapped label whose CRS denominator is empty.
  def test_only_depression_with_seeded_denominator_omits_other_mapped_measures
    foreign = "999999"
    rp801_hrn = default_hrns.fetch(default_dfn_map.fetch("RP801"))
    name_by_hrn = { foreign => "FOREIGN,SYNTHETIC", rp801_hrn => printed_name_for_parity("RP801") }
    twin = ClosableTwin.new
    report = FakeReport.new(
      hrns: default_hrns,
      run_result: success_report(
        glycemic_denominator: [ foreign ],
        bp_denominator: [ foreign ],
        depression_denominator: [ rp801_hrn ],
        influenza_6mo_17_denominator: [ rp801_hrn ],
        influenza_18_denominator: [ rp801_hrn ],
        name_by_hrn: name_by_hrn
      )
    )
    recorder = build_recorder(twin: twin, report_for: ->(_twin) { report })
    path = recorder.record
    payload = JSON.parse(File.read(path))
    assert_equal(
      [ "Depression Screening 18+", "Influenza 18+", "Influenza 6 months-17" ],
      payload.fetch("measures").keys.sort
    )
    assert_equal %w[RP801], payload.dig("measures", "Depression Screening 18+", "denominator")
    assert_equal %w[RP801], payload.dig("measures", "Influenza 6 months-17", "denominator")
    assert_equal %w[RP801], payload.dig("measures", "Influenza 18+", "denominator")
    omitted = [
      "Controlling High Blood Pressure",
      "Dental Access",
      "Dental Sealants",
      "Depression Screening 12-17",
      "Good Glycemic Control",
      "Poor Glycemic Control",
      "Topical Fluoride"
    ]
    assert_equal omitted, recorder.omitted_measures
    refute_includes recorder.omitted_measures, "Influenza 6 months-17"
    refute_includes recorder.omitted_measures, "Influenza 18+"
    refute recorder.complete?
    assert_equal omitted.sort, recorder.incomplete_measures.sort
    TABLE.load_golden_master(path, population: POP.load(@population_path))
  end

  def test_no_twin_variables_raises_exact_no_twin_message
    recorder = RECORDER.new(
      population_path: @population_path,
      out_dir: @out_dir,
      twin_image: TWIN_IMAGE
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_equal NO_TWIN, error.message
    assert_empty Dir.glob(File.join(@out_dir, "*.json"))
  end

  def test_partial_twin_configuration_names_each_missing_live_variable
    ENV["ROOK_RPMS_HOST"] = "twin.example.test"
    ENV["ROOK_RPMS_REGISTRATION_ACCESS"] = "REG1"
    missing = LIVE_VARIABLES - %w[ROOK_RPMS_HOST ROOK_RPMS_REGISTRATION_ACCESS]
    recorder = RECORDER.new(
      population_path: @population_path,
      out_dir: @out_dir,
      twin_image: TWIN_IMAGE
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_operator error.message, :start_with?, NO_TWIN
    missing.each { |name| assert_includes error.message, name }
  end

  def test_injected_twin_source_skips_env_twin_check
    twin = ClosableTwin.new
    recorder = build_recorder(twin: twin, twin_source: -> { twin })
    path = recorder.record
    assert File.file?(path)
  end

  def test_blank_twin_image_raises_before_opening_twin
    LIVE_VARIABLES.each { |name| ENV[name] = "set" }
    twin_opened = false
    recorder = build_recorder(
      twin_image: "  ",
      twin_source: lambda {
        twin_opened = true
        ClosableTwin.new
      }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "ROOK_CRS_TWIN_IMAGE"
    refute twin_opened, "twin_source must not run when twin_image is blank"
    assert_empty Dir.glob(File.join(@out_dir, "*.json"))
  end

  def test_unrenderable_population_fails_before_twin_source_runs
    # The shipped labs all seed. This copy gives RP008 a LOINC outside
    # LabTaxonomySetup::TESTS so render refuses before the twin opens.
    shipped_copy = File.join(@out_dir, "shipped.yml")
    FileUtils.cp(POP::DEFAULT_PATH, shipped_copy)
    text = File.read(shipped_copy)
    needle = '{ loinc: "17856-6", value: 7.2, unit: "%", resulted: "2025-07-10T09:00:00Z", visit: v2 }'
    File.write(shipped_copy, text.sub(needle, needle.sub("17856-6", "99999-9")))
    twin_opened = false
    recorder = RECORDER.new(
      population_path: shipped_copy,
      out_dir: @out_dir,
      twin_image: TWIN_IMAGE,
      twin_source: lambda {
        twin_opened = true
        ClosableTwin.new
      }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "RP008"
    assert_includes error.message, "labs"
    refute twin_opened
  end

  def test_unknown_ref_during_replay_raises_and_closes_twin
    twin = ClosableTwin.new
    calls = duplicate_calls(RENDERER.new(@population).render)
    visit = calls.find { |call| call.fetch(:method) == :seed_visit }
    visit.fetch(:args)[:dfn] = { ref: "NO_SUCH_REF" }
    renderer = Struct.new(:calls) do
      def render = calls
    end.new(calls)

    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: {}, run_result: success_report) }
    )
    error = with_stubbed_renderer(renderer) { assert_raises(ERROR) { recorder.record } }
    assert_operator error.message, :start_with?, PREFIX
    assert_includes error.message, "NO_SUCH_REF"
    assert_equal 1, twin.close_count
  end

  def test_duplicate_hrn_for_two_parity_ids_raises
    twin = ClosableTwin.new
    seeder = ReplaySeeder.new(
      "RP801" => 101,
      "RP802" => 102,
      "RP803" => 103,
      "RP804" => 104
    )
    hrns = {
      101 => "880801",
      102 => "880801",
      103 => "880803",
      104 => "880804"
    }
    recorder = build_recorder(
      twin: twin,
      seeder_for: ->(_twin) { seeder },
      report_for: ->(_twin) { FakeReport.new(hrns: hrns, run_result: success_report) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_operator error.message, :start_with?, PREFIX
    assert_includes error.message, "RP801"
    assert_includes error.message, "RP802"
    assert_equal 1, twin.close_count
  end

  def test_missing_measure_in_report_result_names_the_measure
    twin = ClosableTwin.new
    result = success_report
    result.delete("Depression Screening")
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Depression Screening"
    assert_equal 1, twin.close_count
    refute_file_changed
  end

  def test_wrong_denominator_type_names_the_measure
    twin = ClosableTwin.new
    result = success_report
    result["Diabetes: Glycemic Control"]["denominator"] = {}
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_equal 1, twin.close_count
  end

  def test_nil_measure_entry_names_the_measure
    twin = ClosableTwin.new
    result = success_report
    result["Depression Screening"] = nil
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Depression Screening"
    assert_equal 1, twin.close_count
  end

  def test_missing_numerator_key_names_the_measure
    twin = ClosableTwin.new
    result = success_report
    result["Diabetes: Glycemic Control"].delete("numerator")
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_equal 1, twin.close_count
  end

  def test_crs_report_error_is_wrapped
    twin = ClosableTwin.new
    failing = Object.new
    def failing.hrn(dfn) = format("%06d", dfn)
    def failing.run(period:) = raise ParityHarness::CrsReport::Error, "list timeout"

    recorder = build_recorder(twin: twin, report_for: ->(_twin) { failing })
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "list timeout"
    assert_equal 1, twin.close_count
  end

  def test_blank_bgp_build_raises_and_closes_twin
    twin = ClosableTwin.new
    recorder = build_recorder(twin: twin, bgp_build_for: ->(_twin) { "" })
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "bgp_build"
    assert_equal 1, twin.close_count
    refute_file_changed
  end

  def test_twin_image_pipe_rejects_reader_complaint_and_writes_nothing
    twin = ClosableTwin.new
    recorder = build_recorder(twin: twin, twin_image: TWIN_IMAGE_PIPE)
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "twin_image"
    refute_file_changed
  end

  def test_bgp_build_with_newline_rejects_reader_complaint_and_writes_nothing
    twin = ClosableTwin.new
    recorder = build_recorder(
      twin: twin,
      bgp_build_for: ->(_twin) { BGP_BUILD_WITH_NEWLINE }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "bgp_build"
    refute_file_changed
    assert_equal 1, twin.close_count
  end

  def test_bgp_build_25_1_refuses_with_exact_crs_membership_message
    assert_wrong_bgp_version_refused(BGP_BUILD_25_1, "25.1")
  end

  def test_bgp_build_26_1_refuses_with_exact_crs_membership_message
    assert_wrong_bgp_version_refused("IHS CLINICAL REPORTING 26.1", "26.1")
  end

  def test_bgp_build_26_without_patch_refuses_with_exact_crs_membership_message
    assert_wrong_bgp_version_refused("IHS CLINICAL REPORTING 26", "26")
  end

  def test_bgp_build_26_0_trailing_token_refuses_with_exact_crs_membership_message
    assert_wrong_bgp_version_refused("IHS CLINICAL REPORTING 26.0T1", "26.0T1")
  end

  def test_bgp_build_label_without_package_name_refuses_with_bgp_build_complaint
    twin = ClosableTwin.new
    order = []
    recorder = build_recorder(
      twin: twin,
      site_setup: ->(_twin) { order << :site_setup },
      bgp_build_for: ->(_twin) { "26.0" }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "bgp_build"
    assert_empty order
    assert_equal 1, twin.close_count
    refute_file_changed
  end

  def test_bgp_build_nbsp_before_version_refuses_with_bgp_build_complaint
    assert_non_ascii_bgp_label_refused("\u00A026.0")
  end

  def test_bgp_build_ideographic_space_before_version_refuses_with_bgp_build_complaint
    assert_non_ascii_bgp_label_refused("\u300026.0")
  end

  def test_bgp_build_bom_before_version_refuses_with_bgp_build_complaint
    assert_non_ascii_bgp_label_refused("\uFEFF 26.0")
  end

  def test_bgp_build_nbsp_in_package_name_refuses_with_bgp_build_complaint
    assert_non_ascii_bgp_label_refused("IHS\u00A0CLINICAL REPORTING 26.0")
  end

  def test_bgp_build_zero_width_space_after_version_refuses_with_bgp_build_complaint
    assert_non_ascii_bgp_label_refused("IHS CLINICAL REPORTING 26.0\u200B")
  end

  def test_read_bgp_build_rejects_25_1_package_row_with_exact_crs_membership_message
    row = { pieces: [ "IHS CLINICAL REPORTING", "BGP", "25.1" ] }
    twin = OperatorTwin.new
    order = []
    recorder = build_recorder(
      twin: twin,
      default_bgp: false,
      site_setup: ->(_twin) { order << :site_setup },
      seeder_for: lambda do |_twin|
        order << :seeder
        ReplaySeeder.new(default_dfn_map)
      end,
      report_for: lambda do |_twin|
        order << :report
        FakeReport.new(hrns: default_hrns, run_result: success_report)
      end
    )
    list_all = ->(**_kwargs) { [ row ] }
    RpmsRpc::DdrFileman.stub(:list_all, list_all) do
      error = assert_raises(ERROR) { recorder.record }
      assert_equal WRONG_CRS_MSG.call("25.1"), error.message
    end
    assert_empty order
    assert_equal 1, twin.close_count
    refute_file_changed
  end

  def test_twin_image_none_leaves_existing_golden_file_byte_identical
    path = RECORDER.path_for(@period, dir: @out_dir)
    original = "{ \"schema\": \"do not change\" }\n"
    File.write(path, original)
    before_entries = Dir.children(@out_dir).sort

    twin = ClosableTwin.new
    recorder = build_recorder(twin: twin, twin_image: TWIN_IMAGE_NONE)
    assert_raises(ERROR) { recorder.record }
    assert_equal original, File.read(path)
    assert_equal before_entries, Dir.children(@out_dir).sort
  end

  def test_failed_run_leaves_existing_golden_file_byte_identical
    path = RECORDER.path_for(@period, dir: @out_dir)
    original = "{ \"schema\": \"do not change\" }\n"
    File.write(path, original)
    before_entries = Dir.children(@out_dir).sort

    twin = ClosableTwin.new
    recorder = build_recorder(
      twin: twin,
      bgp_build_for: ->(_twin) { nil }
    )
    assert_raises(ERROR) { recorder.record }
    assert_equal original, File.read(path)
    assert_equal before_entries, Dir.children(@out_dir).sort
    assert_equal 1, twin.close_count
  end

  def test_missing_patients_hash_names_the_measure
    twin = ClosableTwin.new
    result = success_report
    result.fetch("Depression Screening").delete("patients")
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Depression Screening"
    assert_equal 1, twin.close_count
    refute_file_changed
  end

  def test_patients_must_be_a_hash_names_the_measure
    twin = ClosableTwin.new
    result = success_report
    result["Diabetes: Glycemic Control"]["patients"] = []
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Diabetes: Glycemic Control"
    refute_file_changed
  end

  def test_mapped_patient_row_name_must_match_printed_name
    twin = ClosableTwin.new
    dfn = 101
    seeder = ReplaySeeder.new("RP801" => dfn, "RP802" => 102, "RP803" => 103, "RP804" => 104)
    hrns = { 101 => "101", 102 => "000102", 103 => "000103", 104 => "000104" }
    result = success_report(
      depression_denominator: %w[101],
      name_by_hrn: { "101" => "DEMO,OTHERPATIENT" }
    )
    recorder = build_recorder(
      twin: twin,
      seeder_for: ->(_twin) { seeder },
      report_for: ->(_twin) { FakeReport.new(hrns: hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "RP801"
    assert_includes error.message, "Depression Screening RP801"
    refute_file_changed
  end

  def test_mapped_patient_row_name_one_character_off_names_parity_id
    twin = ClosableTwin.new
    dfn = 101
    seeder = ReplaySeeder.new("RP801" => dfn, "RP802" => 102, "RP803" => 103, "RP804" => 104)
    hrns = { 101 => "101", 102 => "000102", 103 => "000103", 104 => "000104" }
    almost = printed_name_for_parity("RP801")
    wrong = almost.sub(almost[-1], almost[-1] == "O" ? "P" : "O")
    result = success_report(
      depression_denominator: %w[101],
      name_by_hrn: { "101" => wrong }
    )
    recorder = build_recorder(
      twin: twin,
      seeder_for: ->(_twin) { seeder },
      report_for: ->(_twin) { FakeReport.new(hrns: hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "RP801"
    assert_includes error.message, "Depression Screening RP801"
    refute_file_changed
  end

  def test_listed_denominator_hrn_missing_from_patients_names_measure
    twin = ClosableTwin.new
    result = success_report
    depression = result.fetch("Depression Screening")
    depression["denominator"] = %w[011801]
    depression["patients"] = {}
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Depression Screening has a listed HRN with no patients row"
    refute_file_changed
  end

  def test_numerator_hrn_not_in_denominator_names_measure_and_list
    twin = ClosableTwin.new
    result = success_report
    glycemic = result.fetch("Diabetes: Glycemic Control")
    hrn_rp801 = default_hrns.fetch(default_dfn_map.fetch("RP801"))
    hrn_rp803 = default_hrns.fetch(default_dfn_map.fetch("RP803"))
    glycemic["denominator"] = [ hrn_rp803 ]
    glycemic["numerator"] = { "Poor Glycemic Control (GPRA)" => [ hrn_rp801 ] }
    attach_patients!(result, name_by_hrn: default_name_by_hrn)
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "Poor Glycemic Control (GPRA)"
    refute_file_changed
  end

  def test_duplicate_printed_crs_names_raises_before_opening_twin
    path = duplicate_printed_names_population_path
    twin_opened = false
    recorder = RECORDER.new(
      population_path: path,
      out_dir: @out_dir,
      twin_image: TWIN_IMAGE,
      twin_source: lambda {
        twin_opened = true
        ClosableTwin.new
      }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "RP801"
    assert_includes error.message, "RP802"
    assert_includes error.message, "share a printed name"
    refute twin_opened
    refute_file_changed
  end

  def test_seed_patient_nil_names_parity_id_and_closes_twin
    assert_seed_patient_failure(broken_result: nil, expected_id: "RP801", fragment: "no DFN")
  end

  def test_seed_patient_non_integer_names_parity_id_and_closes_twin
    assert_seed_patient_failure(broken_result: "not-a-dfn", expected_id: "RP801", fragment: "no DFN")
  end

  def test_seed_patient_non_positive_integer_names_parity_id_and_closes_twin
    assert_seed_patient_failure(broken_result: 0, expected_id: "RP801", fragment: "no DFN")
  end

  def test_patient_name_with_mismatched_hrn_names_the_parity_id
    twin = ClosableTwin.new
    dfn = 101
    seeder = ReplaySeeder.new("RP801" => dfn, "RP802" => 102, "RP803" => 103, "RP804" => 104)
    hrns = { 101 => "101", 102 => "000102", 103 => "000103", 104 => "000104" }
    result = success_report(
      depression_denominator: %w[101],
      name_by_hrn: { "101" => printed_name_for_parity("RP801") }
    )
    printed = printed_name_for_parity("RP801")
    result["Depression Screening"]["patients"] = {
      "000101" => { "name" => printed, "denominators" => [ "UP" ] }
    }
    recorder = build_recorder(
      twin: twin,
      seeder_for: ->(_twin) { seeder },
      report_for: ->(_twin) { FakeReport.new(hrns: hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "RP801"
    assert_includes error.message, "Depression Screening RP801"
    assert_match(/HRN/i, error.message)
    refute_file_changed
  end

  def test_no_seeded_patient_in_any_denominator_raises
    twin = ClosableTwin.new
    foreign = "999999"
    name_by_hrn = { foreign => "FOREIGN,SYNTHETIC" }
    result = success_report(
      glycemic_denominator: [ foreign ],
      bp_denominator: [ foreign ],
      depression_denominator: [ foreign ],
      name_by_hrn: name_by_hrn
    )
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "no seeded patient is in any denominator"
    refute_file_changed
  end

  def test_empty_population_render_fails_before_opening_twin
    template = YAML.safe_load_file(SEEDABLE_PATH, permitted_classes: [ Date ], aliases: false)
    empty_path = File.join(@out_dir, "empty.yml")
    File.write(
      empty_path,
      YAML.dump(
        "period" => template.fetch("period"),
        "communities" => template.fetch("communities"),
        "patients" => []
      )
    )
    twin_opened = false
    recorder = RECORDER.new(
      population_path: empty_path,
      out_dir: @out_dir,
      twin_image: TWIN_IMAGE,
      twin_source: lambda {
        twin_opened = true
        ClosableTwin.new
      }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "no seed_patient call"
    refute twin_opened
    refute_file_changed
  end

  def test_extra_numerator_list_key_names_the_measure_and_list
    twin = ClosableTwin.new
    result = success_report
    result["Diabetes: Glycemic Control"]["numerator"]["Unexpected Numerator List"] = []
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Diabetes: Glycemic Control"
    assert_includes error.message, "Unexpected Numerator List"
    refute_file_changed
  end

  def test_missing_numerator_list_key_names_the_measure_and_list
    twin = ClosableTwin.new
    result = success_report
    result["Controlling High Blood Pressure - Million Hearts"]["numerator"] = {}
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Controlling High Blood Pressure - Million Hearts"
    assert_includes error.message, "Controlled BP (GPRA)"
    refute_file_changed
  end

  def test_non_array_numerator_list_names_the_measure_and_list
    twin = ClosableTwin.new
    result = success_report
    result["Depression Screening"]["numerator"]["Documented Depression Screening (18+ UP) (GPRA)"] = {}
    recorder = build_recorder(
      twin: twin,
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: result) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "Depression Screening"
    assert_includes error.message, "Documented Depression Screening (18+ UP) (GPRA)"
    refute_file_changed
  end

  def test_population_changed_during_recording_raises
    twin = ClosableTwin.new
    recorder = build_recorder(
      twin: twin,
      site_setup: lambda do |_opened|
        bytes = File.binread(@population_path)
        File.binwrite(@population_path, bytes.sub("RP801", "RP899"))
      end
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "population changed during recording"
    refute_file_changed
  end

  def test_crs_report_hrn_failure_names_the_parity_id
    twin = ClosableTwin.new
    fail_dfn = default_dfn_map.fetch("RP801")
    report = HrnFailingReport.new(default_hrns, fail_dfn: fail_dfn, run_result: success_report)
    recorder = build_recorder(twin: twin, report_for: ->(_twin) { report })
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "RP801"
    assert_equal 1, twin.close_count
    refute_file_changed
  end

  def test_atomic_write_rename_failure_leaves_destination_and_directory_unchanged
    path = RECORDER.path_for(@period, dir: @out_dir)
    original = "{ \"schema\": \"hold\" }\n"
    File.write(path, original)
    FileUtils.touch(File.join(@out_dir, ".keep"))
    before_entries = Dir.children(@out_dir).sort

    twin = ClosableTwin.new
    recorder = build_recorder(twin: twin)
    failed = false
    File.stub(:rename, lambda { |*_args| raise Errno::EXDEV, "rename blocked" }) do
      failed = assert_raises(ERROR) { recorder.record }
    end
    refute_nil failed
    assert_equal original, File.read(path)
    assert_equal before_entries, Dir.children(@out_dir).sort
    assert_equal 1, twin.close_count
  end

  def test_read_bgp_build_accepts_one_bgp_package_row
    row = { pieces: [ "IHS CLINICAL REPORTING", "BGP", "26.0" ] }
    twin = OperatorTwin.new
    recorder = build_recorder(twin: twin, default_bgp: false)
    list_args = {}
    list_all = lambda do |**kwargs|
      list_args.replace(kwargs)
      [ row ]
    end
    RpmsRpc::DdrFileman.stub(:list_all, list_all) do
      path = recorder.record
      bgp = JSON.parse(File.read(path)).fetch("bgp_build")
      assert_equal BGP_BUILD, bgp
    end
    assert_equal "9.4", list_args.fetch(:file)
    assert_equal "C", list_args.fetch(:xref)
    assert_equal "BGP", list_args.fetch(:part)
  end

  def test_read_bgp_build_rejects_zero_bgp_rows
    twin = OperatorTwin.new
    recorder = build_recorder(twin: twin, default_bgp: false)
    list_args = {}
    list_all = lambda do |**kwargs|
      list_args.replace(kwargs)
      []
    end
    RpmsRpc::DdrFileman.stub(:list_all, list_all) do
      error = assert_raises(ERROR) { recorder.record }
      assert_includes error.message, "0 BGP packages"
    end
    assert_equal "9.4", list_args.fetch(:file)
    assert_equal "C", list_args.fetch(:xref)
    assert_equal "BGP", list_args.fetch(:part)
    refute_file_changed
  end

  def test_read_bgp_build_rejects_two_bgp_rows
    rows = [
      { pieces: [ "IHS CLINICAL REPORTING", "BGP", "26.0" ] },
      { pieces: [ "OTHER BGP", "BGP", "99.0" ] }
    ]
    twin = OperatorTwin.new
    recorder = build_recorder(twin: twin, default_bgp: false)
    list_args = {}
    list_all = lambda do |**kwargs|
      list_args.replace(kwargs)
      rows
    end
    RpmsRpc::DdrFileman.stub(:list_all, list_all) do
      error = assert_raises(ERROR) { recorder.record }
      assert_includes error.message, "2 BGP packages"
    end
    assert_equal "9.4", list_args.fetch(:file)
    assert_equal "C", list_args.fetch(:xref)
    assert_equal "BGP", list_args.fetch(:part)
    refute_file_changed
  end

  def test_read_bgp_build_rejects_blank_bgp_version
    row = { pieces: [ "IHS CLINICAL REPORTING", "BGP", "  " ] }
    twin = OperatorTwin.new
    recorder = build_recorder(twin: twin, default_bgp: false)
    list_args = {}
    list_all = lambda do |**kwargs|
      list_args.replace(kwargs)
      [ row ]
    end
    RpmsRpc::DdrFileman.stub(:list_all, list_all) do
      error = assert_raises(ERROR) { recorder.record }
      assert_includes error.message, "BGP"
    end
    assert_equal "9.4", list_args.fetch(:file)
    assert_equal "C", list_args.fetch(:xref)
    assert_equal "BGP", list_args.fetch(:part)
    refute_file_changed
  end

  def test_site_setup_runs_before_replay_and_refs_resolve
    twin = ClosableTwin.new
    seeder = ReplaySeeder.new(
      "RP801" => 201,
      "RP802" => 202,
      "RP803" => 203,
      "RP804" => 204
    )
    seen = []
    recorder = build_recorder(
      twin: twin,
      site_setup: lambda do |_t|
        seen << :site_setup
      end,
      seeder_for: lambda do |_t|
        seen << :replay
        seeder
      end,
      report_for: lambda do |_t|
        seen << :report
        # Influenza is required (rook#257): seed RP801 in both influenza
        # denominators so the recording succeeds and the order is checked.
        run_result = success_report(
          depression_denominator: %w[000201],
          influenza_6mo_17_denominator: %w[000201],
          influenza_18_denominator: %w[000201],
          name_by_hrn: { "000201" => printed_name_for_parity("RP801") }
        )
        FakeReport.new(hrns: seeder.dfn_hrns, run_result: run_result)
      end
    )
    recorder.record
    assert_equal %i[site_setup replay report], seen

    visit = seeder.calls.find { |method, _args| method == :seed_visit }
    refute_nil visit
    _method, args = visit
    assert_kind_of Integer, args.fetch(:dfn)
    assert_operator args.fetch(:dfn), :>, 0
  end

  private

  def duplicate_printed_names_population_path
    path = File.join(@out_dir, "duplicate-printed.yml")
    data = YAML.safe_load_file(SEEDABLE_PATH, permitted_classes: [ Date ], aliases: false)
    data.fetch("patients")[0]["name"] = "ZZROOKPARITY,ABCDEFGHIJKLONE"
    data.fetch("patients")[1]["name"] = "ZZROOKPARITY,ABCDEFGHIJKLTWO"
    File.write(path, YAML.dump(data))
    path
  end

  def assert_seed_patient_failure(broken_result:, expected_id:, fragment:)
    twin = ClosableTwin.new
    seeder = BrokenReplaySeeder.new(default_dfn_map, broken_parity: expected_id, broken_result: broken_result)
    recorder = build_recorder(
      twin: twin,
      seeder_for: ->(_twin) { seeder },
      report_for: ->(_twin) { FakeReport.new(hrns: default_hrns, run_result: success_report) }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, expected_id
    assert_includes error.message, fragment
    assert_equal 1, twin.close_count
    refute_file_changed
  end

  def build_recorder(twin: nil, twin_source: nil, twin_image: TWIN_IMAGE, twin_opened: nil,
    default_bgp: true, **hooks)
    twin ||= ClosableTwin.new
    source = twin_source || lambda {
      twin_opened&.call
      twin
    }
    args = {
      population_path: @population_path,
      out_dir: @out_dir,
      twin_image: twin_image,
      twin_source: source,
      site_setup: hooks.fetch(:site_setup, ->(_t) { }),
      seeder_for: hooks[:seeder_for] || ->(_t) { ReplaySeeder.new(default_dfn_map) },
      report_for: hooks[:report_for] || lambda { |_t|
        FakeReport.new(hrns: default_hrns, run_result: success_report)
      }
    }
    args[:bgp_build_for] = hooks[:bgp_build_for] if hooks.key?(:bgp_build_for)
    args[:bgp_build_for] ||= ->(_t) { BGP_BUILD } if default_bgp
    RECORDER.new(**args)
  end

  def default_dfn_map
    {
      "RP801" => 11_801,
      "RP802" => 11_802,
      "RP803" => 11_803,
      "RP804" => 11_804
    }
  end

  def default_hrns
    default_dfn_map.values.to_h { |dfn| [ dfn, format("%06d", dfn) ] }
  end

  def expected_replay_calls(dfn_by_parity)
    dfn_by_parity = dfn_by_parity.transform_keys(&:to_s)
    ref_values = {}
    visit_ien = 70_000
    RENDERER.new(@population).render.map do |call|
      method = call.fetch(:method)
      args = resolve_replay_refs(call.fetch(:args), ref_values)
      case method
      when :seed_patient
        ref_values[call.fetch(:ref)] = dfn_by_parity.fetch(call.fetch(:ref))
      when :seed_visit
        visit_ien += 1
        ref_values[call.fetch(:ref)] = visit_ien
      end
      [ method, args ]
    end
  end

  def resolve_replay_refs(value, ref_values)
    if value.is_a?(Hash) && value.key?(:ref) && value.keys == [ :ref ]
      ref_values.fetch(value.fetch(:ref))
    elsif value.is_a?(Hash)
      value.transform_values { |nested| resolve_replay_refs(nested, ref_values) }
    else
      value
    end
  end

  def success_report( # rubocop:disable Metrics/ParameterLists
    glycemic_numerator: { "Poor Glycemic Control (GPRA)" => [] },
    good_glycemic_numerator: { "Good Glycemic Control" => [] },
    glycemic_denominator: [],
    bp_numerator: { "Controlled BP (GPRA)" => [] },
    bp_denominator: [],
    depression_numerator: { "Documented Depression Screening (18+ UP) (GPRA)" => [] },
    depression_denominator: nil,
    depression_12_17_numerator: { "Documented Depression Screening (12-17 UP) (GPRA)" => [] },
    depression_12_17_denominator: nil,
    dental_access_denominator: [],
    dental_sealants_denominator: [],
    topical_fluoride_denominator: [],
    influenza_6mo_17_denominator: nil,
    influenza_18_denominator: nil,
    name_by_hrn: nil
  )
    name_by_hrn ||= default_name_by_hrn
    depression_denominator ||= default_denominator_for_parity("RP801", name_by_hrn)
    depression_12_17_denominator ||= default_denominator_for_parity("RP804", name_by_hrn)
    influenza_6mo_17_denominator ||= default_denominator_for_parity("RP801", name_by_hrn)
    influenza_18_denominator ||= default_denominator_for_parity("RP801", name_by_hrn)
    report = {
      "Diabetes: Glycemic Control" => {
        "numerator" => glycemic_numerator,
        "denominator" => glycemic_denominator,
        "exclusion" => {}
      },
      "Good Glycemic Control" => {
        "numerator" => good_glycemic_numerator,
        "denominator" => glycemic_denominator,
        "exclusion" => {}
      },
      "Controlling High Blood Pressure - Million Hearts" => {
        "numerator" => bp_numerator,
        "denominator" => bp_denominator,
        "exclusion" => {}
      },
      "Depression Screening" => {
        "numerator" => depression_numerator,
        "denominator" => depression_denominator,
        "exclusion" => {}
      },
      "Depression Screening 12-17" => {
        "numerator" => depression_12_17_numerator,
        "denominator" => depression_12_17_denominator,
        "exclusion" => {}
      },
      # Dental (rook#150): an empty denominator leaves the measure out of
      # the recording, as for any mapped measure.
      "Access to Dental Service" => {
        "numerator" => { "Documented Dental Visit (GPRA)" => [] },
        "denominator" => dental_access_denominator,
        "exclusion" => {}
      },
      "Dental Sealants" => {
        "numerator" => { "With intact dental sealants (GPRA)" => [] },
        "denominator" => dental_sealants_denominator,
        "exclusion" => {}
      },
      "Topical Fluoride" => {
        "numerator" => { "With topical fluoride application (GPRA)" => [] },
        "denominator" => topical_fluoride_denominator,
        "exclusion" => {}
      },
      "Influenza 6 months-17" => {
        "numerator" => { "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" => [] },
        "denominator" => influenza_6mo_17_denominator,
        "exclusion" => {}
      },
      "Influenza" => {
        "numerator" => { "Documented Influenza IZ 18+ (GPRAMA)" => [] },
        "denominator" => influenza_18_denominator,
        "exclusion" => {}
      }
    }
    attach_patients!(report, name_by_hrn: name_by_hrn)
    report
  end

  def printed_name_for_parity(parity_id)
    patient = @population.patients.find { |entry| entry.parity_id == parity_id }
    raise "missing parity id #{parity_id}" unless patient

    patient.name[0, 23].strip
  end

  def default_name_by_hrn
    default_dfn_map.to_h do |parity_id, dfn|
      [ default_hrns.fetch(dfn), printed_name_for_parity(parity_id) ]
    end
  end

  def attach_patients!(report, name_by_hrn:)
    report.each_key do |measure_name|
      measure = report_measure_named(measure_name)
      entry = report.fetch(measure_name)
      entry["patients"] = patients_hash_for_measure(measure, entry, name_by_hrn)
    end
  end

  def report_measure_named(measure_name)
    case measure_name
    when "Good Glycemic Control" then REPORT::GOOD_GLYCEMIC_CONTROL
    when "Depression Screening 12-17" then REPORT::DEPRESSION_SCREENING_12_17
    else
      REPORT::MEASURES.find { |item| item.name == measure_name } ||
        raise("no REPORT measure for #{measure_name.inspect}")
    end
  end

  def default_denominator_for_parity(parity_id, name_by_hrn)
    hrn = default_hrns.fetch(default_dfn_map.fetch(parity_id))
    name_by_hrn.key?(hrn) ? [ hrn ] : []
  end

  def patients_hash_for_measure(measure, entry, name_by_hrn)
    code = measure.denominator_code
    hrns = []
    hrns.concat(Array(entry.fetch("denominator")).map(&:to_s))
    entry.fetch("numerator").each_value { |values| hrns.concat(Array(values).map(&:to_s)) }
    entry.fetch("exclusion").each_value { |values| hrns.concat(Array(values).map(&:to_s)) }
    hrns.uniq.select { |hrn| name_by_hrn.key?(hrn) }.to_h do |hrn|
      name = name_by_hrn.fetch(hrn)
      in_denom = Array(entry.fetch("denominator")).map(&:to_s).include?(hrn)
      denominators = in_denom ? [ code ] : []
      [ hrn, { "name" => name, "denominators" => denominators } ]
    end
  end

  def refute_file_changed
    assert_empty Dir.glob(File.join(@out_dir, "*.json"))
    assert_empty Dir.glob(File.join(@out_dir, "*.tmp.json"))
  end

  def assert_non_ascii_bgp_label_refused(label)
    twin = ClosableTwin.new
    order = []
    recorder = build_recorder(
      twin: twin,
      site_setup: ->(_twin) { order << :site_setup },
      seeder_for: lambda do |_twin|
        order << :seeder
        ReplaySeeder.new(default_dfn_map)
      end,
      report_for: lambda do |_twin|
        order << :report
        FakeReport.new(hrns: default_hrns, run_result: success_report)
      end,
      bgp_build_for: ->(_twin) { label }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_includes error.message, "bgp_build"
    assert_empty order
    assert_equal 1, twin.close_count
    refute_file_changed
  end

  def assert_wrong_bgp_version_refused(label, version_token)
    twin = ClosableTwin.new
    order = []
    path = RECORDER.path_for(@period, dir: @out_dir)
    original = "{ \"schema\": \"do not change\" }\n"
    File.write(path, original)
    before_entries = Dir.children(@out_dir).sort

    recorder = build_recorder(
      twin: twin,
      site_setup: ->(_twin) { order << :site_setup },
      seeder_for: lambda do |_twin|
        order << :seeder
        ReplaySeeder.new(default_dfn_map)
      end,
      report_for: lambda do |_twin|
        order << :report
        FakeReport.new(hrns: default_hrns, run_result: success_report)
      end,
      bgp_build_for: ->(_twin) { label }
    )
    error = assert_raises(ERROR) { recorder.record }
    assert_equal WRONG_CRS_MSG.call(version_token), error.message
    assert_empty order
    assert_equal 1, twin.close_count
    assert_equal original, File.read(path)
    assert_equal before_entries, Dir.children(@out_dir).sort
    assert_empty Dir.glob(File.join(@out_dir, "*.tmp.json"))
  end

  def assert_sorted_unique(ids)
    assert_equal ids.sort, ids
    assert_equal ids.uniq, ids
  end

  def duplicate_calls(calls)
    calls.map do |call|
      {
        parity_id: call.fetch(:parity_id),
        ref: call.fetch(:ref),
        method: call.fetch(:method),
        args: Marshal.load(Marshal.dump(call.fetch(:args)))
      }
    end
  end

  def with_stubbed_renderer(renderer)
    singleton = class << RENDERER; self; end
    original = RENDERER.method(:new)
    singleton.define_method(:new) { |*_args| renderer }
    yield
  ensure
    singleton.define_method(:new, original)
  end

  class ClosableTwin
    attr_reader :close_count

    def initialize
      @close_count = 0
    end

    def close
      @close_count += 1
    end
  end

  class OperatorTwin < ClosableTwin
    def as_operator
      yield self
    end
  end

  class HrnFailingReport
    def initialize(hrns, fail_dfn:, run_result:)
      @hrns = hrns
      @fail_dfn = fail_dfn
      @run_result = run_result
    end

    def hrn(dfn)
      raise REPORT::Error, "no health record number on the twin" if dfn == @fail_dfn

      @hrns.fetch(dfn)
    end

    def run(period:)
      @run_result
    end
  end

  class FakeReport
    def initialize(hrns:, run_result:)
      @hrns = hrns
      @run_result = run_result
    end

    def hrn(dfn)
      @hrns.fetch(dfn)
    end

    def run(period:)
      @run_result
    end
  end

  # Replays rendered calls from the seedable population with deterministic DFNs per parity id.
  class ReplaySeeder
    attr_reader :calls, :dfn_hrns

    def initialize(dfn_by_parity)
      @dfn_by_parity = dfn_by_parity.transform_keys(&:to_s)
      @calls = []
      @dfn_hrns = {}
      @visit_ien = 70_000
      @parity_by_id = RENDERER.new(POP.load(SEEDABLE_PATH)).render.each_with_object({}) do |call, acc|
        next unless call.fetch(:method) == :seed_patient

        acc[call.dig(:args, :id)] = call.fetch(:ref)
      end
    end

    def seed_patient(**args)
      @calls << [ :seed_patient, args ]
      parity_id = @parity_by_id.fetch(args.fetch(:id))
      dfn = @dfn_by_parity.fetch(parity_id)
      @dfn_hrns[dfn] = format("%06d", dfn)
      dfn
    end

    def seed_visit(**args)
      @calls << [ :seed_visit, args ]
      @visit_ien += 1
    end
  end

  # Replays rendered calls but returns a broken DFN for one parity id (gate-2 seed_patient checks).
  class BrokenReplaySeeder < ReplaySeeder
    def initialize(dfn_by_parity, broken_parity:, broken_result:)
      super(dfn_by_parity)
      @broken_parity = broken_parity
      @broken_result = broken_result
    end

    def seed_patient(**args)
      parity_id = @parity_by_id.fetch(args.fetch(:id))
      if parity_id == @broken_parity
        @calls << [ :seed_patient, args ]
        return @broken_result
      end

      super
    end
  end
end
