Feature: Site profile community matching
  Background:
    Given synthetic patients only
    And a site profile with community "Example Creek" matching ZIP "99901"

  Scenario: A matching address sets the community
    Given a patient whose address ZIP is "99901"
    When the profile is applied
    Then the patient's GPRA community is "Example Creek", sourced to the profile

  Scenario: An address matching two communities is not determined
    Given a patient whose address ZIP is "99901"
    And a second community "Example Ridge" also matching ZIP "99901"
    When the profile is applied
    Then the patient's community is "could not determine", naming both

  Scenario: A missing address is not determined
    Given a patient with no address
    When the profile is applied
    Then the patient's community is "could not determine"
