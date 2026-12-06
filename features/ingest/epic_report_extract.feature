Feature: Load an Epic tabular report extract through a declared mapping

  Background:
    Given a report mapping "encounters" version "1" with columns
      | column          | type |
      | patient_id      | text |
      | visit_date      | date |
      | department_code | text |
      | dx_code         | text |
      | dx_system       | text |
    And synthetic patients only

  Scenario: A matching extract loads and every resource carries its row
    Given an extract "encounters.csv" with 3 rows that match the mapping
    When the extract is loaded with mapping "encounters"
    Then Rook holds 3 Encounter resources from source platform "epic"
    And each Encounter records extract "encounters.csv" and its row number

  Scenario: A renamed column rejects the whole extract
    Given an extract "encounters.csv" whose column "visit_date" is named "Visit Dt"
    When the extract is loaded with mapping "encounters"
    Then the load is rejected naming column "visit_date"
    And Rook holds no resources from "encounters.csv"

  Scenario: An unparseable date rejects the whole extract and names the row
    Given an extract "encounters.csv" whose row 2 has visit_date "13/45/2025"
    When the extract is loaded with mapping "encounters"
    Then the load is rejected naming column "visit_date" and row 2
    And Rook holds no resources from "encounters.csv"

  Scenario: An unexpected code system is rejected, not guessed
    Given an extract "encounters.csv" whose row 1 has dx_system "LOCAL-EDG"
    When the extract is loaded with mapping "encounters"
    Then the load is rejected naming column "dx_system" and row 1

  Scenario: An unreadable extract is not reported as zero patients
    Given an extract "encounters.csv" that cannot be read
    When the extract is loaded with mapping "encounters"
    Then the load reports "could not read" for "encounters.csv"
    And no report built from this load shows a denominator of 0 for want of data

  Scenario: The mapping version travels with the data
    Given an extract "encounters.csv" with 1 row that matches the mapping
    When the extract is loaded with mapping "encounters"
    Then the loaded resources record mapping "encounters" version "1"

  Scenario: Two diagnoses on one visit share one Encounter
    Given an extract "encounters.csv" with two rows for patient "pt-0001" on "2025-01-05" in department "D1" and codes "E11.9" and "I10"
    When the extract is loaded with mapping "encounters"
    Then Rook holds 1 Encounter resources from source platform "epic"
    And Rook holds 2 Condition resources from source platform "epic"

  Scenario: A duplicate diagnosis row rejects the extract
    Given an extract "encounters.csv" with duplicate diagnosis rows on the same visit
    When the extract is loaded with mapping "encounters"
    Then the load is rejected naming row 2 with a duplicate diagnosis
    And Rook holds no resources from "encounters.csv"

  Scenario: A rejection message names the location without echoing the bad cell
    Given an extract "encounters.csv" whose row 1 has dx_system "pt-0007"
    When the extract is loaded with mapping "encounters"
    Then the load is rejected naming column "dx_system" and row 1
    And the rejection message does not include "pt-0007"

  Scenario: An invisible character in a data cell rejects the whole extract
    Given an extract "encounters.csv" whose row 2 department_code contains an invisible character
    When the extract is loaded with mapping "encounters"
    Then the load is rejected naming column "department_code" and row 2
    And Rook holds no resources from "encounters.csv"
