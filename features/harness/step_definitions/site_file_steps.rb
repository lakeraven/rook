# frozen_string_literal: true

# Steps for features/harness/site_file_order.feature (rook#200).

require "open3"
require_relative "../../../test/parity/support/rpc_fake_twin"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/community_taxonomy_setup"
module HarnessSiteFileWorld
  CUCUMBER_TAGS = '@site_file and not @wip'
  SITE_FILE_REFUSAL_REASON = "site file 90241.02 refused"
  FRESH_TWIN_RESET = "docker volume rm rpms-rpc_rpms-data"
  COMMUNITY_SETUP = ParityHarness::CommunityTaxonomySetup

  COMMUNITY_FIRST_FEATURES = [
    "features/harness/community_taxonomy.feature",
    "features/harness/crs_report.feature",
    "features/harness/crs_report_bp_depression.feature",
    "features/harness/a1c_seeding.feature"
  ].freeze

  CRS_FIRST_FEATURES = [
    "features/harness/crs_report.feature",
    "features/harness/crs_report_bp_depression.feature",
    "features/harness/a1c_seeding.feature",
    "features/harness/community_taxonomy.feature"
  ].freeze

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def prepare_site_file!(twin)
    require_relative "../../parity/support/site_file_setup"
    ParityHarness::SiteFileSetup.new(twin).run
  end

  def site_file_hook!(open_twin)
    twin = open_twin.call
    begin
      prepare_site_file!(twin)
    ensure
      twin.close if twin.respond_to?(:close)
    end
  end

  def repo_root
    File.expand_path("../../..", __dir__)
  end

  def run_harness_feature(relative_path)
    path = File.join(repo_root, relative_path)
    Open3.capture2e(ENV.to_h, "bundle", "exec", "cucumber", "--publish-quiet", "--tags", CUCUMBER_TAGS, path,
                    chdir: repo_root)
  end

  def cucumber_run_passed?(output, status)
    summary = output.match(/(\d+) scenarios \((.+)\)/)
    return false unless summary && status.success?

    total = summary[1].to_i
    detail = summary[2]
    return false unless total.positive?

    passed = detail.match(/\A(\d+) passed\z/)
    passed && passed[1].to_i == total
  end

  def twin_already_has_site_file_data?
    twin = ParityHarness::CrsTwin.from_env
    begin
      twin.as_operator do |cia|
        division_ien = cia.division[:ien].to_s
        site_present = RpmsRpc::DdrFileman.list_all(file: COMMUNITY_SETUP::SITE_FILE, fields: "@;.01", xref: "#")
          .any? { |entry| entry[:ien].to_s == division_ien }
        community_present = COMMUNITY_SETUP::COMMUNITIES.any? do |name|
          RpmsRpc::DdrFileman.list_all(file: COMMUNITY_SETUP::COMMUNITY_FILE, fields: "@;.01", part: name, xref: "B")
            .any? { |entry| entry[:pieces].first == name }
        end
        site_present || community_present
      end
    ensure
      twin.close
    end
  end
end
World(HarnessSiteFileWorld)

Before("@site_file") do
  next unless ParityHarness::CrsTwin.configured?

  ParityHarness::RpcDoubles.rpms_rpc!
  site_file_hook!(-> { ParityHarness::CrsTwin.from_env })
end

Given("a fresh twin") do
  unless ParityHarness::CrsTwin.configured?
    skip_this_scenario("set ROOK_RPMS_HOST (and the persona codes) to run live parity order checks")
  end
  ParityHarness::RpcDoubles.rpms_rpc!
  if twin_already_has_site_file_data?
    skip_this_scenario(
      "twin is not fresh (division site entry in #{COMMUNITY_SETUP::SITE_FILE} or a parity COMMUNITY entry " \
      "is already present); reset with #{HarnessSiteFileWorld::FRESH_TWIN_RESET} and rerun this scenario alone"
    )
  end
end

When("the community taxonomy scenarios run and then the CRS report scenarios run") do
  @cucumber_runs = HarnessSiteFileWorld::COMMUNITY_FIRST_FEATURES.map { |path| run_harness_feature(path) }
end

When("the CRS report scenarios run and then the community taxonomy scenarios run") do
  @cucumber_runs = HarnessSiteFileWorld::CRS_FIRST_FEATURES.map { |path| run_harness_feature(path) }
end

Then("every scenario passes") do
  @cucumber_runs.each do |output, status|
    harness_assert cucumber_run_passed?(output, status),
      "expected every scenario to pass:\n#{output}"
  end
end

Given("the site file 90241.02 cannot be written") do
  @site_file_twin = ParityHarness::RpcDoubles::FakeTwin.new
  @site_file_filer_base = nil
end

When("any live parity scenario starts") do
  @site_file_error = nil
  @site_file_skipped = nil
  ParityHarness::RpcDoubles.with_rpc_stubs(@site_file_twin, filer: lambda do |**kwargs|
    if kwargs.fetch(:rows).any? { |row| row[:file].to_s == "90241.02" }
      { success: false, iens: {}, errors: [ HarnessSiteFileWorld::SITE_FILE_REFUSAL_REASON ] }
    else
      @site_file_filer_base.call(**kwargs)
    end
  end) do |state|
    @site_file_filer_base = ParityHarness::RpcDoubles.default_filer(state)
    begin
      site_file_hook!(-> { @site_file_twin })
    rescue Cucumber::Core::Test::Result::Skipped => e
      @site_file_skipped = e
    rescue StandardError => e
      @site_file_error = e
    end
  end
end

Then(%(it fails with {string}, never a pass or a skip)) do |fragment|
  require_relative "../../parity/support/site_file_setup"
  harness_assert @site_file_skipped.nil?, "a site-file failure must not skip"
  harness_assert @site_file_error, "expected SiteFileSetup::Failed, got a normal return"
  harness_assert @site_file_error.is_a?(ParityHarness::SiteFileSetup::Failed),
    "expected SiteFileSetup::Failed, got #{@site_file_error.class}: #{@site_file_error.message}"
  harness_assert @site_file_error.message.include?(fragment),
    "expected message to include #{fragment.inspect}, got #{@site_file_error.message.inspect}"
  harness_assert @site_file_error.message.include?(HarnessSiteFileWorld::SITE_FILE_REFUSAL_REASON),
    "expected message to include underlying filer reason #{HarnessSiteFileWorld::SITE_FILE_REFUSAL_REASON.inspect}, got #{@site_file_error.message.inspect}"
end
