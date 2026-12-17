# rook#257: influenza joins the CRS golden master and the parity table.
@harness @parity-table
Feature: Influenza parity

  Scenario: Influenza rows match CRS on every platform
    Given the CRS 26.0 golden master recorded from the twin includes influenza
    When the parity table is regenerated
    Then "Influenza 6 months-17" and "Influenza 18+" read "matches CRS" for every platform

  Scenario: A twin run without influenza rows fails the recording
    Given a twin CRS output with no influenza rows
    When the golden master is recorded
    Then the recording fails naming the missing influenza measures