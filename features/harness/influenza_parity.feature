# rook#257: influenza joins the CRS golden master and the parity table.
#
# The issue's Done-when says influenza matches CRS "for every platform". Scenario 1
# reads that as: crs_parity is "matches CRS" (the table derives it from rpms, the
# only platform CRS runs on), rpms has no mismatches, and every mismatch on the five
# commercial platforms carries a recorded cause in mismatch_causes.yml. Those
# platforms lack the supplemental facts influenza needs, so their cells are not
# expected to be 0; a green run is not six-platform parity.
@harness @parity-table
Feature: Influenza parity

  Scenario: Influenza rows match CRS on rpms, and every other platform's mismatch is explained
    Given the CRS 26.0 golden master recorded from the twin includes influenza
    When the parity table is regenerated
    Then "Influenza 6 months-17" and "Influenza 18+" read "matches CRS" on rpms with every other platform's mismatch explained by a recorded cause

  Scenario: A twin run without influenza rows fails the recording
    Given a twin CRS output with no influenza rows
    When the golden master is recorded
    Then the recording fails naming the missing influenza measures
