# Harness spec (rook#215 slice 2): the shipped parity population renders and seeds on
# the CRS twin. Live scenarios need every twin variable CLAUDE.md lists plus
# ROOK_CRS_TWIN_IMAGE; a partial set fails naming the missing ones; none set skips.
@harness
Feature: The shipped parity population seeds on the twin

  Scenario: Shipped population renders with no UnseedableFact
    When the shipped parity population is rendered for seeding
    Then the renderer refuses no facts

  @site_file
  Scenario: Every patient renders and seeds
    Given a configured RPMS twin
    When the shipped population is rendered and replayed on a fresh twin
    Then no seed call is refused

  @site_file
  Scenario: Every mapped measure has a seeded denominator
    Given a configured RPMS twin
    When the shipped population is rendered and replayed on a fresh twin
    And the CRS report runs on the seeded twin
    Then Poor Glycemic Control, Controlling High Blood Pressure and Depression Screening 18+ each have at least one parity patient in the denominator

  @site_file
  Scenario: An out-of-taxonomy patient is out of the User Population
    Given a configured RPMS twin
    And the population's patient in a community outside the GPRA taxonomy
    When the shipped population is rendered and replayed on a fresh twin
    And the CRS report runs on the seeded twin
    Then that patient is in no User Population denominator
