# frozen_string_literal: true

# Steps for features/harness/live_setup.feature (rook#201).

require "open3"
require "rbconfig"
require_relative "../../parity/support/crs_twin"

module HarnessLiveSetupWorld
  ROOT = File.expand_path("../../..", __dir__)
  CLAUDE_PATH = File.join(ROOT, "CLAUDE.md")
  TWIN_SECTION_HEADING = "## The CRS twin (parity runs)"
  FACTORY_HEADING = "## Factory seats"
  LIVE_VARIABLES = ParityHarness::CrsTwin::LIVE_VARIABLES
  TWIN_ENV_KEYS = (LIVE_VARIABLES + %w[
    ROOK_CRS_TWIN_CMD
    ROOK_RPMS_CIA_PORT
    ROOK_RPMS_BMX_PORT
  ]).freeze
  LIVE_MINITESTS = %w[
    test/parity/crs_twin_smoke_test.rb
    test/parity/community_taxonomy_live_test.rb
  ].freeze

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def claude_twin_section
    doc = File.read(CLAUDE_PATH)
    start = doc.index(TWIN_SECTION_HEADING)
    finish = doc.index(FACTORY_HEADING, start)
    harness_assert start, "missing #{TWIN_SECTION_HEADING} in CLAUDE.md"
    harness_assert finish, "missing #{FACTORY_HEADING} after twin section"
    doc[start...finish]
  end

  def claude_listed_twin_variables
    section = claude_twin_section
    names = LIVE_VARIABLES.select { |name| section.include?(name) }
    names << "ROOK_CRS_TWIN_CMD" if section.include?("ROOK_CRS_TWIN_CMD")
    names << "VISTA_RPC_ENV" if section.match?(/VISTA_RPC_ENV/i)
    names
  end

  def twin_isolated_env(overrides)
    env = ENV.to_h
    TWIN_ENV_KEYS.each { |key| env[key] = nil }
    overrides.each { |key, value| env[key] = value }
    env
  end
end
World(HarnessLiveSetupWorld)

Given("a twin started as CLAUDE.md describes") do
  unless ParityHarness::CrsTwin.requested?
    skip_this_scenario("no twin requested: a skip is not a pass")
  end
  missing = ParityHarness::CrsTwin.missing_variables
  harness_assert missing.empty?, missing.map { |name| "#{name} not set: live tests not run" }.join("\n")
end

When("the live parity tests are run with exactly the variables CLAUDE.md lists") do
  listed = claude_listed_twin_variables
  HarnessLiveSetupWorld::LIVE_VARIABLES.each do |name|
    harness_assert listed.include?(name), "CLAUDE.md must list #{name} in the twin section"
    harness_assert ENV[name].to_s.strip != "", "#{name} must be set for a live run started as documented"
  end
  harness_assert listed.any? { |name| name == "VISTA_RPC_ENV" }, "CLAUDE.md must list VISTA_RPC_ENV in the twin section"
  harness_assert ENV["VISTA_RPC_ENV"].to_s.strip != "", "VISTA_RPC_ENV must be set for a live run started as documented"

  env = twin_isolated_env({})
  (HarnessLiveSetupWorld::LIVE_VARIABLES + %w[VISTA_RPC_ENV]).each do |name|
    env[name] = ENV.fetch(name)
  end
  env["ROOK_CRS_TWIN_CMD"] = ENV["ROOK_CRS_TWIN_CMD"] if ENV["ROOK_CRS_TWIN_CMD"].to_s.strip != ""
  %w[ROOK_RPMS_CIA_PORT ROOK_RPMS_BMX_PORT].each do |name|
    env[name] = ENV.fetch(name) if ENV[name].to_s.strip != ""
  end

  @live_run_results = HarnessLiveSetupWorld::LIVE_MINITESTS.map do |relative_path|
    output, status = Open3.capture2e(
      env,
      RbConfig.ruby,
      "-I#{File.join(HarnessLiveSetupWorld::ROOT, 'lib')}",
      "-I#{File.join(HarnessLiveSetupWorld::ROOT, 'test')}",
      File.join(HarnessLiveSetupWorld::ROOT, relative_path),
      "--seed", "1"
    )
    { path: relative_path, output: output, status: status }
  end
end

Then("no live test is skipped for missing configuration") do
  @live_run_results.each do |result|
    summary = result[:output][/(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips/]
    harness_assert summary, "no minitest summary in #{result[:path]}:\n#{result[:output]}"
    runs, _assertions, failures, errors, skips = summary.scan(/\d+/).map(&:to_i)
    harness_assert result[:status].success? && failures.zero? && errors.zero?,
      "#{result[:path]} failed:\n#{result[:output]}"
    harness_assert runs.positive? && skips.zero?,
      "#{result[:path]} must run live checks without configuration skips (#{summary})"
  end
end

Given("ROOK_CRS_TWIN_CMD is set and ROOK_RPMS_HOST is not") do
  @partial_env = twin_isolated_env("ROOK_CRS_TWIN_CMD" => "docker exec rpms-rpc-rpms-1")
end

When("the live parity tests run") do
  @partial_run_outputs = HarnessLiveSetupWorld::LIVE_MINITESTS.map do |relative_path|
    output, status = Open3.capture2e(
      @partial_env,
      RbConfig.ruby,
      "-I#{File.join(HarnessLiveSetupWorld::ROOT, 'lib')}",
      "-I#{File.join(HarnessLiveSetupWorld::ROOT, 'test')}",
      File.join(HarnessLiveSetupWorld::ROOT, relative_path),
      "--seed", "1"
    )
    { path: relative_path, output: output, status: status }
  end
end

Then("the run reports {string}") do |expected_line|
  @partial_run_outputs.each do |result|
    harness_assert !result[:status].success?, "#{result[:path]} must not pass with partial twin configuration"
    harness_assert result[:output].include?(expected_line),
      "expected #{expected_line.inspect} in #{result[:path]} output:\n#{result[:output]}"
    summary = result[:output][/(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips/]
    if summary
      skips = summary.scan(/\d+/)[4].to_i
      harness_assert skips.zero?, "#{result[:path]} must not skip when twin was requested (#{summary})"
    end
  end
end
