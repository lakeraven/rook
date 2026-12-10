@continuity
Feature: Compare two runs of the same measures

  Background:
    Given synthetic patients only
    And an RPMS-sourced run and an Epic-sourced run of the same measures and period

  Scenario: A mapping gap is named with the patients it moved
    Given the Epic-sourced data has an unmapped clinic code for 2 patients
    When the runs are compared
    Then those 2 patients are listed as leaving the denominator
    And each difference is explained as "unmapped clinic"

  Scenario: Offsetting differences are not a match
    Given one patient leaves a numerator and another enters it
    When the runs are compared
    Then the numerator counts are equal
    And the comparison reports 2 patient-level differences, not a match

  Scenario: A difference with no known cause is unexplained
    Given a patient leaves a denominator with no input fact that differs
    When the runs are compared
    Then that difference is unexplained
    And the unexplained count is 1

  Scenario: An unreadable run is not zero
    Given the Epic-sourced run could not be read
    When the runs are compared
    Then every measure reads "not determined"
