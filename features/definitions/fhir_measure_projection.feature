@definitions
Feature: FHIR Measure projection

  ADR 0004 (rook#236). Rook emits FHIR MeasureReport (rook#92), and a MeasureReport names its
  measure by canonical URL. A generator projects each CRS topic of a release, from the
  definitions YAML only, to one FHIR R4 Measure under definitions/ihs-crs/<release>/fhir/:
  versioned, citing the pinned PDF by sha256 and page, with no invented logic. The committed
  definitions/ tree is only read; counts are synthetic.

  Scenario: Each topic projects to a Measure
    When the generator runs for release 26.0
    Then there is one Measure per topic with version "26.0"
    And each population description equals its clause text

  Scenario: A MeasureReport names its Measure
    When Rook evaluates PoorGlycemicControl for release 26.0
    Then the MeasureReport's measure is the glycemic control canonical with version "26.0"

  Scenario: No invented logic (fail closed)
    Given no CQL Library exists for a measure
    When the generator runs
    Then the Measure has no CQL criteria expression
