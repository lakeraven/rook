@demo
Feature: CRS National GPRA report rendering
  Background:
    Given the "rpms" synthetic parity fixture set
    And the reporting period 2025-01-01 to 2025-12-31
    When I render the CRS National GPRA report

  Scenario: The report states what it is and what is not yet verified
    Then the text and HTML output both begin with the CRS verification banner
    And the output names each parity fixture source
    And the output shows the period "2025-01-01" to "2025-12-31"
    And the output does not contain "fiscal year"

  Scenario: Each CRS measure shows numerator, denominator and rate
    Then the output has a row for each of the 5 CRS measures
    And each row shows the same numerator and denominator as NationalGpraReport#results

  Scenario: The no-documented-A1c list is shown
    Then the output lists every patient for whom on_patient_list? "diabetic patients without a documented A1c" is true
    And no other patients appear in that list

  Scenario: A zero denominator is not shown as a rate
    Given a fixture set where no patient is in the "Depression Screening 12-17" denominator
    When I render the CRS National GPRA report
    Then the "Depression Screening (12-17)" row shows "n/a" for its rate
