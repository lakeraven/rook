@report_extract_kinds
Feature: More resource kinds from report extracts
  Background:
    Given synthetic patients only

  Scenario Outline: A matching extract loads its resource kind with provenance
    Given a "<kind>" mapping and a matching extract with 2 rows
    When the extract is loaded
    Then Rook holds 2 <resource> resources, each recording its extract and row
    Examples:
      | kind       | resource    |
      | labs       | Observation |
      | procedures | Procedure   |
      | vitals     | Observation |

  Scenario: A lab row with an unexpected code system is rejected
    Given a "labs" extract whose row 1 has code system "LOCAL-LAB"
    When the extract is loaded
    Then the load is rejected naming the code system column and row 1

  Scenario Outline: A lab row whose LOINC code is not a laboratory observation is rejected
    Given a "labs" extract whose row 1 has LOINC code "<code>"
    When the extract is loaded
    Then the load is rejected naming the lab code column and row 1 without echoing the code
    Examples:
      | code     |
      | 85354-9  |
      | 8480-6   |
      | 8462-4   |
      | 44261-6  |
      | 82810-3  |