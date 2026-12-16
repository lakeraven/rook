@continuity_gpra
Feature: Build continuity runs from National GPRA evaluations of FHIR data

  A run is built from each source's FHIR resource set by evaluating the
  National GPRA report over it. Patients are joined on a shared identifier,
  not on each system's own resource ids.

  Background:
    Given synthetic patients only
    And RPMS-sourced and Epic-sourced FHIR data for the same reporting period

  Scenario: A clinic mapping gap in the FHIR data is explained
    Given the Epic-sourced FHIR data has 2 patients whose encounters lost their IHS clinic code and class
    When a run is built from each FHIR data set
    And the runs are compared
    Then the affected patients leave the "Depression Screening 18+" denominator
    And each affected patient's difference is explained and its reasons include "unmapped clinic"

  # rook#255: a missing beneficiary class is "could not determine", never
  # "not 01", so the patient is held out and the run cannot be compared.
  Scenario: A lost beneficiary status is not determined
    Given the Epic-sourced FHIR data loses the beneficiary status of 1 patient
    When a run is built from each FHIR data set
    Then the Epic-sourced run built from the FHIR data is unreadable
    And the Epic-sourced run's reason says "1 patients could not be determined"
    When the runs are compared
    Then every measure reads "not determined"

  Scenario: A patient missing from the Epic-sourced data is unexplained
    Given the Epic-sourced FHIR data has no Patient resource for 1 patient present before
    When a run is built from each FHIR data set
    And the runs are compared
    Then the affected patients leave the "Depression Screening 18+" denominator
    And each affected patient's difference is unexplained
    And the unexplained count is 1

  Scenario: Data that cannot be evaluated is not zero
    Given the Epic-sourced FHIR data has an unparseable date
    When a run is built from each FHIR data set
    Then the Epic-sourced run built from the FHIR data is unreadable
    When the runs are compared
    Then every measure reads "not determined"

  Scenario: A versioned reference is not a missing visit
    Given the Epic-sourced FHIR data has an encounter that refers to its patient by a versioned reference
    When a run is built from each FHIR data set
    Then the Epic-sourced run built from the FHIR data is unreadable
    And the Epic-sourced run's reason names that encounter
    When the runs are compared
    Then every measure reads "not determined"
