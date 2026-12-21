Feature: Bulk FHIR $export into Rook

  Background:
    Given a fake FHIR server with a synthetic group of 3 patients
    And a token provider that returns a test token

  Scenario: A group-level export loads every output file
    When Rook runs a group-level $export
    Then Rook holds the 3 patients' resources from source channel "primary_fhir"
    And the load records the export's transactionTime

  Scenario: Incremental refresh asks only for changes
    Given a previous export with transactionTime "2026-01-01T00:00:00Z"
    When Rook runs the export again
    Then the kick-off request carries _since "2026-01-01T00:00:00Z"

  Scenario: A failed export loads nothing
    Given the status poll returns an OperationOutcome error
    When Rook runs a group-level $export
    Then the load fails naming the error
    And Rook holds no resources from this export
    And the report says "could not read", not 0 patients

  Scenario: The token is never logged
    When Rook runs a group-level $export that fails
    Then no log line or error message contains the test token

  Scenario: The kick-off asks only for the resource types the measures need
    When Rook runs a group-level $export
    Then the kick-off request carries _type "Patient,Encounter,Condition,Observation,Procedure,Immunization,MedicationRequest,Location,Organization,Practitioner"

  Scenario: A busy server is polled again after Retry-After
    Given the status poll answers 429 with Retry-After 2 once
    When Rook runs a group-level $export
    Then Rook waited 2 seconds before polling again
    And Rook holds the 3 patients' resources from source channel "primary_fhir"

  Scenario: A server that stays busy past the wait limit loads nothing
    Given the status poll answers 503 with Retry-After 2 every time
    And the export may wait at most 5 seconds
    When Rook runs a group-level $export
    Then the load fails naming "timed out"
    And Rook holds no resources from this export
    And the report says "could not read", not 0 patients
