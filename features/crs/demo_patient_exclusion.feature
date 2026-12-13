# CRS 26.0 §1.2.1 (docs/measures/evidence/crs-v26/spec/populations.txt):
# DEMO patients are excluded automatically for all denominators.
Feature: DEMO patients are excluded
  Scenario: A DEMO patient is left out of every denominator
    Given a synthetic patient flagged as a DEMO patient who otherwise meets the glycemic control denominator
    When the measures run
    Then the patient is in no denominator

  Scenario: Unknown DEMO status fails closed
    Given a synthetic patient whose DEMO status cannot be read
    When the measures run
    Then the run is marked incomplete
    And it reports how many patients had unreadable DEMO status

  # Issue #246: "Any doubt reads unreadable, which keeps the patient counted
  # and marks the run incomplete. DEMO is decided only from one clear name."
  # Names are read as of the end of the report period (2025-12-31 here).
  Scenario: A name period that is not a full date fails closed
    Given a synthetic patient with a false DEMO flag and these names:
      """
      [ { "use": "official", "text": "TESTFAMILY,ALPHA" },
        { "use": "old", "text": "TESTFAMILY,BETA", "period": { "end": "2025-03" } } ]
      """
    When the measures run
    Then the run is marked incomplete
    And it reports how many patients had unreadable DEMO status

  Scenario Outline: Array order never decides between names that disagree
    Given a synthetic patient with a false DEMO flag and these names:
      """
      <names>
      """
    When the measures run
    Then the run is marked incomplete
    And it reports how many patients had unreadable DEMO status

    Examples:
      | names                                                                    |
      | [ { "use": "usual", "text": "DEMO,PATIENT" }, { "text": "TESTFAMILY,ALPHA" } ] |
      | [ { "text": "TESTFAMILY,ALPHA" }, { "use": "usual", "text": "DEMO,PATIENT" } ] |

  Scenario: A malformed sibling name fails closed
    Given a synthetic patient with a false DEMO flag and these names:
      """
      [ { "use": "official", "text": "DEMO,PATIENT" },
        { "use": "Official", "text": "TESTFAMILY,ALPHA" } ]
      """
    When the measures run
    Then the run is marked incomplete
    And it reports how many patients had unreadable DEMO status

  Scenario: A DEMO name current at the end of the report period is excluded
    Given a synthetic patient with a false DEMO flag and these names:
      """
      [ { "text": "DEMO,PATIENT", "period": { "start": "2025-06-01", "end": "2025-12-31" } } ]
      """
    When the measures run
    Then the patient is in no denominator

  Scenario: A DEMO name that starts after the report period fails closed
    Given a synthetic patient with a false DEMO flag and these names:
      """
      [ { "text": "DEMO,PATIENT", "period": { "start": "2026-01-01" } } ]
      """
    When the measures run
    Then the run is marked incomplete
    And it reports how many patients had unreadable DEMO status

  Scenario: Prefix and suffix are ignored
    Given a synthetic patient with a false DEMO flag and these names:
      """
      [ { "family": "DEMO", "given": [ "PATIENT" ], "prefix": [ "DR" ], "suffix": [ "JR" ] } ]
      """
    When the measures run
    Then the patient is in no denominator
