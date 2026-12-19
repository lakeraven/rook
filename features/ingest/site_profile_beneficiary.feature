Feature: Site profile beneficiary status
  Background:
    Given synthetic patients only
    And a site profile whose beneficiary rule reads registration field "BEN_CLASS" value "01"

  Scenario: A matching fact sets Beneficiary 01 with its source
    Given a patient with "BEN_CLASS" "01"
    When the profile is applied
    Then the patient is Beneficiary 01, sourced to rule "BEN_CLASS"

  Scenario: A missing fact is not determined, not non-beneficiary
    Given a patient with no "BEN_CLASS" value
    When the profile is applied
    Then the patient's beneficiary status is "could not determine"
    And the report counts 1 patient as could not determine

  Scenario: Disagreeing sources are not determined
    Given a profile with a second rule from a roster that lists the patient as non-beneficiary
    And the patient has "BEN_CLASS" "01"
    When the profile is applied
    Then the patient's beneficiary status is "could not determine", naming both sources
