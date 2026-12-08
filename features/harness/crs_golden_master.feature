# rook#206
@harness @parity-table
Feature: The parity suite checks Rook against the CRS golden master

  Scenario: Agreement is shown per measure
    Given a golden master whose membership matches Rook's for "Poor Glycemic Control"
    When the parity suite runs
    Then the parity table shows "Poor Glycemic Control" as "matches CRS"

  Scenario: One disagreeing patient fails the measure
    Given a golden master that puts parity patient "RP008" in the numerator and Rook does not
    When the parity suite runs expecting failure
    Then the suite fails naming "RP008" and the measure
    And the parity table does not show that measure as "matches CRS"

  Scenario: A stale recording fails the build
    Given the parity population changed after the golden master was recorded
    When the parity suite runs expecting failure
    Then it fails, saying the golden master must be re-recorded

  Scenario: No recording is not a match (fail closed)
    Given no golden master file for the period
    When the parity suite runs
    Then every measure shows "not yet shown to match CRS"