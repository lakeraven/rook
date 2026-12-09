@harness
Feature: The harness names CRS 26.0

  Scenario: No current reference names v25
    When the repo is searched for "crs-v25", "@crs-v25" and "v25.1" outside docs/measures/evidence/crs-v25/
    Then nothing is found except history notes that say v25 is superseded

  Scenario: The banner names the release
    When the National GPRA report renders
    Then its banner names CRS 26.0
