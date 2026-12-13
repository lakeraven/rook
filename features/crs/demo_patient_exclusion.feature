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
