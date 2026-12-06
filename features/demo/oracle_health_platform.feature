Feature: Oracle Health as a known platform
  Scenario: cerner is a known platform
    Then Rook::SourceDescriptor::KNOWN_PLATFORMS includes "cerner"

  Scenario: The cerner fixture loads and the CRS engine counts it
    Given the "cerner" synthetic fixture set
    Then it loads through Rook::Ingest under platform "cerner"
    And every CRS measure has a denominator greater than 0
