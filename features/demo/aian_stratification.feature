@demo
Feature: AI/AN stratification in measure results
  Background:
    Given a measure run over these synthetic patients
      | patient | races          | tribal affiliation | site   |
      | p1      | 1002-5         | TE-DEMO-A          | site-1 |
      | p2      | 1002-5, 2106-3 | TE-DEMO-B          | site-1 |
      | p3      | 2106-3         |                    | site-2 |
      | p4      |                |                    | site-2 |

  Scenario: AI/AN alone and in combination are separate strata
    When the MeasureReport is built
    Then the race stratifier has strata "aian-alone" 1, "aian-in-combination" 1, "not-aian" 1, "unknown" 1
    And no stratum is named "other" or "multiracial"

  Scenario: Tribal affiliation strata
    When the MeasureReport is built
    Then the tribal affiliation stratifier has strata "TE-DEMO-A" 1, "TE-DEMO-B" 1, "not-recorded" 2

  Scenario: Strata add up
    When the MeasureReport is built
    Then each stratifier's denominators sum to the group denominator

  Scenario: Stratification does not change the GPRA denominator
    Given p2 has beneficiary class "01" and p1 has beneficiary class "04"
    When the CRS diabetes measure is computed
    Then the denominator is the same with and without stratifiers
