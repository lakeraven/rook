# rook#255
@crs @supplemental-facts
Feature: CRS population reads supplemental facts for a site that does not run RPMS

  Beneficiary class, GPRA community and the IHS clinic code reach a site that
  does not run RPMS as supplemental-fact Observations on the supplemental
  channel. A missing, conflicting or unreadable fact is "could not determine":
  the patient is held out and counted, never treated as out.

  Background:
    Given synthetic patients only
    And a primary FHIR feed and a supplemental feed for platform "epic"

  Scenario: Supplemental beneficiary class and community admit a patient
    Given patient "RP001" has a qualifying ambulatory visit in the last three years
    And the supplemental feed says "RP001" has beneficiary class "01"
    And the supplemental feed says "RP001" lives in a GPRA community
    When the CRS population is built for the 2025 report period
    Then "RP001" is in the User Population

  Scenario: A missing supplemental fact is unknown, not excluded as non-beneficiary
    Given the supplemental feed has no beneficiary class for "RP002"
    When the CRS population is built for the 2025 report period
    Then "RP002" is not in the User Population
    And the run counts 1 patient whose beneficiary class could not be determined

  Scenario: Disagreeing sources are not determined
    Given "RP003" carries a beneficiary extension "01"
    And the supplemental feed says "RP003" has beneficiary class "04"
    When the CRS population is built for the 2025 report period
    Then "RP003" is held out as could not determine, naming both sources

  Scenario: A fact on the wrong channel is ignored
    Given a supplemental-fact Observation for "RP004" arrives on the primary_fhir channel
    When the CRS population is built for the 2025 report period
    Then that Observation is not used and is counted as ignored

  Scenario: Every platform column matches CRS
    When the parity table is regenerated from the CRS 26.0 golden master
    Then every implemented measure whose CRS numerator is not empty reads "matches CRS" for rpms, epic, greenway, ecw, nextgen and cerner
    And "Dental Sealants" and "Topical Fluoride" read "not yet shown to match CRS" for rpms, epic, greenway, ecw, nextgen and cerner
    And every cell is determined with 0 mismatches for rpms, epic, greenway, ecw, nextgen and cerner
