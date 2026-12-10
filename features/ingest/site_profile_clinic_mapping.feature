Feature: Site profile clinic mapping
  Background:
    Given synthetic patients only
    And a site profile version "1" mapping department "DEPT-FM" to IHS clinic "01" ambulatory

  Scenario: A mapped department gets its IHS clinic code
    Given an Encounter at department "DEPT-FM"
    When the profile is applied
    Then the Encounter has IHS clinic code "01" and service category "ambulatory"
    And the code records site profile version "1" as its source

  Scenario: An unmapped department is not determined
    Given 2 Encounters at department "DEPT-XX"
    When the profile is applied
    Then neither Encounter has an IHS clinic code
    And the unmapped list shows "DEPT-XX" with count 2

  Scenario: A malformed profile is refused
    Given a site profile with no version
    When it is loaded
    Then loading fails naming the missing field