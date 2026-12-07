# Harness spec (rook#189): seed an A1c result on the CRS twin through V LAB.
# The CRS scenario needs a configured twin. Idempotency and read-back rejection
# use the live twin when ParityHarness::CrsTwin is configured and otherwise the
# RPC double at the rpms-rpc module boundary.
@harness
Feature: Seed an A1c result on the twin

  @site_file
  Scenario: A seeded A1c counts for CRS
    Given a configured RPMS twin
    And a seeded diabetic patient with an A1c of 10 in the period
    When the CRS National GPRA report runs for the period
    Then the patient is in the poor glycemic control numerator

  Scenario: Lab setup is idempotent
    When harness lab setup runs twice
    Then exactly one ZZROOKPARITY HGB A1C test is in the A1c taxonomy

  Scenario: A result that reads back differently is rejected
    Given the twin files a different value than the one sent
    Then seeding raises SeedRejected naming the lab
