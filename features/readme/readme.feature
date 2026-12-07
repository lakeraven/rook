# rook#151
@readme
Feature: README

  # Implemented parity-table measures that are not claimed under Matches CRS belong
  # in "Built, not yet shown to match CRS", not under Designed, not built.

  Scenario: The gem packages its README
    When the gem is built
    Then README.md is in the package
    And the packaged README matches the repository README

  Scenario: The README claims only what the parity table proves
    Given the committed parity table
    Then every measure the README calls "matches CRS" has no unexplained mismatch in that table
    And every other capability is listed under "Designed, not built"

  Scenario: The README names no partner
    Then the private-boundary scan passes on README.md
