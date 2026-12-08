# rook#144: one synthetic parity population rendered per platform token.
@parity-population @harness
Feature: One parity population, rendered per system

  Scenario Outline: Every platform rendering holds the same patients
    When the parity population is rendered for "<platform>"
    Then it holds every parity id in the population exactly once
    And the parity rendering loads through Rook::Ingest under platform "<platform>"

    Examples:
      | platform |
      | rpms     |
      | epic     |
      | greenway |
      | ecw      |
      | nextgen  |
      | cerner   |

  Scenario: A fact a platform cannot carry goes to its supplemental feed
    Given a fact "beneficiary-class" that the "epic" FHIR export does not carry
    When the parity population is rendered for "epic"
    Then the fact appears in the supplemental feed with its source
    And not as an invented FHIR extension in the primary feed