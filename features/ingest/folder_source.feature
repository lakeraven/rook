Feature: Load report extracts from a folder by declared load mode

  Background:
    Given synthetic patients only

  Scenario: An incremental weekly file is appended
    Given a mapping "appointments" with load mode "append"
    And week "2027-01-04" is already loaded from the folder
    When the folder has the file for week "2027-01-11"
    Then both weeks are loaded and neither is duplicated

  Scenario: A cumulative snapshot replaces the previous one
    Given a mapping "patients" with load mode "replace"
    When a newer "patients" snapshot is in the folder and passes its mapping
    Then only the newer snapshot is active

  Scenario: A banner row is skipped by declaration
    Given a mapping "encounters" that skips 1 preamble row
    When a file with a banner first row is in the folder
    Then the file loads with its header taken from row 2

  Scenario: A gap in weekly periods is reported
    Given weeks "2027-01-04" and "2027-01-18" are loaded for "appointments"
    When the run finishes
    Then the run log reports week "2027-01-11" as missing

  Scenario: A file that doesn't match its mapping loads nothing
    Given a mapping "encounters" with a declared column "visit_date"
    When a file without "visit_date" is in the folder
    Then nothing from that file is loaded
    And the run log names the file and the missing column

  Scenario: The folder is never changed
    When a run finishes
    Then every file in the folder has its original name, location and content
