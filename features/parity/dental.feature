# CRS-faithful executable spec (rook#121 translation, rook#99 parity).
# Evidence: docs/measures/dental.md
#   spec: docs/measures/evidence/crs-v26/spec/dental.txt (§2.2.1 Access to Dental Services,
#         §2.2.2 Dental Sealants, §2.2.3 Topical Fluoride)
#   M:    CRS 26.0 routines on the twin (;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18):
#         BGP0D1 (BGPAGEB = $$AGE^AUPNPAT(DFN,BGPBDATE)), BGP0D21, BGP0D211 (DENTSRVD, DVADA),
#         BGP0D3 (I10, I101, I11), BGP0D3A (SEAL, SEALR, SEALDEV, TF)
#   M:    CPT^BGPXDU in BGPXDU.m @ BGP v25.1 Build 98 (superseded) (docs/measures/evidence/crs-v25/evidence.lock.json; the v25.1 form, superseded, of the CPT lookup DENTSRVD calls)
#   populations: docs/measures/evidence/crs-v26/spec/populations.txt (User Population; §1.2.1 age rule)
#   vocabulary: features/parity/VOCABULARY.md (canonical seed facts)
@crs-v26
Feature: Dental GPRA measures (CRS 26.0; §2.2.1–§2.2.3)

  All three GPRA denominators are User Population. Access to Dental Services has
  no age limit; Dental Sealants takes CRS age 2 through 15 and Topical Fluoride
  CRS age 1 through 15, both at the beginning of the report period (BGPBDATE).
  Access counts a documented dental visit in the period; Sealants an intact
  sealant (a sealant code in the period, or IHS Dental Tracking code 0007 in the
  three years to period end); Fluoride one or more topical fluoride applications
  in the period. A dental record with no date is undetermined, never a hit.

  Background:
    Given the report period is 2025-01-01 to 2025-12-31

  Scenario: A documented dental visit counts toward access
    Given a User Population patient "DN-VISIT" aged 30 at period end
    And "DN-VISIT" has RPMS dental code "0000" recorded 2025-06-10
    When the National GPRA report is run
    Then "DN-VISIT" is in the "Dental Access" GPRA numerator

  # 2015-06-01 to 2025-01-01 is 3502 days: CRS age 9 at period start.
  Scenario: A sealant code three years back counts as intact
    Given a User Population patient "DN-SEAL7" born 2015-06-01
    And "DN-SEAL7" has RPMS dental code "0007" recorded 2023-04-01
    When the National GPRA report is run
    Then "DN-SEAL7" is in the "Dental Sealants" GPRA numerator

  # 2008-06-01 to 2025-01-01 is 6058 days: CRS age 16 at period start.
  Scenario: Ages outside the stratum are not in the denominator
    Given a User Population patient "DN-SIXTEEN" born 2008-06-01
    When the National GPRA report is run
    Then "DN-SIXTEEN" is not in the "Topical Fluoride" GPRA denominator
    And "DN-SIXTEEN" is not in the "Dental Sealants" GPRA denominator
    And "DN-SIXTEEN" is in the "Dental Access" GPRA denominator

  Scenario: A dental record with no date is undetermined, not absent
    Given a User Population patient "DN-UNDATED" born 2015-06-01
    And "DN-UNDATED" has a topical fluoride application with no date
    When the National GPRA report is run
    Then "DN-UNDATED" is in the "Topical Fluoride" GPRA denominator
    And "DN-UNDATED" is not in the "Topical Fluoride" GPRA numerator
    And the run counts 1 undetermined dental record

  Scenario: A dental exam counts toward access
    Given a User Population patient "DN-EXAM" aged 40 at period end
    And "DN-EXAM" has a dental exam recorded 2025-03-12
    When the National GPRA report is run
    Then "DN-EXAM" is in the "Dental Access" GPRA numerator

  Scenario: A dental visit CPT counts toward access
    Given a User Population patient "DN-CPT" aged 40 at period end
    And "DN-CPT" has CPT "D0120" recorded 2025-03-12
    When the National GPRA report is run
    Then "DN-CPT" is in the "Dental Access" GPRA numerator

  Scenario: A dental visit before the report period does not count
    Given a User Population patient "DN-EARLY" aged 40 at period end
    And "DN-EARLY" has RPMS dental code "0000" recorded 2024-12-31
    When the National GPRA report is run
    Then "DN-EARLY" is in the "Dental Access" GPRA denominator
    And "DN-EARLY" is not in the "Dental Access" GPRA numerator

  Scenario: A patient outside the User Population is in no dental denominator
    Given an otherwise-qualifying patient "DN-BEN02" aged 9 with beneficiary class "02"
    And "DN-BEN02" has RPMS dental code "0000" recorded 2025-06-10
    When the National GPRA report is run
    Then "DN-BEN02" is not in the "Dental Access" GPRA denominator
    And "DN-BEN02" is not in the "Dental Sealants" GPRA denominator
    And "DN-BEN02" is not in the "Topical Fluoride" GPRA denominator

  # $$FMADD^XLFDT(BGPEDATE,-1096): the 0007 window opens 2022-12-31.
  Scenario: Tracking code 0007 on the first day of the three-year window counts
    Given a User Population patient "DN-SEALEDGE" born 2015-06-01
    And "DN-SEALEDGE" has RPMS dental code "0007" recorded 2022-12-31
    When the National GPRA report is run
    Then "DN-SEALEDGE" is in the "Dental Sealants" GPRA numerator

  Scenario: Tracking code 0007 older than the three-year window does not count
    Given a User Population patient "DN-SEALOLD" born 2015-06-01
    And "DN-SEALOLD" has RPMS dental code "0007" recorded 2022-12-30
    When the National GPRA report is run
    Then "DN-SEALOLD" is not in the "Dental Sealants" GPRA numerator

  # 2009-06-01: 5693 days to 2025-01-01 (CRS age 15), 6057 days to 2025-12-31 (16).
  Scenario: A patient 15 at period start and 16 at period end is in the sealants denominator
    Given a User Population patient "DN-SEAL15" born 2009-06-01
    And "DN-SEAL15" has RPMS dental code "D1351" recorded 2025-08-20
    When the National GPRA report is run
    Then "DN-SEAL15" is in the "Dental Sealants" GPRA denominator
    And "DN-SEAL15" is in the "Dental Sealants" GPRA numerator

  Scenario: A topical fluoride CPT counts
    Given a User Population patient "DN-TFCPT" born 2015-06-01
    And "DN-TFCPT" has CPT "99188" recorded 2025-05-05
    When the National GPRA report is run
    Then "DN-TFCPT" is in the "Topical Fluoride" GPRA numerator

  Scenario: A topical fluoride POV counts toward fluoride and access
    Given a User Population patient "DN-TFPOV" born 2015-06-01
    And "DN-TFPOV" has a topical fluoride POV recorded 2025-05-05
    When the National GPRA report is run
    Then "DN-TFPOV" is in the "Topical Fluoride" GPRA numerator
    And "DN-TFPOV" is in the "Dental Access" GPRA numerator

  # TF^BGP0D3A names 1354 but looks it up by the wrong record number: fail closed.
  Scenario: RPMS dental code 1354 alone is not a topical fluoride application
    Given a User Population patient "DN-TF1354" born 2015-06-01
    And "DN-TF1354" has RPMS dental code "1354" recorded 2025-05-05
    When the National GPRA report is run
    Then "DN-TF1354" is not in the "Topical Fluoride" GPRA numerator
