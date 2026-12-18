# rook#202: evidence extracted from a document counts toward a measure only
# after a person confirms it (a FHIR Provenance with a verifier agent naming
# a person). An unconfirmed resource is excluded from numerator and
# denominator and listed as "could not determine". No extractor is built here.
# Every patient and practitioner here is synthetic.
Feature: Evidence extracted from a document counts only once a person confirms it
  Background:
    Given a synthetic patient "ZZTEST,ALPHA" who meets the Depression Screening 18+ denominator
    And a Practitioner named "EXAMPLE,CLINICIAN" who verifies extracted evidence

  Scenario: A confirmed extracted depression screening counts and names its channel and verifier
    Given a depression screening extracted from a document for "ZZTEST,ALPHA"
    And "EXAMPLE,CLINICIAN" confirmed the extracted screening as its verifier
    When Rook runs the CRS National GPRA report over the feeds
    Then "ZZTEST,ALPHA" is in the Depression Screening 18+ numerator
    And the evidence for the screening names channel "document_extracted" and verifier "EXAMPLE,CLINICIAN"

  Scenario: An unconfirmed extracted depression screening does not count
    Given a depression screening extracted from a document for "ZZTEST,ALPHA"
    When Rook runs the CRS National GPRA report over the feeds
    Then "ZZTEST,ALPHA" is not in the Depression Screening 18+ numerator
    And the report lists the extracted screening as "could not determine", not as absent

  Scenario: A primary FHIR depression screening counts exactly as before
    Given a depression screening from the primary FHIR feed for "ZZTEST,ALPHA"
    When Rook runs the CRS National GPRA report over the feeds
    Then "ZZTEST,ALPHA" is in the Depression Screening 18+ numerator
    And the report counts exactly as the same population with no extracted feed

  Scenario Outline: A verifier that is not a distinct person does not confirm
    Given a depression screening extracted from a document for "ZZTEST,ALPHA"
    And the extracted screening has a Provenance whose verifier is "<verifier>"
    When Rook runs the CRS National GPRA report over the feeds
    Then "ZZTEST,ALPHA" is not in the Depression Screening 18+ numerator
    And the report lists the extracted screening as "could not determine", not as absent

    Examples:
      | verifier                             |
      | a Device                             |
      | an Organization                      |
      | blank                                |
      | the assembler itself                 |
      | the author itself                    |
      | a Practitioner with no record        |
      | the assembler by absolute reference  |
