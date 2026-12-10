@report_extract_kinds
Feature: More resource kinds from report extracts
  Background:
    Given synthetic patients only

  Scenario Outline: A matching extract loads its resource kind with provenance
    Given a "<kind>" mapping and a matching extract with 2 rows
    When the kind extract is loaded through its reference mapping
    Then Rook holds 2 <resource> resources, each recording its extract and row
    Examples:
      | kind       | resource    |
      | labs       | Observation |
      | procedures | Procedure   |

  Scenario: A lab row with an unexpected code system is rejected
    Given a "labs" extract whose row 1 has code system "LOCAL-LAB"
    When the kind extract is loaded through its reference mapping
    Then the load is rejected naming the code system column and row 1