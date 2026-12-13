Feature: Site profile on the CRS report
  Background:
    Given synthetic patients only
    And a site profile version "1" mapping department "DEPT-FM" to IHS clinic "01" ambulatory

  Scenario: A report built with a profile records its version
    Given a qualifying GPRA diabetic patient "P-MAP" seen at department "DEPT-FM"
    When the profile is applied and the National GPRA report is rendered
    Then the rendered report shows site profile version "1"
    And the rendered report counts "P-MAP" in the "Poor Glycemic Control" denominator

  Scenario: A report built without a profile claims no version
    Given a qualifying GPRA diabetic patient "P-MAP" seen at department "DEPT-FM"
    When the National GPRA report is rendered without a profile
    Then the rendered report shows no site profile version

  Scenario: An undetermined encounter is neither in nor out
    Given a qualifying GPRA diabetic patient "P-UND" seen at department "DEPT-XX"
    When the profile is applied and the National GPRA report is rendered
    Then "P-UND" is neither in nor out of any measure
    And the could-not-determine bucket shows "DEPT-XX" "unmapped" with count 2
    And the report holds out 1 patient

  Scenario: A patient with a mapped and an undetermined visit is held out, the others are not
    Given a qualifying GPRA diabetic patient "P-MAP" seen at department "DEPT-FM"
    And a qualifying GPRA diabetic patient "P-MIX" seen at department "DEPT-FM" and once at department "DEPT-XX"
    When the profile is applied and the National GPRA report is rendered
    Then "P-MIX" is neither in nor out of any measure
    And the rendered report counts "P-MAP" in the "Poor Glycemic Control" denominator
    And the could-not-determine bucket shows "DEPT-XX" "unmapped" with count 1
    And the report holds out 1 patient
