# rook#191: DATE OF DEATH seeding through DDR FILER and population deceased rendering.
@harness
Feature: Seed a date of death on the twin

  Scenario: The date of death reads back
    Given a configured RPMS twin
    When a death on 2025-06-01 is seeded for a patient
    Then the patient reads back date of death 2025-06-01

  Scenario: Deceased facts in the population render
    When the shipped parity population is rendered as RPMS seeds
    Then no UnseedableFact names deceased