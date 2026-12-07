# Harness spec (rook#147): GPRA community taxonomy on the CRS twin. Scenario 1
# runs on a configured twin (ROOK_RPMS_HOST). Scenarios 2 and 3 use the live
# twin when ParityHarness::CrsTwin is configured and otherwise the RPC double
# at the rpms-rpc module boundary; both assert from FileMan reads, not the
# setup report alone.
@harness @site_file
Feature: GPRA community taxonomy on the twin

  Scenario: The parity communities are in the taxonomy
    Given a configured RPMS twin
    When harness setup runs
    Then the site's GPRA community taxonomy lists every community the parity population uses

  Scenario: Parity communities are invented names on the twin
    When harness setup runs
    Then every parity community is in the COMMUNITY file with the "ZZROOKPARITY " prefix
    And the division has a CRS site entry pointing at the taxonomy

  Scenario: Setup is idempotent
    When harness setup runs twice
    Then the taxonomy holds each community once
    And no second site entry or community entry is filed