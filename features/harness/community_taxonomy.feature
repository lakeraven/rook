# Harness spec (rook#147): GPRA community taxonomy on the CRS twin. Scenario 1
# is a live run. Live runs need every variable CLAUDE.md lists, a partial set
# fails naming the missing ones, and none set skips. Scenarios 2 and 3 use the
# live twin when every listed variable is set, and the RPC double when none
# are; both assert from FileMan reads, not the setup report alone.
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