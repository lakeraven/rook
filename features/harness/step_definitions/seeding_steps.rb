# frozen_string_literal: true

# Steps for features/harness/seeding.feature (rook#142). The seeder is driven
# against ParityHarness::RpcDoubles — a recording twin double and stubs at the
# rpms-rpc module boundary — so the scenarios prove the PATH every write
# takes, with no twin. The live scenario runs the minitest smoke suite in a
# subprocess against the configured twin.

require "date"
require "open3"
require "rbconfig"
require_relative "../../../test/parity/support/rpc_fake_twin"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/fileman_seeder"

module HarnessSeedingWorld
  SUPPORT_DIR = File.expand_path("../../parity/support", __dir__)
  WRITE_APIS = %i[register save add].freeze
  M_SIGNS = [ /yottadb/i, /\^DIE\b/, /\^DIC\b/, /\^DIQ\b/, /\^XLFDT/, /\^BGPXDU/, /IO\.popen/, /\bHALT\b/, /ydb_gbldir/ ].freeze

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def twin = (@twin ||= ParityHarness::RpcDoubles::FakeTwin.new)
  def seeder = (@seeder ||= ParityHarness::FilemanSeeder.new(twin))
  def stubbed(answers = {}, &) = ParityHarness::RpcDoubles.with_rpc_stubs(twin, answers, &)
end
World(HarnessSeedingWorld)

# -- Scenario: Seeding goes through RPCs --------------------------------------

When("the harness seeds a patient, visit, purpose of visit and problem") do
  stubbed do
    dfn = seeder.seed_patient(id: "BDD1", sex: "F", dob: Date.new(1975, 7, 1), community: "EXAMPLE TOWN")
    visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "01")
    @pov = seeder.seed_pov(visit_ien: visit, dfn: dfn, icd_code: "E11.9", snomed_ct: "44054006")
    @problem = seeder.seed_problem(
      dfn: dfn, icd_code: "I10", snomed_ct: "38341003", status: "Chronic", entered: Date.new(2019, 6, 1)
    )
  end
end

Then("every write is an RPC sent through rpms-rpc") do
  writes = twin.calls.select { |c| HarnessSeedingWorld::WRITE_APIS.include?(c.api) }
  harness_assert writes.map(&:api) == %i[register save save add],
    "expected Registration.register, Encounter.save (visit), Encounter.save (POV), Problem.add; got #{writes.map(&:api).inspect}"
  harness_assert writes.first.persona == :registration, "the registration write must run as the registration persona"
  harness_assert writes.drop(1).all? { |c| c.persona == :provider }, "clinical writes must run as the provider persona"
  harness_assert @pov.is_a?(Hash) && @pov[:problem_ien].to_i.positive?,
    "the POV's problem-list link must be reported (BEHOENPC files or reuses the problem)"
  harness_assert @problem.to_i.positive?, "Problem.add's ien must be returned"
end

Then("no M routine is written to the twin") do
  harness_assert !Dir.exist?(File.join(HarnessSeedingWorld::SUPPORT_DIR, "m")), "features/parity/support/m must not exist"
  harness_assert !ParityHarness::CrsTwin.method_defined?(:install_routine), "CrsTwin must not be able to install a routine"
  harness_assert twin.calls.none? { |c| c.args.flatten.grep(/ROOKSEED|\.m\z/).any? }, "no call names a routine"
end

Then("no direct-mode M runs") do
  %i[run_direct run_entry probe].each do |m|
    harness_assert !ParityHarness::CrsTwin.method_defined?(m) && !ParityHarness::CrsTwin.private_method_defined?(m),
      "CrsTwin##{m} is a direct-mode path"
  end
  Dir[File.join(HarnessSeedingWorld::SUPPORT_DIR, "*.rb")].each do |path|
    source = File.read(path).gsub(/^\s*#.*$/, "")
    HarnessSeedingWorld::M_SIGNS.each do |sign|
      harness_assert !source.match?(sign), "#{File.basename(path)} carries direct-mode M (#{sign.source})"
    end
  end
end

# -- Scenario: The live round trip still holds --------------------------------

Given("a configured RPMS twin") do
  skip_this_scenario("set ROOK_RPMS_HOST and the persona codes to run the live round trip") unless ParityHarness::CrsTwin.configured?
end

When("the CRS twin smoke suite runs") do
  root = File.expand_path("../../..", __dir__)
  @smoke_output, @smoke_status = Open3.capture2e(
    RbConfig.ruby, "-I#{File.join(root, 'lib')}", "-I#{File.join(root, 'test')}",
    File.join(root, "test/parity/crs_twin_smoke_test.rb"), "--seed", "1"
  )
end

Then("the seeding round trip passes") do
  summary = @smoke_output[/(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips/]
  harness_assert summary, "no minitest summary in:\n#{@smoke_output}"
  runs, _assertions, failures, errors, skips = summary.scan(/\d+/).map(&:to_i)
  harness_assert @smoke_status.success? && failures.zero? && errors.zero?, "smoke suite failed:\n#{@smoke_output}"
  harness_assert runs.positive? && skips.zero?, "a configured twin must run every smoke check (#{summary})"
  harness_assert @smoke_output.include?("rpc_seeding_round_trip") || runs >= 6, "the round trip must be among the checks run"
end

# -- Scenario: A failed lookup writes nothing ---------------------------------

# The twin's ICD DIAGNOSIS (#80) carries ZZZ.999 and not ZZZ.99 (the double
# mirrors that), so the unknown code must be caught by an exact-match lookup
# BEFORE the save: BEHOENPC SAVE would otherwise file the SNOMED concept's own
# code and ignore the one sent.
When("a seed names an unknown community or ICD code") do
  @rejections = []
  stubbed do |state|
    @fileman = state[:fileman]
    begin
      seeder.seed_patient(id: "NEG1", sex: "F", dob: Date.new(1975, 7, 1), community: "ZZ NO SUCH COMMUNITY")
    rescue ParityHarness::FilemanSeeder::SeedRejected => e
      @rejections << e
    end
    dfn = seeder.seed_patient(id: "NEG2", sex: "F", dob: Date.new(1975, 7, 1))
    visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "01")
    begin
      seeder.seed_pov(visit_ien: visit, dfn: dfn, icd_code: "ZZZ.99", snomed_ct: "44054006")
    rescue ParityHarness::FilemanSeeder::SeedRejected => e
      @rejections << e
    end
  end
end

Then("SeedRejected is raised") do
  harness_assert @rejections.size == 2, "both the unknown community and the unknown ICD must raise SeedRejected (got #{@rejections.size})"
  harness_assert @rejections.first.message.include?("ZZ NO SUCH COMMUNITY"), "the rejection names the unknown community"
  harness_assert @rejections.last.message.include?("ZZZ.99"), "the rejection names the unknown ICD code"
end

Then("no record is filed for that seed") do
  registered = twin.calls_to(:register).map { |c| c.args.first[:name] }
  harness_assert registered == [ "ZZROOKPARITY,NEG2" ], "only the valid seed may reach Registration.register; got #{registered.inspect}"
  harness_assert @fileman["2"].values.none? { |f| f[".01"] == "ZZROOKPARITY,NEG1" }, "no PATIENT entry for the rejected seed"
  pov_saves = twin.calls_to(:save).select { |c| Array(c.kwargs[:diagnoses]).any? }
  harness_assert pov_saves.empty?, "the unknown ICD must be refused by the #80 lookup before any POV save is sent"
  harness_assert twin.calls.any? { |c| %i[list_all lister].include?(c.api) && c.kwargs[:file].to_s == "80" },
    "the ICD code is checked in ICD DIAGNOSIS (#80) through rpms-rpc"
  harness_assert twin.calls_to(:add).empty?, "nothing is filed after the rejection"
end
