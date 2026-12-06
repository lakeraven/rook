# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/fileman_seeder"

# AG refuses a registration with neither an SSN nor a reason for none.
class SeederSsnReasonTest < Minitest::Test
  def test_seed_patient_sends_no_ssn_assigned_as_the_reason
    twin = ParityHarness::RpcDoubles::FakeTwin.new
    ParityHarness::RpcDoubles.with_rpc_stubs(twin) do
      ParityHarness::FilemanSeeder.new(twin).seed_patient(id: "S1", sex: "F", dob: Date.new(1975, 7, 1))
    end

    attrs = twin.calls_to(:register).first.args.first
    assert_equal "N", attrs[:no_ssn_reason]
    refute attrs.key?(:ssn)
  end
end
