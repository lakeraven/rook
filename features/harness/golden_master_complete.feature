# Harness spec (rook#242): CRS 26.0 golden master records every implemented measure.
@harness
Feature: CRS golden master completeness

  Scenario: The two remaining measures are recorded
    When the golden master is recorded on the CRS 26.0 twin
    Then it lists membership for "Good Glycemic Control" and "Depression Screening 12-17"
    And the recording is marked complete

  Scenario: An unmapped measure keeps the recording incomplete (fail closed)
    Given an implemented measure with no CRS patient list mapped
    When the golden master completeness recorder runs
    Then the recording is marked incomplete and names that measure
    And no membership is invented for it
