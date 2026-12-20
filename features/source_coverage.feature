Feature: Report source coverage and fail closed on uncovered measures

  Scenario: A measure without a lab source cannot be determined
    Given a synthetic site whose only source is a report extract with no lab results
    When Rook runs the glycemic control measure
    Then the result is "could not determine"
    And the coverage report lists the lab result element as supplied by none

  Scenario: Coverage names the source of each element
    Given a synthetic site with a Bulk FHIR export and a supplemental file
    When Rook runs the national GPRA report
    Then the coverage report lists lab results as supplied by the Bulk FHIR source
    And lists IHS beneficiary classification as supplied by the supplemental source

  Scenario: A failed source supplies nothing
    Given a synthetic site whose supplemental file was rejected
    When Rook runs the national GPRA report
    Then measures that need IHS beneficiary classification are "could not determine"
