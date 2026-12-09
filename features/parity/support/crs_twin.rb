# frozen_string_literal: true

require "rpms_rpc"
require "rpms_rpc/cia_client"
require "rpms_rpc/bmx_client"

# Handle on the CRS parity oracle (#99, rook#142): a live RPMS twin carrying
# CRS 26.0 (IHS CLINICAL REPORTING 26.0), reached through rpms-rpc's brokers
# and nothing else. It cannot run or install M: the harness authors none, and
# every write is an RPC the seeder sends through rpms-rpc.
#
# Three personas, each a signed-on session. Configuration is by environment —
# the harness never hardcodes a machine:
#
#   ROOK_RPMS_HOST                          the twin's address. Live tests run
#                                           only when this and every persona
#                                           code are set. None of them set:
#                                           the live tests skip, and a skip
#                                           is not a pass. Some set:
#                                           Unavailable names each missing
#                                           one. ROOK_CRS_TWIN_CMD alone is
#                                           not a twin.
#   ROOK_RPMS_CIA_PORT                      CIA broker (default 9100)
#   ROOK_RPMS_BMX_PORT                      BMX broker (default 9101)
#   ROOK_RPMS_REGISTRATION_ACCESS/_VERIFY   registration persona (CIA + BMX)
#   ROOK_RPMS_PROVIDER_ACCESS/_VERIFY       provider persona (CIA)
#   ROOK_RPMS_OPERATOR_ACCESS/_VERIFY       operator persona (CIA): the only
#                                           holder of BGPGRPC on these images
#                                           (openrpms#1306), so the CRS RPCs
#                                           run as the operator, over CIA
#
# Registration's duplicate lookup cannot be verified over CIA (rpms-rpc#609),
# so the registration persona also signs on over BMX as the same user.
module ParityHarness
  class CrsTwin
    class Unavailable < StandardError; end

    PERSONAS = {
      registration: %w[ROOK_RPMS_REGISTRATION_ACCESS ROOK_RPMS_REGISTRATION_VERIFY],
      provider: %w[ROOK_RPMS_PROVIDER_ACCESS ROOK_RPMS_PROVIDER_VERIFY],
      operator: %w[ROOK_RPMS_OPERATOR_ACCESS ROOK_RPMS_OPERATOR_VERIFY]
    }.freeze

    # Host, then each persona's access and verify codes. Names live on PERSONAS.
    LIVE_VARIABLES = (%w[ROOK_RPMS_HOST] + PERSONAS.values.flatten).freeze

    # Any non-blank one of these means a live run was asked for. Ports are
    # optional at sign-on (they have defaults) but setting one is still a request.
    REQUEST_VARIABLES = (
      LIVE_VARIABLES + %w[ROOK_CRS_TWIN_CMD ROOK_RPMS_CIA_PORT ROOK_RPMS_BMX_PORT]
    ).freeze

    # Shared offline skip reason for the minitest gate and the cucumber step.
    OFFLINE_MESSAGE = "no twin variables set (see CLAUDE.md, The CRS twin): " \
                      "live tests skipped, and a skip is not a pass"

    def self.configured?
      env_present?("ROOK_RPMS_HOST")
    end

    # Unset or blank live variables, in LIVE_VARIABLES order. Opens no socket.
    def self.missing_variables
      LIVE_VARIABLES.reject { |name| env_present?(name) }
    end

    def self.requested?
      REQUEST_VARIABLES.any? { |name| env_present?(name) }
    end

    # :run when every live variable is set. :offline when nothing was requested.
    # Otherwise Unavailable, one line per missing variable. required: true treats
    # an unrequested run as unavailable too (DRIVER=crs asked for the twin).
    def self.live_check(required: false)
      missing = missing_variables
      return :run if missing.empty?
      return :offline unless required || requested?

      raise Unavailable, missing.map { |name| "#{name} not set: live tests not run" }.join("\n")
    end

    def self.env_present?(name)
      !ENV[name].to_s.strip.empty?
    end
    private_class_method :env_present?

    # { persona => [access, verify] }, read without opening a socket. A
    # missing variable raises Unavailable naming it, so a half-configured twin
    # never signs on as the wrong user.
    def self.credentials_from_env
      raise Unavailable, "set ROOK_RPMS_HOST to reach a twin" unless configured?

      PERSONAS.transform_values do |names|
        names.map do |name|
          value = ENV[name].to_s.strip
          raise Unavailable, "set #{name} to sign on to the twin" if value.empty?

          value
        end
      end
    end

    # Connects and signs on every persona's session.
    def self.from_env
      credentials = credentials_from_env
      host = ENV.fetch("ROOK_RPMS_HOST")
      cia_port = Integer(ENV.fetch("ROOK_RPMS_CIA_PORT", "9100"))
      bmx_port = Integer(ENV.fetch("ROOK_RPMS_BMX_PORT", "9101"))

      opened = []
      sign_on = lambda do |client, persona|
        opened << client
        client.connect
        client.authenticate(*credentials.fetch(persona))
        client
      end
      new(registration_cia: sign_on.call(RpmsRpc::CiaClient.new(host: host, port: cia_port), :registration),
          registration_bmx: sign_on.call(RpmsRpc::BmxClient.new(host: host, port: bmx_port), :registration),
          provider_cia: sign_on.call(RpmsRpc::CiaClient.new(host: host, port: cia_port), :provider),
          operator_cia: sign_on.call(RpmsRpc::CiaClient.new(host: host, port: cia_port), :operator))
    rescue RpmsRpc::Client::ConnectionError, RpmsRpc::Client::AuthenticationError => e
      opened.each do |client|
        client.disconnect
      rescue StandardError
        nil
      end
      raise Unavailable, "twin sign-on failed: #{e.message}"
    end

    def initialize(registration_cia:, registration_bmx:, provider_cia:, operator_cia:)
      @registration_cia = registration_cia
      @registration_bmx = registration_bmx
      @provider_cia = provider_cia
      @operator_cia = operator_cia
    end

    # Every rpms-rpc call in the block runs on the registration CIA session;
    # Registration.register's duplicate lookup runs on the BMX session.
    # Yields (cia, bmx).
    def as_registration
      RpmsRpc.with_client(@registration_cia) do
        RpmsRpc::Registration.with_lookup_client(@registration_bmx) { yield @registration_cia, @registration_bmx }
      end
    end

    # Clinical writes and reads, as the provider. Yields the CIA session.
    def as_provider(&block) = RpmsRpc.with_client(@provider_cia, &block)

    # CRS runs as the operator over CIA. Yields the CIA session.
    def as_operator(&block) = RpmsRpc.with_client(@operator_cia, &block)

    def close
      [ @registration_cia, @registration_bmx, @provider_cia, @operator_cia ].each do |client|
        client.disconnect
      rescue StandardError
        nil
      end
    end
  end
end
