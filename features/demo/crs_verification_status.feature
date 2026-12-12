@demo
Feature: Verification status from the parity table
  Background:
    Given the committed parity table for CRS verification scenarios
    And the reporting period 2025-01-01 to 2025-12-31
    And the CRS GPRA report is rendered from the rpms parity fixture set

  Scenario: A measure with no unexplained mismatch on the rpms fixture set
    Given a complete CRS-sourced parity table with no mismatch on the rpms fixture set
    When the CRS report renders
    Then that measure reads "matches CRS on the synthetic parity population"

  Scenario: A measure with an unexplained mismatch
    Given the parity table lists an unexplained mismatch for depression screening 18+
    When the CRS report renders
    Then that measure reads "not verified"

  Scenario: A measure the table does not cover
    Given the parity table has no row for a measure in the report
    When the CRS report renders
    Then that measure reads "not verified"

  Scenario: The committed parity table verifies every measure on the rpms fixture set
    When the CRS report renders
    Then every CRS measure reads "matches CRS on the synthetic parity population"

  Scenario: A non-rpms fixture set against the committed parity table reads not verified
    Given the "epic" synthetic parity fixture set
    When the CRS report renders
    Then every CRS measure reads "not verified"
