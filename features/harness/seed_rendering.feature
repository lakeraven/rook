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
