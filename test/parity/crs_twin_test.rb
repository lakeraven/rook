# frozen_string_literal: true

require "test_helper"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"

# ParityHarness::CrsTwin (rook#142) is the harness's handle on an RPMS twin
# through rpms-rpc's brokers — two personas, each a signed-on session — and
# nothing else: it cannot run or install M. Configuration is by environment
# so no machine is hardcoded:
#
#   ROOK_RPMS_HOST                      the twin's address; unset = no twin,
#                                       live tests skip
#   ROOK_RPMS_CIA_PORT                  CIA broker (default 9100)
#   ROOK_RPMS_BMX_PORT                  BMX broker (default 9101)
#   ROOK_RPMS_REGISTRATION_ACCESS/_VERIFY   the registration persona
#   ROOK_RPMS_PROVIDER_ACCESS/_VERIFY       the provider persona
#
# These tests open no socket: the persona scoping is checked with unconnected
# rpms-rpc client objects.
class CrsTwinTest < Minitest::Test
  TWIN = ParityHarness::CrsTwin
  ENV_KEYS = %w[ROOK_RPMS_HOST ROOK_RPMS_CIA_PORT ROOK_RPMS_BMX_PORT ROOK_RPMS_REGISTRATION_ACCESS
                ROOK_RPMS_REGISTRATION_VERIFY ROOK_RPMS_PROVIDER_ACCESS ROOK_RPMS_PROVIDER_VERIFY
                ROOK_CRS_TWIN_CMD ROOK_CRS_TWIN_GLD ROOK_CRS_TWIN_R].freeze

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

  def test_the_twin_offers_no_direct_mode_m
    %i[run_direct run_entry probe install_routine].each do |m|
      refute TWIN.method_defined?(m) || TWIN.private_method_defined?(m), "CrsTwin##{m} must not exist (#142: no direct-mode M)"
    end
    assert TWIN.method_defined?(:as_registration)
    assert TWIN.method_defined?(:as_provider)
  end

  def test_as_registration_scopes_the_cia_session_and_the_bmx_lookup_client
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/cia_client"
    require "rpms_rpc/bmx_client"
    reg_cia = RpmsRpc::CiaClient.new(host: "twin.example.test", port: 9100)
    reg_bmx = RpmsRpc::BmxClient.new(host: "twin.example.test", port: 9101)
    reg_bmx.define_singleton_method(:authenticated?) { true }
    prov_cia = RpmsRpc::CiaClient.new(host: "twin.example.test", port: 9100)

    twin = TWIN.new(registration_cia: reg_cia, registration_bmx: reg_bmx, provider_cia: prov_cia)

    yielded = nil
    twin.as_registration do |cia, bmx|
      yielded = [ cia, bmx ]
      assert_same reg_cia, RpmsRpc.client, "every rpms-rpc call in the block runs on the registration CIA session"
      assert_same reg_bmx, Fiber[:rpms_rpc_registration_lookup_client],
        "Registration.register's duplicate lookup runs on the BMX session (Registration.with_lookup_client)"
    end
    assert_equal [ reg_cia, reg_bmx ], yielded

    twin.as_provider do |cia|
      assert_same prov_cia, cia
      assert_same prov_cia, RpmsRpc.client
      assert_nil Fiber[:rpms_rpc_registration_lookup_client], "no registration lookup client leaks into clinical calls"
    end

    assert_nil RpmsRpc.scoped_client, "scopes restore when the block ends"
  end

  def test_scopes_restore_when_the_block_raises
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/cia_client"
    require "rpms_rpc/bmx_client"
    reg_bmx = RpmsRpc::BmxClient.new(host: "twin.example.test", port: 9101)
    reg_bmx.define_singleton_method(:authenticated?) { true }
    twin = TWIN.new(registration_cia: RpmsRpc::CiaClient.new(host: "twin.example.test", port: 9100),
                    registration_bmx: reg_bmx,
                    provider_cia: RpmsRpc::CiaClient.new(host: "twin.example.test", port: 9100))

    assert_raises(RuntimeError) { twin.as_provider { raise "boom" } }
    assert_nil RpmsRpc.scoped_client
    assert_raises(RuntimeError) { twin.as_registration { raise "boom" } }
    assert_nil RpmsRpc.scoped_client
    assert_nil Fiber[:rpms_rpc_registration_lookup_client]
  end
end
