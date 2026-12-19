Feature: Excel report extracts
  Sites often save report exports as Excel. An .xlsx extract loads through the
  same mapping as its CSV twin: the first sheet, all-or-nothing validation and
  row-numbered errors. No macro or formula is evaluated. Synthetic rows only.

  Background:
    Given synthetic patients only

  Scenario: An xlsx extract loads like its CSV twin
    Given the same 3 synthetic rows saved as CSV and as xlsx
    When each is loaded with mapping "encounters"
    Then both loads hold the same resources

  Scenario: A formula cell is rejected
    Given an xlsx extract whose row 2 visit_date is a formula
    When it is loaded
    Then the load is rejected naming visit_date and row 2
    And Rook holds no resources from "encounters.xlsx"

  Scenario: A workbook carrying a VBA project is rejected as macro-enabled
    Given an xlsx extract that carries a VBA project
    When it is loaded
    Then the load is rejected as macro-enabled
    And Rook holds no resources from "encounters.xlsx"

  Scenario: A macro-enabled file type is rejected without being opened
    Given an extract saved as "encounters.xlsm"
    When it is loaded
    Then the load is rejected as macro-enabled
    And Rook holds no resources from "encounters.xlsm"

  Scenario: A workbook whose zip understates how far it expands is rejected
    Given an xlsx extract whose sheet expands past 64 MiB while its zip headers claim 4 KiB
    When it is loaded
    Then the load is rejected naming the 64 MiB expansion bound
    And Rook holds no resources from "encounters.xlsx"
