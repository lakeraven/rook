# frozen_string_literal: true

# Steps for features/harness/a1c_seeding.feature (rook#189).

require "time"
require_relative "../../../test/parity/support/rpc_fake_twin"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/lab_taxonomy_setup"
require_relative "../../parity/support/fileman_seeder"

module HarnessLabTaxonomyWorld
  SETUP = ParityHarness::LabTaxonomySetup
  TEST_NAME = SETUP::TEST_NAME
  TAXONOMY_NAME = SETUP::TAXONOMY_NAME
  LOINC = SETUP::LOINC
  TAXONOMY_FILE = "9002228"
  MEMBER_FILE = "9002228.02101"
  LAB_FILE = "60"
  SEED_VALUE = "10"
  RESULTED = Time.new(2025, 5, 1, 9, 0, 0)

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def live_twin? = ParityHarness::CrsTwin.live_check == :run

  def parity_twin
    @parity_twin ||= live_twin? ? ParityHarness::CrsTwin.from_env : ParityHarness::RpcDoubles::FakeTwin.new
  end

  def lab_operator_read
    if @fileman
      answers = {
        list_all: ParityHarness::RpcDoubles.default_list_all(@fileman),
        lister: ParityHarness::RpcDoubles.default_lister(@fileman),
        gets_entry: ParityHarness::RpcDoubles.default_gets_entry(@fileman)
      }
      ParityHarness::RpcDoubles.with_rpc_stubs(parity_twin, answers) { yield }
    else
      parity_twin.as_operator { yield }
    end
  end

  def taxonomy_ien_for_a1c
    ien = nil
    lab_operator_read do
      rows = RpmsRpc::DdrFileman.list_all(file: TAXONOMY_FILE, fields: "@;.01", part: TAXONOMY_NAME, xref: "B")
        .select { |e| e[:pieces].first == TAXONOMY_NAME }
      harness_assert rows.size == 1, "expected exactly one LAB TAXONOMY #{TAXONOMY_NAME.inspect}, got #{rows.size}"
      ien = rows.first[:ien].to_i
    end
    ien
  end

  def harness_a1c_test_members_in_taxonomy
    tax_ien = taxonomy_ien_for_a1c
    members = []
    lab_operator_read do
      rows = RpmsRpc::DdrFileman.list_all(file: MEMBER_FILE, fields: "@;.01", iens: ",#{tax_ien},", xref: "#")
      rows.each do |entry|
        test_ien = entry[:pieces].first.to_s
        got = RpmsRpc::DdrFileman.gets_entry(file: LAB_FILE, iens: "#{test_ien},", fields: ".01", flags: "I")
        name = got.dig(:fields, ".01", :internal).to_s
        members << name if name == TEST_NAME
      end
    end
    members
  end
end
World(HarnessLabTaxonomyWorld)

When("harness lab setup runs twice") do
  twin = parity_twin
  ParityHarness::RpcDoubles.rpms_rpc! if live_twin?
  if twin.is_a?(ParityHarness::RpcDoubles::FakeTwin)
    ParityHarness::RpcDoubles.with_rpc_stubs(twin) do |state|
      @fileman = state[:fileman]
      setup = HarnessLabTaxonomyWorld::SETUP.new(twin)
      @first_lab_report = setup.run
      filer_before = twin.calls_to(:filer).size
      @second_lab_report = setup.run
      @lab_filer_delta = twin.calls_to(:filer).size - filer_before
    end
  else
    @fileman = nil
    setup = HarnessLabTaxonomyWorld::SETUP.new(twin)
    @first_lab_report = setup.run
    @second_lab_report = setup.run
    @lab_filer_delta = 0
  end
end

Then("exactly one ZZROOKPARITY HGB A1C test is in the A1c taxonomy") do
  if parity_twin.is_a?(ParityHarness::RpcDoubles::FakeTwin)
    harness_assert @lab_filer_delta.zero?, "a second lab setup run must send no filer calls on the double"
  end
  harness_assert !@second_lab_report[:created][:test], "a second run must not file the laboratory test"
  harness_assert !@second_lab_report[:created][:member], "a second run must not file a taxonomy member"
  harness_assert @first_lab_report[:test_ien] == @second_lab_report[:test_ien],
    "test ien must be unchanged after a second setup run"

  members = harness_a1c_test_members_in_taxonomy
  harness_assert members.size == 1,
    "expected exactly one #{HarnessLabTaxonomyWorld::TEST_NAME} in #{HarnessLabTaxonomyWorld::TAXONOMY_NAME}, got #{members.size} (#{members.inspect})"
end

Given("the twin files a different value than the one sent") do
  twin = parity_twin
  ParityHarness::RpcDoubles.rpms_rpc! if live_twin?
  @seed_error = nil
  if twin.is_a?(ParityHarness::RpcDoubles::FakeTwin)
    ParityHarness::RpcDoubles.with_rpc_stubs(twin) do |state|
      ParityHarness::RpcDoubles.spoof_vlab_results!(state, "9")
      @fileman = state[:fileman]
      HarnessLabTaxonomyWorld::SETUP.new(twin).run
      seeder = ParityHarness::FilemanSeeder.new(twin)
      dfn = seeder.seed_patient(id: "RJ1", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      begin
        seeder.seed_lab(
          visit_ien: visit, dfn: dfn,
          loinc: HarnessLabTaxonomyWorld::LOINC,
          value: HarnessLabTaxonomyWorld::SEED_VALUE,
          resulted: HarnessLabTaxonomyWorld::RESULTED
        )
      rescue ParityHarness::FilemanSeeder::SeedRejected => e
        @seed_error = e
      end
    end
  else
    skip_this_scenario("live twin read-back spoof is exercised on the RPC double only")
  end
end

Then("seeding raises SeedRejected naming the lab") do
  harness_assert @seed_error.is_a?(ParityHarness::FilemanSeeder::SeedRejected),
    "expected SeedRejected, got #{@seed_error.inspect}"
  msg = @seed_error.message
  harness_assert msg.include?(HarnessLabTaxonomyWorld::TEST_NAME) || msg.include?(HarnessLabTaxonomyWorld::LOINC),
    "error must name the lab (#{HarnessLabTaxonomyWorld::TEST_NAME} or #{HarnessLabTaxonomyWorld::LOINC}): #{msg}"
end
