# frozen_string_literal: true

require "test_helper"
require "digest"
require "fileutils"
require "json"
require "date"
require "yaml"
require_relative "../../features/parity/support/crs_report"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/seed_renderer"

class GoldenMasterRecorderTest < Minitest::Test
  RECORDER = ParityHarness::GoldenMasterRecorder
  ERROR = RECORDER::Error
  PREFIX = RECORDER::PREFIX
  NO_TWIN = RECORDER::NO_TWIN
  SCHEMA = RECORDER::SCHEMA
  GOLDEN_SCHEMA = "rook-crs-golden-master/1"
  REPORT = ParityHarness::CrsReport
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  SEEDABLE_PATH = File.expand_path("fixtures/seedable_population.yml", __dir__).freeze
  SHIPPED_PATH = POP::DEFAULT_PATH
  LIVE_VARIABLES = ParityHarness::CrsTwin::LIVE_VARIABLES
  TWIN_ENV_KEYS = ParityHarness::CrsTwin::REQUEST_VARIABLES
  TWIN_IMAGE = "registry.example.test/rook/openrpms:pin"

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
    expected = File.join(dir, "crs-v25-2025-01-01_2025-12-31.json")
    assert_equal expected, RECORDER.path_for(@period, dir: dir)
  end

  def test_path_for_uses_crs_v25_stem_and_default_dir
    dir = @out_dir
    period = Date.new(2026, 1, 1)..Date.new(2026, 12, 31)
    expected = File.join(dir, "crs-v25-2026-01-01_2026-12-31.json")
    assert_equal expected, RECORDER.path_for(period, dir: dir)
    assert_equal File.join(RECORDER::DEFAULT_DIR, "crs-v25-2026-01-01_2026-12-31.json"),
      RECORDER.path_for(period)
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
    report = FakeReport.new(
      hrns: seeder.dfn_hrns,
      run_result: success_report(
        glycemic_numerator: { "Poor Glycemic Control (GPRA)" => [ "880801", "999999" ] },
        glycemic_denominator: %w[880803 880801 880804 880802],
        bp_numerator: { "Controlled BP (GPRA)" => [ "880802" ] },
        bp_denominator: %w[880802 880804],
        depression_numerator: { "Documented Depression Screening (18+ UP) (GPRA)" => [] },
        depression_denominator: %w[880801]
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
        "BGP v25.1 Build 98"
      end,
      twin_opened: -> { order << :open }
    )

    path = recorder.record
    assert_equal RECORDER.path_for(@period, dir: @out_dir), path
    assert_equal 1, twin.close_count

    payload = JSON.parse(File.read(path))
    assert_equal GOLDEN_SCHEMA, payload.fetch("schema")
    assert_equal GOLDEN_SCHEMA, RECORDER::SCHEMA
    assert_equal(
      { "system" => "CRS", "bgp_build" => "BGP v25.1 Build 98", "twin_image" => TWIN_IMAGE },
      payload.fetch("source")
    )
    assert_equal File.expand_path(@population_path), payload.dig("population", "path")
    assert_equal RECORDER.population_hash(@population_path), payload.dig("population", "sha256")
    assert_equal({ "start" => "2025-01-01", "end" => "2025-12-31" }, payload.fetch("period"))

    glycemic = payload.dig("measures", "Diabetes: Glycemic Control")
    assert_equal %w[RP801], glycemic.dig("numerator", "Poor Glycemic Control (GPRA)")
    assert_equal %w[RP801 RP802 RP803 RP804], glycemic.fetch("denominator")
    assert_equal({}, glycemic.fetch("exclusion"))

    bp = payload.dig("measures", "Controlling High Blood Pressure - Million Hearts")
    assert_equal %w[RP802], bp.dig("numerator", "Controlled BP (GPRA)")
    assert_equal %w[RP802 RP804], bp.fetch("denominator")
    assert_equal({}, bp.fetch("exclusion"))

    depression = payload.dig("measures", "Depression Screening")
    assert_equal [], depression.dig("numerator", "Documented Depression Screening (18+ UP) (GPRA)")
    assert_equal %w[RP801], depression.fetch("denominator")
    assert_equal({}, depression.fetch("exclusion"))

    payload.fetch("measures").each_value do |measure|
      measure.fetch("numerator").each_value { |ids| assert_sorted_unique(ids) }
      assert_sorted_unique(measure.fetch("denominator"))
      measure.fetch("exclusion").each_value { |ids| assert_sorted_unique(ids) }
    end

    refute_includes payload.to_s, "patients"
    refute_match(/880\d{3}/, payload.to_s)
    assert path.end_with?(".json")
    assert File.read(path).end_with?("\n")
    assert_operator File.read(path), :include?, "\n  "
    assert_equal %i[open site_setup seeder report bgp], order.take(5)

    dfn_by_parity = hrn_map.transform_values(&:to_i)
    assert_equal expected_replay_calls(dfn_by_parity), seeder.calls
  end

  def test_population_label_is_repo_relative_inside_root_otherwise_absolute
    assert_equal "features/parity/population/population.yml", RECORDER.population_label(SHIPPED_PATH)
    assert_equal File.expand_path(@population_path), RECORDER.population_label(@population_path)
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
    shipped_copy = File.join(@out_dir, "shipped.yml")
    FileUtils.cp(SHIPPED_PATH, shipped_copy)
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
    assert_includes error.message, "RP001"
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
        FakeReport.new(hrns: seeder.dfn_hrns, run_result: success_report)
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

  def build_recorder(twin: nil, twin_source: nil, twin_image: TWIN_IMAGE, twin_opened: nil, **hooks)
    twin ||= ClosableTwin.new
    source = twin_source || lambda {
      twin_opened&.call
      twin
    }
    RECORDER.new(
      population_path: @population_path,
      out_dir: @out_dir,
      twin_image: twin_image,
      twin_source: source,
      site_setup: hooks.fetch(:site_setup, ->(_t) { }),
      seeder_for: hooks[:seeder_for] || ->(_t) { ReplaySeeder.new(default_dfn_map) },
      report_for: hooks[:report_for] || lambda { |_t|
        FakeReport.new(hrns: default_hrns, run_result: success_report)
      },
      bgp_build_for: hooks[:bgp_build_for] || ->(_t) { "BGP v25.1 Build 98" }
    )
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
    glycemic_denominator: [],
    bp_numerator: { "Controlled BP (GPRA)" => [] },
    bp_denominator: [],
    depression_numerator: { "Documented Depression Screening (18+ UP) (GPRA)" => [] },
    depression_denominator: []
  )
    {
      "Diabetes: Glycemic Control" => {
        "numerator" => glycemic_numerator,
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
      }
    }
  end

  def refute_file_changed
    assert_empty Dir.glob(File.join(@out_dir, "*.json"))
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
end
