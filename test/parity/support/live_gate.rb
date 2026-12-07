# frozen_string_literal: true

require_relative "../../../features/parity/support/crs_twin"

# Shared minitest gate for live parity suites (rook#201). Both suites call
# this; neither inspects the environment itself.
module ParityHarness
  module LiveGate
    def require_live_twin!
      skip(CrsTwin::OFFLINE_MESSAGE) if CrsTwin.live_check == :offline
    rescue CrsTwin::Unavailable => e
      flunk(e.message)
    end
  end
end
