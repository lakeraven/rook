@harness
# Order scenarios need a fresh RPMS data volume: run each alone, e.g.
# cucumber features/harness/site_file_order.feature:7
# cucumber features/harness/site_file_order.feature:12
Feature: Live parity scenarios do not depend on run order

  Scenario: Community taxonomy first, then CRS
    Given a fresh twin
    When the community taxonomy scenarios run and then the CRS report scenarios run
    Then every scenario passes

  Scenario: CRS first, then community taxonomy
    Given a fresh twin
    When the CRS report scenarios run and then the community taxonomy scenarios run
    Then every scenario passes

  Scenario: A site file that cannot be set up stops the run (fail closed)
    Given the site file 90241.02 cannot be written
    When any live parity scenario starts
    Then it fails with "could not set up site file 90241.02", never a pass or a skip