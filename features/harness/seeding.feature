# Harness spec (rook#142): how the CRS parity harness puts facts into the
# RPMS twin. Not a measure spec — the measure features live in features/parity
# and cite their CRS evidence; this one pins the SEEDING PATH: every write is
# an RPC sent through rpms-rpc, the harness authors no M, and no direct-mode M
# runs. The first and third scenarios run against a recording double at the
# rpms-rpc module boundary; the second is a live run. Live runs need every
# variable CLAUDE.md lists, a partial set fails naming the missing ones, and
# none set skips.
#
# The problem-list micro-parity check against $$PLTAXNDR^BGPXDU that #142's
# text named is replaced by report-level parity from CRS's own patient lists
# (rook#146), so the live round trip here stops at the seed reading back.
@harness
Feature: The parity harness seeds the twin with stock entry points only

  Scenario: Seeding goes through RPCs
    When the harness seeds a patient, visit, purpose of visit and problem
    Then every write is an RPC sent through rpms-rpc
    And no M routine is written to the twin
    And no direct-mode M runs

  Scenario: The live round trip still holds
    Given a configured RPMS twin
    When the CRS twin smoke suite runs
    Then the seeding round trip passes

  Scenario: A failed lookup writes nothing
    When a seed names an unknown community or ICD code
    Then SeedRejected is raised
    And no record is filed for that seed
