# Harness spec (rook#146): CRS National GPRA report patient-list membership through
# RpmsRpc::Crs (BGPG 25). Not a measure dossier — this pins the REPORT PATH: queues
# and reads patient lists as the operator, parses per-patient numerator/denominator
# membership, and authors no direct-mode M. Live scenarios need a configured twin
# (ROOK_RPMS_HOST); offline ones use captured output or RPC stubs at the module boundary.
@harness
Feature: CRS National GPRA report on the twin

  # Blocked on seeding an A1c through rpms-rpc (twin CPT has no 83036/3044F-3046F).
  @wip
  Scenario: Patient-level membership comes back for a seeded patient
    Given a configured RPMS twin
    And a seeded diabetic patient with an A1c of 10 in the period
    When the CRS National GPRA report runs for the period
    Then the patient is in the poor glycemic control numerator
    And the patient is in its denominator

  Scenario: A seeded diabetic without an A1c is in the denominator, not the poor control numerator
    Given a configured RPMS twin
    And a seeded diabetic patient with no A1c in the period
    When the CRS National GPRA report runs for the period
    Then the patient is in its denominator
    And the patient is not in the poor glycemic control numerator

  Scenario: A missing measure is an error, not zero
    Given the report output lacks a measure the harness asked for
    When the output is parsed
    Then parsing raises naming the measure

  Scenario: An M error is an error, not an empty report
    When the CRS National GPRA report runs with a server error from report output
    Then CRS report running raises a harness error