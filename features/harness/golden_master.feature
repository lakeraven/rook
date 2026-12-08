# Harness spec (rook#205): record the CRS golden master from the twin. Offline scenarios
# pin fail-closed behaviour without a wire; the live scenario needs every twin variable
# CLAUDE.md lists plus ROOK_CRS_TWIN_IMAGE.
@harness
Feature: CRS golden master recording

  Scenario: No twin, no recording (fail closed)
    Given no twin is configured
    When the golden master task runs
    Then it exits non-zero with "could not determine CRS membership: no twin configured"
    And no golden master file is written or changed

  Scenario: A measure that cannot be read back stops the recording
    Given the CRS report returns no patient list for one measure
    When the golden master task runs
    Then it exits non-zero, naming that measure
    And no golden master file is written or changed

  @site_file
  Scenario: A recording names its source
    Given a configured RPMS twin
    When the golden master is recorded on the twin for a seedable population
    Then the file names a non-blank BGP build, the twin image and the population hash
    And it has numerator, denominator and exclusion entries for every CRS report measure
