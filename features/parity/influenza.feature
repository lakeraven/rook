# CRS-faithful executable spec (rook#256 translation, rook#99 parity).
# Evidence: docs/measures/influenza.md
#   spec: docs/measures/evidence/crs-v26/spec/influenza.txt (§2.3.1 Influenza)
#   M:    CRS 26.0 routines on the twin (;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18):
#         BGP0D3 (I12: BGPAIM, BGPD13, BGPD16, BGPD7), BGP0D37 (FLU, FLCONT), BGP0D36 (AGE),
#         BGP0UTL1 (NMIREF, CPTREFT)
#   M:    CPT^BGPXDU in BGPXDU.m @ BGP v25.1 Build 98 (superseded) (docs/measures/evidence/crs-v25/evidence.lock.json; the v25.1 form, superseded, of the CPT lookup behind the [BGP CPT FLU] arm)
#   populations: docs/measures/evidence/crs-v26/spec/populations.txt (User Population; §1.2.1 age rule)
#   vocabulary: features/parity/VOCABULARY.md (canonical seed facts)
@crs-v26
Feature: Influenza GPRA measures (CRS 26.0; §2.3.1)

  Both GPRA denominators are User Population: ages 6 months through 17 years
  (at least 6 completed months and CRS age 17 or less at the beginning of the
  report period) and CRS age 18 and older at the beginning of the report period.
  The numerator counts an influenza vaccine documented in the report period (no
  earlier than 365 days before period end), an "Anaphylaxis" contraindication to
  influenza vaccine documented any time before the end of the report period, or a
  documented NMI refusal. No other refusal counts. An influenza record with no
  date is undetermined, never a hit.

  Denominator 5 (rook#274) is User Population with CRS age 65 or older at the
  beginning of the report period; it is not GPRA-marked, and a 65+ patient is
  also in the 18+ GPRA denominator. A patient with no birth date has no CRS age:
  they are in no influenza denominator and Rook reports that it cannot determine
  their age.

  Background:
    Given the report period is 2025-01-01 to 2025-12-31

  Scenario: A child vaccinated during the report period is in the numerator
    Given a User Population patient "FLU-CHILD" aged 4 at period end
    And "FLU-CHILD" has influenza vaccine CVX "150" recorded 2025-10-15
    When the National GPRA report is run
    Then "FLU-CHILD" is in the "Influenza 6 months-17" GPRA denominator
    And "FLU-CHILD" is in the "Influenza 6 months-17" GPRA numerator
    And "FLU-CHILD" is not in the "Influenza 18+" GPRA denominator

  Scenario: An anaphylaxis contraindication documented years earlier counts
    Given a User Population patient "FLU-CONTRA" aged 40 at period end
    And "FLU-CONTRA" has an "Anaphylaxis" contraindication to influenza vaccine recorded 2019-03-01
    When the National GPRA report is run
    Then "FLU-CONTRA" is in the "Influenza 18+" GPRA denominator
    And "FLU-CONTRA" is in the "Influenza 18+" GPRA numerator

  # Recorded divergence: this scenario encodes an owner decision that is
  # stricter than FLCONT^BGP0D37, which reads no status, so CRS would count
  # this patient. See docs/measures/influenza.md.
  Scenario: An inactive anaphylaxis contraindication does not count
    Given a User Population patient "FLU-CONTRA-INACTIVE" aged 40 at period end
    And "FLU-CONTRA-INACTIVE" has an inactive "Anaphylaxis" contraindication to influenza vaccine recorded 2019-03-01
    When the National GPRA report is run
    Then "FLU-CONTRA-INACTIVE" is in the "Influenza 18+" GPRA denominator
    And "FLU-CONTRA-INACTIVE" is not in the "Influenza 18+" GPRA numerator

  Scenario: A refusal that is not NMI does not count
    Given a User Population patient "FLU-REFUSED" aged 40 at period end
    And "FLU-REFUSED" has an influenza vaccine refusal with reason "R" recorded 2025-10-01
    When the National GPRA report is run
    Then "FLU-REFUSED" is in the "Influenza 18+" GPRA denominator
    And "FLU-REFUSED" is not in the "Influenza 18+" GPRA numerator

  Scenario: An influenza vaccine with no date is undetermined, not a hit
    Given a User Population patient "FLU-UNDATED" aged 30 at period end
    And "FLU-UNDATED" has influenza vaccine CVX "150" with no date
    When the National GPRA report is run
    Then "FLU-UNDATED" is in the "Influenza 18+" GPRA denominator
    And "FLU-UNDATED" is not in the "Influenza 18+" GPRA numerator
    And the run counts 1 undetermined influenza record

  Scenario: A vaccine from the previous season does not count
    Given a User Population patient "FLU-PRIOR" aged 10 at period end
    And "FLU-PRIOR" has influenza vaccine CVX "150" recorded 2024-11-01
    When the National GPRA report is run
    Then "FLU-PRIOR" is in the "Influenza 6 months-17" GPRA denominator
    And "FLU-PRIOR" is not in the "Influenza 6 months-17" GPRA numerator

  Scenario: An NMI refusal counts
    Given a User Population patient "FLU-NMI" aged 40 at period end
    And "FLU-NMI" has an influenza vaccine refusal with reason "N" recorded 2025-10-01
    When the National GPRA report is run
    Then "FLU-NMI" is in the "Influenza 18+" GPRA numerator

  Scenario: An influenza vaccine CPT counts
    Given a User Population patient "FLU-CPT" aged 40 at period end
    And "FLU-CPT" has CPT "90686" recorded 2025-10-15
    When the National GPRA report is run
    Then "FLU-CPT" is in the "Influenza 18+" GPRA numerator

  Scenario: A dated CPT NMI refusal counts
    Given a User Population patient "FLU-CPT-NMI" aged 30 at period end
    And "FLU-CPT-NMI" has an influenza vaccine CPT "90686" refusal with reason "N" recorded 2025-10-01
    When the National GPRA report is run
    Then "FLU-CPT-NMI" is in the "Influenza 18+" GPRA numerator

  Scenario: A refusal with another reason does not count
    Given a User Population patient "FLU-CPT-R" aged 30 at period end
    And "FLU-CPT-R" has an influenza vaccine CPT "90686" refusal with reason "R" recorded 2025-10-01
    When the National GPRA report is run
    Then "FLU-CPT-R" is not in the "Influenza 18+" GPRA numerator

  # Recorded divergence: CPTREFT^BGP0UTL1 has no conflict rule, so CRS counts
  # the N refusal; Rook cannot determine (issue rook#273, fail closed; see
  # docs/measures/influenza.md).
  Scenario: Conflicting reasons cannot be determined
    Given a User Population patient "FLU-CPT-CONFLICT" aged 30 at period end
    And "FLU-CPT-CONFLICT" has an influenza vaccine CPT "90686" refusal with reason "N" recorded 2025-10-01
    And "FLU-CPT-CONFLICT" has an influenza vaccine CPT "90686" refusal with reason "R" recorded 2025-10-01
    When the National GPRA report is run
    Then "FLU-CPT-CONFLICT" is not in the "Influenza 18+" GPRA numerator
    And "FLU-CPT-CONFLICT" has a "Influenza 18+" care gap saying Rook cannot determine the answer

  Scenario: An undated refusal is undetermined
    Given a User Population patient "FLU-CPT-UNDATED" aged 30 at period end
    And "FLU-CPT-UNDATED" has an influenza vaccine CPT "90686" refusal with reason "N" with no date
    When the National GPRA report is run
    Then "FLU-CPT-UNDATED" is not in the "Influenza 18+" GPRA numerator
    And the run counts 1 undetermined influenza record

  # rook#274: denominator 5. Aged 70 at period end is born 1955-07-01 (the
  # step backs off 183 days): 25387 days to 2025-01-01, CRS age 69 at the start.
  Scenario: A User Population patient aged 65 or older is in denominators 4 and 5
    Given a User Population patient "FLU-ELDER" aged 70 at period end
    When the National GPRA report is run
    Then "FLU-ELDER" is in the "Influenza 18+" GPRA denominator
    And "FLU-ELDER" is in the "Influenza 65+" denominator
    And "FLU-ELDER" is not in the "Influenza 6 months-17" GPRA denominator

  # 1960-01-01 -> 2025-01-01 is 23742 days: CRS age 65 on the period start.
  Scenario: CRS age 65 on the first day of the report period counts
    Given a User Population patient "FLU-ELDER-65" born 1960-01-01
    When the National GPRA report is run
    Then "FLU-ELDER-65" is in the "Influenza 65+" denominator

  # 1960-01-02 -> 2025-01-01 is 23741 days: CRS age 64, though 65 by period end.
  Scenario: Turning 65 during the report period does not count
    Given a User Population patient "FLU-ELDER-64" born 1960-01-02
    When the National GPRA report is run
    Then "FLU-ELDER-64" is not in the "Influenza 65+" denominator
    And "FLU-ELDER-64" is in the "Influenza 18+" GPRA denominator

  Scenario: A patient 65 or older vaccinated during the report period is in the 65+ numerator
    Given a User Population patient "FLU-ELDER-VAX" aged 70 at period end
    And "FLU-ELDER-VAX" has influenza vaccine CVX "150" recorded 2025-10-15
    When the National GPRA report is run
    Then "FLU-ELDER-VAX" is in the "Influenza 65+" numerator

  Scenario: A missing birth date is undetermined
    Given a User Population patient "FLU-NODOB" with no birth date
    And "FLU-NODOB" has influenza vaccine CVX "150" recorded 2025-10-15
    When the National GPRA report is run
    Then "FLU-NODOB" is in no influenza denominator
    And "FLU-NODOB" is reported as "cannot determine age"

  # rook#275: the four §2.3.1.7 patient lists ("2.3.1.7 Patient Lists" in the spec extract cited above),
  # built from the same membership as the rates. A patient whose answer Rook cannot
  # determine is shown in an undetermined section with the gap reason, never on a
  # "without" list. Ages are taken at the beginning of the report period.
  Scenario: Influenza patient lists: Lists match the rates
    Given a User Population patient "FLU-LIST-PED-W" born 2015-06-01
    And "FLU-LIST-PED-W" has influenza vaccine CVX "150" recorded 2025-10-15
    And a User Population patient "FLU-LIST-PED-N" born 2015-06-01
    And a User Population patient "FLU-LIST-ADL-W" born 1984-06-01
    And "FLU-LIST-ADL-W" has influenza vaccine CVX "150" recorded 2025-10-15
    And a User Population patient "FLU-LIST-ADL-N" born 1984-06-01
    And a User Population patient "FLU-LIST-ADL-N2" born 1984-06-01
    When the National GPRA report is run
    Then each influenza "with" list's count equals its rate's numerator
    And each influenza "without" list's count equals its rate's denominator minus numerator
    And the "influenza 18+ without vaccination, contraindication or NMI refusal" patient list is "FLU-LIST-ADL-N, FLU-LIST-ADL-N2"

  Scenario: Influenza patient lists: An undetermined patient is marked, not listed as "without"
    Given a User Population patient "FLU-LIST-ADL-U" born 1984-06-01
    And "FLU-LIST-ADL-U" has influenza vaccine CVX "150" with no date
    When the National GPRA report is run
    Then "FLU-LIST-ADL-U" is in the "Influenza 18+" GPRA denominator
    And "FLU-LIST-ADL-U" is on no influenza "without" list
    And "FLU-LIST-ADL-U" is in the "Influenza 18+" undetermined section with the gap reason

  Scenario: Influenza patient lists: Pediatric and adult lists are split by the CRS age rule
    Given a User Population patient "FLU-LIST-PED-17" born 2007-06-01
    And "FLU-LIST-PED-17" has influenza vaccine CVX "150" recorded 2025-10-15
    And a User Population patient "FLU-LIST-ADL-18" born 2006-06-01
    And "FLU-LIST-ADL-18" has influenza vaccine CVX "150" recorded 2025-10-15
    When the National GPRA report is run
    Then "FLU-LIST-PED-17" is on the "influenza 6 months-17 with vaccination, contraindication or NMI refusal" patient list
    And "FLU-LIST-PED-17" is on no influenza "18+" list
    And "FLU-LIST-ADL-18" is on the "influenza 18+ with vaccination, contraindication or NMI refusal" patient list
    And "FLU-LIST-ADL-18" is on no influenza "6 months-17" list
