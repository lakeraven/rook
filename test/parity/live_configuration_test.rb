# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"
require_relative "../../features/parity/support/crs_twin"

# Pins the live twin configuration contract (rook#201): which variables turn
# live parity on, loud failure on partial config, and CLAUDE.md completeness.
class LiveConfigurationTest < Minitest::Test
  TWIN = ParityHarness::CrsTwin
  ROOT = File.expand_path("../..", __dir__)
  LIVE_VARIABLES = %w[
    ROOK_RPMS_HOST
    ROOK_RPMS_REGISTRATION_ACCESS
    ROOK_RPMS_REGISTRATION_VERIFY
    ROOK_RPMS_PROVIDER_ACCESS
    ROOK_RPMS_PROVIDER_VERIFY
    ROOK_RPMS_OPERATOR_ACCESS
    ROOK_RPMS_OPERATOR_VERIFY
  ].freeze
  TWIN_ENV_KEYS = (LIVE_VARIABLES + %w[
    ROOK_CRS_TWIN_CMD
    ROOK_RPMS_CIA_PORT
    ROOK_RPMS_BMX_PORT
  ]).freeze
  TWIN_CMD_ONLY = { "ROOK_CRS_TWIN_CMD" => "docker exec rpms-rpc-rpms-1" }.freeze
  CLAUDE_PATH = File.join(ROOT, "CLAUDE.md")
  TWIN_SECTION_HEADING = "## The CRS twin (parity runs)"
  FACTORY_HEADING = "## Factory seats"
  CONFIGURED_GUARD_SCAN_EXCLUSIONS = %w[
    features/parity/support/crs_twin.rb
    test/parity/crs_twin_test.rb
  ].freeze

  def setup
    @saved = TWIN_ENV_KEYS.to_h { |k| [ k, ENV.delete(k) ] }
  end

  def teardown
    @saved.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def test_live_variables_constant_matches_the_contract
    assert_equal LIVE_VARIABLES, TWIN::LIVE_VARIABLES
    assert_predicate TWIN::LIVE_VARIABLES, :frozen?
  end

  def test_missing_variables_lists_unset_live_variables_in_order_without_sockets
    LIVE_VARIABLES.each { |name| ENV[name] = "set" }
    assert_empty TWIN.missing_variables

    LIVE_VARIABLES.each { |name| ENV.delete(name) }
    assert_equal LIVE_VARIABLES, TWIN.missing_variables

    ENV["ROOK_RPMS_HOST"] = "  "
    ENV["ROOK_RPMS_PROVIDER_ACCESS"] = "ac"
    assert_equal LIVE_VARIABLES - %w[ROOK_RPMS_PROVIDER_ACCESS], TWIN.missing_variables
  end

  def test_requested_when_any_twin_variable_is_non_blank
    refute TWIN.requested?

    ENV["ROOK_CRS_TWIN_CMD"] = "docker exec rpms-rpc-rpms-1"
    assert TWIN.requested?

    TWIN_ENV_KEYS.each { |k| ENV.delete(k) }
    ENV["ROOK_RPMS_HOST"] = "twin.example.test"
    assert TWIN.requested?

    TWIN_ENV_KEYS.each { |k| ENV.delete(k) }
    ENV["ROOK_CRS_TWIN_CMD"] = "   "
    refute TWIN.requested?
  end

  def test_live_check_run_offline_and_unavailable_messages
    assert_equal :offline, TWIN.live_check

    LIVE_VARIABLES.each { |name| ENV[name] = "value" }
    assert_equal :run, TWIN.live_check

    TWIN_ENV_KEYS.each { |k| ENV.delete(k) }
    ENV["ROOK_CRS_TWIN_CMD"] = "docker exec rpms-rpc-rpms-1"

    error = assert_raises(TWIN::Unavailable) { TWIN.live_check }
    expected_lines = LIVE_VARIABLES.map { |name| "#{name} not set: live tests not run" }
    assert_equal expected_lines, error.message.lines(chomp: true)

    LIVE_VARIABLES.each { |name| ENV[name] = "value" }
    ENV.delete("ROOK_RPMS_OPERATOR_VERIFY")
    error = assert_raises(TWIN::Unavailable) { TWIN.live_check }
    assert_equal [ "ROOK_RPMS_OPERATOR_VERIFY not set: live tests not run" ], error.message.lines(chomp: true)
  end

  def test_claude_twin_section_documents_every_live_variable_and_vista_rpc_env
    section = claude_twin_section
    LIVE_VARIABLES.each do |name|
      assert_includes section, name, "CLAUDE.md twin section must name #{name}"
    end
    assert_match(/VISTA_RPC_ENV/i, section)
  end

  def test_claude_twin_section_documents_container_address_and_localhost_limitation
    section = claude_twin_section
    assert_match(/docker inspect.*IPAddress.*rpms-rpc-rpms-1/m, section)
    assert_match(/localhost|127\.0\.0\.1/i, section)
    assert_match(/9101|BMX/i, section, "must explain BMX on 9101 is not reachable via localhost")
  end

  def test_claude_twin_section_says_a_skip_is_not_a_pass
    assert_match(/a skip is not a pass/i, claude_twin_section)
  end

  def test_claude_twin_section_names_only_allowed_rook_variables
    section = claude_twin_section
    rook_names = section.scan(/\b(ROOK_[A-Z0-9_]+)\b/).flatten.uniq
    allowed = LIVE_VARIABLES + %w[ROOK_CRS_TWIN_CMD ROOK_CRS_TWIN_IMAGE ROOK_RPMS_CIA_PORT ROOK_RPMS_BMX_PORT]
    extra = rook_names - allowed
    assert_empty extra, "unexpected ROOK_ names in twin section: #{extra.join(', ')}"
  end

  def test_claude_parity_command_sets_every_live_variable_in_one_command
    section = claude_twin_section
    command_lines = section.lines.select do |line|
      line.match?(%r{bundle exec (cucumber features/(parity|harness)|rake test)})
    end
    refute_empty command_lines, "twin section must show a live command"
    command_lines.each do |line|
      LIVE_VARIABLES.each do |name|
        assert_includes line, "#{name}=", "live command must set #{name} in the same line: #{line.strip}"
      end
      assert_includes line, "VISTA_RPC_ENV=", "live command must set VISTA_RPC_ENV in the same line: #{line.strip}"
    end
  end

  def test_claude_documents_the_harness_live_command_and_that_parity_needs_driver_crs
    section = claude_twin_section
    harness_lines = section.lines.select { |line| line.match?(%r{bundle exec cucumber features/harness}) }
    assert_predicate harness_lines, :any?, "twin section must document bundle exec cucumber features/harness"

    section.lines.each do |line|
      next unless line.match?(%r{bundle exec cucumber features/parity})

      assert_match(/DRIVER=crs/, line,
                   "features/parity cucumber must set DRIVER=crs on the same line: #{line.strip}")
    end

    assert_match(/DRIVER=crs/, section, "twin section must mention DRIVER=crs")
  end

  def test_smoke_suite_with_only_twin_cmd_fails_loudly_with_zero_skips
    output, status = run_minitest_file("test/parity/crs_twin_smoke_test.rb", TWIN_CMD_ONLY)
    refute_predicate status, :success?, "partial config must not exit successfully:\n#{output}"
    assert_includes output, "ROOK_RPMS_HOST not set: live tests not run"
    assert_zero_skips_in_minitest_output(output)
  end

  def test_community_taxonomy_live_with_only_twin_cmd_fails_loudly_with_zero_skips
    output, status = run_minitest_file("test/parity/community_taxonomy_live_test.rb", TWIN_CMD_ONLY)
    refute_predicate status, :success?, "partial config must not exit successfully:\n#{output}"
    assert_includes output, "ROOK_RPMS_HOST not set: live tests not run"
    assert_zero_skips_in_minitest_output(output)
  end

  def test_smoke_suite_with_no_twin_variables_skips_with_not_a_pass_message
    output, status = run_minitest_file("test/parity/crs_twin_smoke_test.rb", {}, verbose: true)
    assert_predicate status, :success?, "offline run should exit successfully:\n#{output}"
    assert_match(/not a pass/i, output)
    assert_all_tests_skipped_in_minitest_output(output)
  end

  def test_community_taxonomy_live_with_no_twin_variables_skips_with_not_a_pass_message
    output, status = run_minitest_file("test/parity/community_taxonomy_live_test.rb", {}, verbose: true)
    assert_predicate status, :success?, "offline run should exit successfully:\n#{output}"
    assert_match(/not a pass/i, output)
    assert_all_tests_skipped_in_minitest_output(output)
  end

  def test_seeding_live_scenario_with_only_twin_cmd_fails_loudly
    output, status = run_cucumber_scenario(
      "features/harness/seeding.feature",
      "The live round trip still holds",
      TWIN_CMD_ONLY
    )
    refute_predicate status, :success?, "partial config must not exit successfully:\n#{output}"
    assert_includes output, "ROOK_RPMS_HOST not set: live tests not run"
  end

  def test_seeding_live_scenario_with_no_twin_variables_is_skipped
    output, status = run_cucumber_scenario(
      "features/harness/seeding.feature",
      "The live round trip still holds",
      {}
    )
    assert_predicate status, :success?, "offline scenario should exit successfully:\n#{output}"
    assert_match(/skipped|skip/i, output)
  end

  def test_community_taxonomy_live_scenario_with_only_twin_cmd_fails_loudly
    output, status = run_cucumber_scenario(
      "features/harness/community_taxonomy.feature",
      "The parity communities are in the taxonomy",
      TWIN_CMD_ONLY
    )
    refute_predicate status, :success?, "partial config must not exit successfully:\n#{output}"
    assert_includes output, "ROOK_RPMS_HOST not set: live tests not run"
  end

  def test_golden_master_complete_live_scenario_with_only_host_set_fails_loudly
    output, status = run_cucumber_scenario(
      "features/harness/golden_master_complete.feature",
      "The two remaining measures are recorded",
      { "ROOK_RPMS_HOST" => "twin.example.test" }
    )
    refute_predicate status, :success?, "partial config must not exit successfully:\n#{output}"
    assert_includes output, "ROOK_RPMS_REGISTRATION_ACCESS not set: live tests not run"
    assert_match(/Failing Scenarios:/, output)
  end

  def test_golden_master_complete_live_scenario_with_no_twin_variables_is_skipped
    output, status = run_cucumber_scenario(
      "features/harness/golden_master_complete.feature",
      "The two remaining measures are recorded",
      {}
    )
    assert_predicate status, :success?, "offline scenario should exit successfully:\n#{output}"
    assert_match(/skipped|skip/i, output)
  end

  def test_community_taxonomy_live_scenario_with_no_twin_variables_is_skipped
    output, status = run_cucumber_scenario(
      "features/harness/community_taxonomy.feature",
      "The parity communities are in the taxonomy",
      {}
    )
    assert_predicate status, :success?, "offline scenario should exit successfully:\n#{output}"
    assert_match(/skipped|skip/i, output)
  end

  def test_no_live_guard_calls_configured_directly
    twin_name = "CrsTwin"
    configured_query = [ "configured", "?" ].join
    configured_call = Regexp.new("#{Regexp.escape(twin_name)}\\.#{Regexp.escape(configured_query)}")

    offenses = []
    %w[test features].each do |root|
      Dir.glob(File.join(ROOT, root, "**", "*.rb")).sort.each do |absolute|
        relative = absolute.delete_prefix("#{ROOT}/")
        next if CONFIGURED_GUARD_SCAN_EXCLUSIONS.include?(relative)

        File.foreach(absolute, encoding: "UTF-8").with_index(1) do |line, line_number|
          next if line.match?(/\A\s*#/)

          offenses << "#{relative}:#{line_number}" if line.match?(configured_call)
        end
      end
    end

    message = "live guards must use CrsTwin.live_check (directly or through ParityHarness::LiveGate):\n" \
              "#{offenses.join("\n")}"
    assert_empty offenses, message
  end

  private

  def claude_twin_section
    doc = File.read(CLAUDE_PATH)
    start = doc.index(TWIN_SECTION_HEADING)
    finish = doc.index(FACTORY_HEADING, start)
    raise "missing #{TWIN_SECTION_HEADING} in CLAUDE.md" unless start
    raise "missing #{FACTORY_HEADING} after twin section" unless finish

    doc[start...finish]
  end

  def twin_isolated_env(overrides)
    env = ENV.to_h
    TWIN_ENV_KEYS.each { |key| env[key] = nil }
    overrides.each { |key, value| env[key] = value }
    env
  end

  def run_minitest_file(relative_path, overrides, verbose: false)
    args = [
      RbConfig.ruby,
      "-I#{File.join(ROOT, 'lib')}",
      "-I#{File.join(ROOT, 'test')}",
      File.join(ROOT, relative_path),
      "--seed", "1"
    ]
    args << "--verbose" if verbose
    Open3.capture2e(twin_isolated_env(overrides), *args)
  end

  def run_cucumber_scenario(relative_feature, scenario_name, overrides)
    Open3.capture2e(
      twin_isolated_env(overrides),
      "bundle", "exec", "cucumber",
      File.join(ROOT, relative_feature),
      "--name", scenario_name,
      "--publish-quiet"
    )
  end

  def minitest_summary(output)
    output[/(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips/]
  end

  def assert_zero_skips_in_minitest_output(output)
    summary = minitest_summary(output)
    assert summary, "no minitest summary in:\n#{output}"
    skips = summary.scan(/\d+/)[4].to_i
    assert_equal 0, skips, "partial config must not skip tests (#{summary})"
  end

  def assert_all_tests_skipped_in_minitest_output(output)
    summary = minitest_summary(output)
    assert summary, "no minitest summary in:\n#{output}"
    runs, _assertions, failures, errors, skips = summary.scan(/\d+/).map(&:to_i)
    assert_equal 0, failures
    assert_equal 0, errors
    assert_equal runs, skips, "every test must be skipped offline (#{summary})"
  end
end
