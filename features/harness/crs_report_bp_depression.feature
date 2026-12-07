@harness @site_file
Feature: CRS membership for BP control and depression screening

  Background:
    Given a configured RPMS twin

  Scenario: BP control membership comes back
    Given a seeded hypertensive patient with a BP of 128/78 in the period
    When the CRS National GPRA report runs for the period
    Then the patient is in the BP control numerator and denominator

  Scenario: Depression screening membership comes back
    Given a seeded adult patient with a PHQ-9 screening in the period
    When the CRS National GPRA report runs for the period
    Then the patient is in the depression screening numerator