# frozen_string_literal: true

require_relative "crs_twin"

# Driver selection for the parity features (#99): the same Gherkin runs
# against different systems.
#
#   DRIVER=rook (default)  seeds FHIR through the ingest seam and asserts
#                          against Rook::Crs::NationalGpraReport — the live
#                          driver in parity_steps.rb.
#   DRIVER=crs             will seed the SAME scenario facts into a real
#                          RPMS twin through rpms-rpc and run actual CRS
#                          26.0 (IHS CLINICAL REPORTING 26.0). The twin is
#                          verified reachable and the seeder exists
#                          (FilemanSeeder), but wiring the scenarios to it
#                          and CRS report invocation are NOT
#                          built yet (rook#146) — every scenario is reported PENDING with
#                          that reason. Never faked: a green DRIVER=crs run
#                          exists only when real CRS computed it.
#
# Until DRIVER=crs runs green, every parity claim is Rook-vs-BDD only,
# not Rook-vs-CRS.
CRS_DRIVER_PENDING =
  "CRS driver (#99 P2): twin reachable, but scenario seeding and BGP " \
  "report invocation are not yet wired — pending environment work, " \
  "not a verified CRS result"

PARITY_DRIVERS = %w[rook crs].freeze

# Unknown DRIVER values must fail loudly at load time — DRIVER=CRS or a typo
# silently running the rook driver would be Rook-vs-BDD wearing a CRS label.
if ENV["DRIVER"] && !PARITY_DRIVERS.include?(ENV["DRIVER"].strip.downcase)
  raise ArgumentError, "unknown DRIVER=#{ENV['DRIVER'].inspect}; use one of: #{PARITY_DRIVERS.join(', ')}"
end

def crs_driver? = ENV["DRIVER"].to_s.strip.downcase == "crs"

# Scoped by the @crs-v25 tag — the same predicate the evidence lint locks on
# every parity feature — not by a path substring.
Before("@crs-v25") do |_scenario|
  next unless crs_driver?

  # DRIVER=crs asked for a live run, so a missing variable is a failure that
  # names each one — the same lines live_check raises for a partial setup.
  ParityHarness::CrsTwin.live_check(required: true)

  # Prove the oracle is really there before reporting pending — a missing
  # twin is a failure, not a quiet pending. Sign-on and the server's clock
  # both go through rpms-rpc.
  twin = ParityHarness::CrsTwin.from_env
  begin
    twin.as_provider { RpmsRpc::ServerClock.now }
  rescue RpmsRpc::Error => e
    raise ParityHarness::CrsTwin::Unavailable, "twin clock not responding: #{e.message}"
  ensure
    twin.close
  end

  pending(CRS_DRIVER_PENDING)
end
