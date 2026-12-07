# rook#190: V MEASUREMENT seeding through BGOVMSR SET and population vitals rendering.
@harness
Feature: Seed measurements on the twin

  Scenario: A BP reads back on its visit
    Given a configured RPMS twin
    When a BP of 128/78 is seeded on a visit
    Then the visit's V MEASUREMENT reads back BP "128/78"

  Scenario: An unknown type is refused before sending
    When a measurement of type "XYZ" is seeded
    Then seeding raises naming the type
    And nothing is sent to the twin

  Scenario: Vitals in the population render
    When the shipped parity population is rendered as RPMS seeds
    Then no UnseedableFact names vitals