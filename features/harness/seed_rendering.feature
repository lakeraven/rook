# rook#170: parity population rendered as replayable FilemanSeeder calls.
# Scenarios below use test/parity/fixtures/seedable_population.yml because the
# shipped population.yml is not yet fully seedable (labs, vitals, POVs, …).
@harness
Feature: Parity population as RPMS seed calls

  Scenario: Every patient has a seed_patient call
    When the parity population is rendered as RPMS seeds
    Then every parity id has exactly one seed_patient call

  Scenario: Only public seeder methods are named
    When the parity population is rendered as RPMS seeds
    Then every call names a public method of FilemanSeeder

  Scenario: A fact the seeder cannot write is reported, not dropped
    Given a population fact that no FilemanSeeder method writes
    When the parity population is rendered as RPMS seeds
    Then rendering fails naming the fact and its parity id

  Scenario: Every POV and problem renders
    When the shipped parity population is rendered as RPMS seeds
    Then no UnseedableFact names a pov or problem for the shipped population

  Scenario: Only the labs seed_lab cannot file are refused
    When the shipped parity population is rendered as RPMS seeds
    Then the only UnseedableFact naming labs is "RP008", "RP014", and "RP015"

  Scenario: A lab renders as a V LAB on its visit
    Given a parity population with one seedable lab on visit v1
    When the parity population is rendered as RPMS seeds
    Then the seed_lab call visit_ien ref is that lab's visit

  Scenario: Status maps by the fixed table
    Given a problem with status "active"
    When it is rendered as a seed call
    Then the call files status "Chronic"

  Scenario: An unknown status fails
    Given a problem with status "resolved"
    When it is rendered as a seed call
    Then rendering fails naming the patient and the status

  Scenario: Date entered is filed and read back
    Given a configured RPMS twin
    When a problem is seeded with entered 2018-06-15
    Then the twin's problem reads back date entered 2018-06-15

  Scenario: Problems are rendered before POVs for each patient
    When the SNOMED seedable population is rendered as RPMS seeds
    Then every seed_problem call precedes every seed_pov call for each patient

  Scenario: A nil problem status fails with an explicit nil message
    Given a problem whose status is absent in the population
    When it is rendered as a seed call
    Then rendering fails naming the patient and status nil
