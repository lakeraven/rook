@demo
Feature: Report provenance

  Scenario Outline: Every renderer prints a provenance line
    Given the "rpms" synthetic fixture set
    And the clock reads 2025-06-30T12:00:00Z
    When I render the <report> as text and HTML
    Then both outputs contain the source descriptor id
    And both outputs contain the fixture set name
    And both outputs contain "Rook <version>"
    And both outputs contain "2025-06-30T12:00:00Z"

    Examples:
      | report                    |
      | CRS National GPRA report  |
      | demo UDS report           |
      | demo GPRA report          |
      | consortium dashboard      |

  Scenario: No git available
    Given the "rpms" synthetic fixture set
    And the clock reads 2025-06-30T12:00:00Z
    And ROOK_GIT_SHA is unset and git is not available
    When I render the CRS National GPRA report with provenance
    Then the provenance line shows "unknown" for the commit