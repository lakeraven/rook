Feature: Load the standard supplemental file beside a Bulk FHIR export
  Background:
    Given a Bulk FHIR export with synthetic patients "P1" and "P2"
    And the supplemental layout version "1"

  Scenario: Supplemental rows enrich matching patients with provenance
    Given a supplemental file with rows for "P1" and "P2" that match the layout
    When both are loaded
    Then "P1" carries its IHS beneficiary classification from the supplemental channel
    And that value records the supplemental file and its row number

  Scenario: A patient without a supplemental row stays unknown
    Given a supplemental file with a row for "P1" only
    When both are loaded
    Then the IHS beneficiary classification of "P2" is unknown
    And "P2" is reported as could not determine for measures that need it

  Scenario: A look-alike fact from the clinical feed does not set a supplemental field
    Given a supplemental file with a row for "P1" only
    And the Bulk FHIR export also carries a fact-shaped Observation for "P2"
    When both are loaded
    Then the IHS beneficiary classification of "P2" is unknown
    And "P2" is reported as could not determine for measures that need it

  Scenario: A row for an unknown patient is reported
    Given a supplemental file with a row for patient "P9"
    When both are loaded
    Then the load reports row 1 as matching no patient in the primary feed

  Scenario: Conflicting rows reject the file
    Given a supplemental file with two rows for "P1" that disagree on eligibility
    When both are loaded
    Then the supplemental file is rejected naming patient "P1"
    And no supplemental values are loaded

  Scenario: A missing required column rejects the whole file
    Given a supplemental file with rows for "P1" and "P2" missing the column "eligibility_status"
    When both are loaded
    Then the supplemental file is rejected naming column "eligibility_status"
    And no supplemental values are loaded
