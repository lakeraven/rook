# Harness spec (rook#210): parity targets CRS 26.0. Offline, no wire.
@harness
Feature: Parity targets CRS 26.0

  Scenario: The golden master is named for the release the twin runs
    Given a twin whose BGP build is 26.0
    When the golden master is recorded
    Then the file is named crs-v26-2025-01-01_2025-12-31.json

  Scenario: A twin on another CRS release is refused (fail closed)
    Given a twin whose BGP build is not 26.0
    When the golden master task runs
    Then it exits non-zero naming the twin's release and 26.0
    And no golden master file is written or changed