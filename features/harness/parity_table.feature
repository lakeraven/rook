# rook#149
@harness @parity-table
Feature: Cross-EHR parity table

  Scenario: The table covers every measure and platform
    Given a golden master and the six platform renderings
    When the parity table is generated
    Then it has one row per implemented measure and one column per platform

  Scenario: An unexplained mismatch fails
    Given rook's membership differs from CRS for one patient with no recorded cause
    When the parity table is generated
    Then the build fails naming the measure, platform and parity id

  Scenario: A missing input is not determined
    Given no rendering exists for "cerner"
    When the parity table is generated
    Then the cerner column reads "not determined"
    And the table is marked incomplete

  Scenario: A changed cell fails CI
    Given the committed table
    When a regenerated cell differs
    Then the build fails