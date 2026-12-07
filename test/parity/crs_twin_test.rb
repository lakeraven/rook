# frozen_string_literal: true

require "test_helper"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"

# ParityHarness::CrsTwin (rook#142) is the harness's handle on an RPMS twin
# through rpms-rpc's brokers — three personas, each a signed-on session — and
# nothing else: it cannot run or install M. Configuration is by environment
# so no machine is hardcoded:
#
#   ROOK_RPMS_HOST                      the twin's address. Live runs need
#                                       every variable CLAUDE.md lists, a
#                                       partial set fails naming the missing
#                                       ones, and none set skips
#   ROOK_RPMS_CIA_PORT                  CIA broker (default 9100)
#   ROOK_RPMS_BMX_PORT                  BMX broker (default 9101)
#   ROOK_RPMS_REGISTRATION_ACCESS/_VERIFY   the registration persona (CIA + BMX)
#   ROOK_RPMS_PROVIDER_ACCESS/_VERIFY       the provider persona (CIA)
#   ROOK_RPMS_OPERATOR_ACCESS/_VERIFY       the operator persona (CIA) — the
#                                           only holder of BGPGRPC on these
#                                           images (openrpms#1306), so the CRS
#                                           RPCs run as the operator, over CIA
#
# These tests open no socket: the persona scoping is checked with unconnected
# rpms-rpc client objects.
class CrsTwinTest < Minitest::Test
  TWIN = ParityHarness::CrsTwin
  ENV_KEYS = %w[ROOK_RPMS_HOST ROOK_RPMS_CIA_PORT ROOK_RPMS_BMX_PORT ROOK_RPMS_REGISTRATION_ACCESS
                ROOK_RPMS_REGISTRATION_VERIFY ROOK_RPMS_PROVIDER_ACCESS ROOK_RPMS_PROVIDER_VERIFY
                ROOK_RPMS_OPERATOR_ACCESS ROOK_RPMS_OPERATOR_VERIFY
                ROOK_CRS_TWIN_CMD ROOK_CRS_TWIN_GLD ROOK_CRS_TWIN_R].freeze
  PERSONA_CODES = { registration: %w[ROOK_RPMS_REGISTRATION_ACCESS ROOK_RPMS_REGISTRATION_VERIFY],
                    provider: %w[ROOK_RPMS_PROVIDER_ACCESS ROOK_RPMS_PROVIDER_VERIFY],
                    operator: %w[ROOK_RPMS_OPERATOR_ACCESS ROOK_RPMS_OPERATOR_VERIFY] }.freeze

  def setup
    @saved = ENV_KEYS.to_h { |k| [ k, ENV.delete(k) ] }
  end

  def teardown
    @saved.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def test_unconfigured_without_a_host_and_from_env_then_raises_unavailable
    refute TWIN.configured?
    assert_raises(TWIN::Unavailable) { TWIN.from_env }

    ENV["ROOK_CRS_TWIN_CMD"] = "docker exec some-container"
    refute TWIN.configured?, "a shell into the twin is not a twin: the harness no longer runs anything inside it"
  end

  def test_configured_by_the_rpc_host
    ENV["ROOK_RPMS_HOST"] = "twin.example.test"

    assert TWIN.configured?
  end

  # The three personas' codes, read without opening a socket:
  # CrsTwin.credentials_from_env => { registration: [ac, vc], provider: [ac, vc],
  # operator: [ac, vc] }. A missing variable raises Unavailable naming it, so a
  # half-configured twin never signs on as the wrong user.
  def test_every_persona_takes_its_codes_from_the_environment
    ENV["ROOK_RPMS_HOST"] = "twin.example.test"
    PERSONA_CODES.each_value { |(access, verify)| ENV[access] = "#{access}-ac"; ENV[verify] = "#{verify}-vc" }

    credentials = TWIN.credentials_from_env

    assert_equal %i[operator provider registration], credentials.keys.sort
    PERSONA_CODES.each do |persona, (access, verify)|
      assert_equal [ "#{access}-ac", "#{verify}-vc" ], credentials[persona], "#{persona} reads #{access}/#{verify}"
    end
  end

  def test_a_missing_operator_code_is_unavailable_by_name
    ENV["ROOK_RPMS_HOST"] = "twin.example.test"
    PERSONA_CODES.each_value { |(access, verify)| ENV[access] = "ac"; ENV[verify] = "vc" }
    ENV.delete("ROOK_RPMS_OPERATOR_VERIFY")

    error = assert_raises(TWIN::Unavailable) { TWIN.credentials_from_env }
    assert_match(/ROOK_RPMS_OPERATOR_VERIFY/, error.message, "the operator (BGPGRPC holder, openrpms#1306) is not optional")

    ENV["ROOK_RPMS_OPERATOR_VERIFY"] = "vc"
    ENV.delete("ROOK_RPMS_PROVIDER_ACCESS")
    error = assert_raises(TWIN::Unavailable) { TWIN.credentials_from_env }
    assert_match(/ROOK_RPMS_PROVIDER_ACCESS/, error.message)
  end

  def test_the_twin_offers_no_direct_mode_m
    %i[run_direct run_entry probe install_routine].each do |m|
      refute TWIN.method_defined?(m) || TWIN.private_method_defined?(m), "CrsTwin##{m} must not exist (#142: no direct-mode M)"
    end
    assert TWIN.method_defined?(:as_registration)
    assert TWIN.method_defined?(:as_provider)
    assert TWIN.method_defined?(:as_operator), "CRS runs as the operator, the BGPGRPC holder (openrpms#1306)"
  end

  def test_each_persona_scopes_its_own_cia_session_and_registration_adds_the_bmx_lookup_client
    twin = unconnected_twin

    yielded = nil
    twin.as_registration do |cia, bmx|
      yielded = [ cia, bmx ]
      assert_same @reg_cia, RpmsRpc.client, "every rpms-rpc call in the block runs on the registration CIA session"
      assert_same @reg_bmx, Fiber[:rpms_rpc_registration_lookup_client],
        "Registration.register's duplicate lookup runs on the BMX session (Registration.with_lookup_client)"
    end
    assert_equal [ @reg_cia, @reg_bmx ], yielded

    twin.as_provider do |cia|
      assert_same @prov_cia, cia
      assert_same @prov_cia, RpmsRpc.client
      assert_nil Fiber[:rpms_rpc_registration_lookup_client], "no registration lookup client leaks into clinical calls"
    end

    twin.as_operator do |cia|
      assert_same @op_cia, cia
      assert_kind_of RpmsRpc::CiaClient, cia, "the BGPG RPCs go over CIA, not BMX"
      assert_same @op_cia, RpmsRpc.client, "CRS calls in the block run on the operator CIA session"
      refute_same @prov_cia, RpmsRpc.client, "the operator is not the provider: only the operator holds BGPGRPC"
      assert_nil Fiber[:rpms_rpc_registration_lookup_client]
    end

    assert_nil RpmsRpc.scoped_client, "scopes restore when the block ends"
  end

  def test_scopes_restore_when_the_block_raises
    twin = unconnected_twin

    assert_raises(RuntimeError) { twin.as_provider { raise "boom" } }
    assert_nil RpmsRpc.scoped_client
    assert_raises(RuntimeError) { twin.as_operator { raise "boom" } }
    assert_nil RpmsRpc.scoped_client
    assert_raises(RuntimeError) { twin.as_registration { raise "boom" } }
    assert_nil RpmsRpc.scoped_client
    assert_nil Fiber[:rpms_rpc_registration_lookup_client]
  end

  private

  # A CrsTwin over three unconnected rpms-rpc client objects: the constructor
  # takes the sessions from_env would have built and signed on.
  def unconnected_twin
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/cia_client"
    require "rpms_rpc/bmx_client"
    @reg_cia = RpmsRpc::CiaClient.new(host: "twin.example.test", port: 9100)
    @reg_bmx = RpmsRpc::BmxClient.new(host: "twin.example.test", port: 9101)
    @reg_bmx.define_singleton_method(:authenticated?) { true }
    @prov_cia = RpmsRpc::CiaClient.new(host: "twin.example.test", port: 9100)
    @op_cia = RpmsRpc::CiaClient.new(host: "twin.example.test", port: 9100)

    TWIN.new(registration_cia: @reg_cia, registration_bmx: @reg_bmx, provider_cia: @prov_cia, operator_cia: @op_cia)
  end
end
