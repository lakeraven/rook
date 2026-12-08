# Harness spec (rook#201): live parity configuration is documented and fails loudly.
@harness
Feature: The live parity setup is documented and fails loudly

  Scenario: The documented commands turn the live tests on
    Given a twin started as CLAUDE.md describes
    When the live parity tests are run with exactly the variables CLAUDE.md lists
    Then no live test is skipped for missing configuration

  Scenario: Partial configuration is named, not skipped silently
    Given ROOK_CRS_TWIN_CMD is set and ROOK_RPMS_HOST is not
    When the live parity tests run
    Then the run reports "ROOK_RPMS_HOST not set: live tests not run"
