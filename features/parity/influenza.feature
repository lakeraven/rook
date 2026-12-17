# CRS-faithful executable spec (rook#256 translation, rook#99 parity).
# Evidence: docs/measures/influenza.md
#   spec: docs/measures/evidence/crs-v26/spec/influenza.txt (§2.3.1 Influenza)
#   M:    CRS 26.0 routines on the twin (;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18):
#         BGP0D3 (I12: BGPAIM, BGPD13, BGPD16), BGP0D37 (FLU, FLCONT), BGP0D36 (AGE),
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
