# rook#150: the dental measures join the CRS golden master and the parity table.
@harness @parity-table
Feature: Dental parity

  Scenario: The committed CRS golden master lists dental membership
    Given the parity population includes a dental visit, a dental exam and sealant and fluoride age-edge patients
    When the committed golden master recorded from the twin is read
    Then it lists patient-level membership for access, sealants and topical fluoride

  Scenario: A dental mismatch without a cause fails the table
    Given rook and CRS disagree on one patient's sealant numerator
    And no cause is recorded for that patient
    When the parity table is generated
    Then the build fails naming the patient's parity id and the measure

  Scenario: Age is taken on the first day of the period
    Given a synthetic patient who turns 16 during the period
    When CRS and rook both run the sealant measure
    Then both keep the patient in the denominator
