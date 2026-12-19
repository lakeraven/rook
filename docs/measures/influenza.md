# Influenza Immunization (CRS 26.0; §2.3.1)

Clause ids (CRS 26.0):

- §1.2.3.1: `populations#criterion-1.2.3.1-1`, `populations#criterion-1.2.3.1-2`, `populations#criterion-1.2.3.1-3`, `populations#criterion-1.2.3.1-4`
- §1.2.1: `populations#criterion-1.2.1-2`
- §2.3.1.3: `influenza#denominator-3`, `influenza#denominator-4`, `influenza#denominator-5`
- §2.3.1.4: `influenza#numerator-1`
- §2.3.1.5: `influenza#definition-influenza-vaccine`, `influenza#definition-contraindication-to-influenza-vaccine`
- §2.3.1.7: `influenza#patient-list-1`, `influenza#patient-list-2`, `influenza#patient-list-3`, `influenza#patient-list-4`

- Spec: `evidence/crs-v26/spec/influenza.txt` (§2.3.1 Influenza)
- Age rule: `evidence/crs-v26/spec/populations.txt` (§1.2.1)
- M: the CRS 26.0 routines read from the CRS twin (`;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18`,
  openrpms image `bcer-9.0-20261203-78e84d9-ydb`). The twin's routines are not committed, so these
  checksums are recorded here, not locked: sha256 of each routine file as read.

  | Routine | sha256 |
  |---|---|
  | `BGP0D3.m` | `169392744280fca451ffff95c16f59f954d8afc3387143aafda490ad47953c68` |
  | `BGP0D37.m` | `44959f906393b452b919fbeaa9ec50381af3983f6ecf3aa624324a663bee5418` |
  | `BGP0D36.m` | `31eff6c23bd2c9b7978115540afffe35599c9e260b16ee7ba4709359b0d94924` |
  | `BGP0UTL1.m` | `3f0df88ef9a0059ebf0948f47fe736ef8b553c8b0617eddf16a4b34e7070c1e0` |
  | `BGP0DU.m` | `a838b97e8908e4347411193c35603bf37f06d615c5457cfe0f8126769b6a4bbb` |

  `BGP0DU.m` is evidence for `CPT^BGP0DU` / `TRAN^BGP0DU`: the `[BGP CPT FLU]` arm, V CPT and V TRANSACTION, dated by
  visit, with BD defaulting to ED-365. `CPT^BGPXDU` (`BGPXDU.m`) is the superseded earlier form of `CPT^BGP0DU`
  (pinned in `evidence/crs-v25/evidence.lock.json`, superseded by CRS 26.0); the parity feature header cites it as
  such, as `dental.feature` does.
- Taxonomies: `[BGP FLU IZ CVX CODES]`, `[BGP CPT FLU]`, `[BGP FLU IZ DXS]` (→ #83–#85). The code lists are the
  §2.3.1.5 text; the twin's taxonomies (`^ATXAX`, read-only) match two of the three exactly and add CVX 338 to
  `[BGP FLU IZ CVX CODES]` (Divergence flags; open question 1).

## CRS 26.0 delta

Current text: `evidence/crs-v26/spec/influenza.txt`.

Rook had no influenza logic before, so no comparison with the superseded text is made here. Targets in the CRS 26.0
text: children 18.3%, adults 21.0% (§2.3.1.6).

## Age

All three strata age at the **report period start**. `I12^BGP0D3` sets `BGPAGEB` (the CRS day-count age,
`PatientRecord#crs_age_on(period.start_date)`) and `BGPAIM=$$AGE^BGP0D36(DFN,2,BGPBDATE)`, the age in completed
calendar months. `AGE^BGP0D36` computes `12*(y2-y1) + (m2-m1)`, less one when the day of month is earlier than the
birth day: integer year/month/day arithmetic (`PatientRecord#crs_age_in_months_on`), not `Date#>>`, which clamps to
month end (born 2024-08-31, on 2025-02-28 that is 5 months, not 6). A date before birth gives no age, so the patient is
in no stratum. §1.2.1 (`evidence/crs-v26/spec/populations.txt`) agrees: age is as of the beginning of the Report Period.

- 6 months through 17 years: `BGPD13` is `BGPAIM>5,BGPAGEB<18,BGPACTUP`.
- 18 and older: `BGPD16` is `BGPAGEB>17,BGPACTUP`.
- 65 and older: `BGPD7` is `BGPAGEB>64,BGPACTUP` (`I12^BGP0D3` line 67). `BGPAGEB` is the CRS age at the period
  start, so a patient who turns 65 during the period is not in it. A 65+ patient is also in the 18+ stratum.

A patient who is 17 at the period start and 18 by its end is in the pediatric stratum only.

## Denominators

Denominators 3, 4 and 5 of §2.3.1.3 (User Population: 6 months-17, 18 and older, 65 and older) are encoded.
Denominators 1 and 2 (Active Clinical) are not: Rook has no Active Clinical population, and `ACTCL^BGP0D1` needs the
site's `^BGPCTRL` 2026 primary (field 11) and secondary (field 12) clinic lists, which Rook does not pin (`BGPD9` is
`BGPAIM>5,BGPAGEB<18,BGPACTCL`, `BGPD17` is `BGPAGEB>17,BGPACTCL`).

**Missing or unparseable birth date (fail closed).** A patient whose `Patient.birthDate` is absent or not a parseable
FHIR date has no CRS age. They are in no influenza denominator (and so no numerator), and `NationalGpraReport#influenza_undetermined_age_patients`
lists the determined User Population patients in this state: "cannot determine age".

This rule is influenza-only. The trio and dental measures still raise `ArgumentError` for such a patient (unchanged,
pre-existing), so a caller that evaluates the whole report fails before reaching the influenza answer. A birth date
after the period start gives a negative CRS age: the patient is in no stratum, but is not listed as "cannot determine
age" (only a missing or unparseable value is).

## Numerator

`FLU^BGP0D37` returns 1 (vaccine) or 3 (contraindication or NMI refusal); both count. Arms:

1. Vaccine, V IMMUNIZATION: CVX in `[BGP FLU IZ CVX CODES]` (§2.3.1.5): 15, 16, 88, 111, 123, 125-128, 135, 140, 141,
   144, 149, 150, 151, 153, 155, 158, 160, 161, 166, 168, 171, 185, 186, 194, 197, 200-202, 205, 231, 320, 333.
2. Vaccine, POV `[BGP FLU IZ DXS]`: ICD-9 V04.8 and V04.81 (old codes).
3. Vaccine, CPT (V CPT or V TRANSACTION) in `[BGP CPT FLU]`: 90630, 90653-90664, 90666, 90668, 90672-90674, 90682,
   90685-90689, 90694, 90724, 90756, G0008, G8108, Q2034-Q2039 (HCPCS G/Q codes ride the CPT system, as RPMS stores
   them in its CPT file).
4. Contraindication (`FLCONT^BGP0D37`): an Immunization-package contraindication for a vaccine whose CVX is in the
   influenza list, reason name exactly `Anaphylaxis` (`Anaphylactic Egg Allergy` does not count), dated from the
   date of birth through the period end, inclusive. An undated one never counts. Only an active, confirmed
   contraindication counts: `clinicalStatus` must have a coding in
   `http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical` and every coding in that system `active`, and
   `verificationStatus` a coding in `http://terminology.hl7.org/CodeSystem/allergyintolerance-verification` and every
   coding in that system `confirmed`. Any other shape (absent, wrong system, text only, non-Hash, mixed) is a plain
   "no". **Divergence flag, decided by the owner:** `FLCONT^BGP0D37` reads no status, so this is stricter than CRS.
5. NMI refusal, dated from the date of birth through the period end, inclusive (DOB..ED). Two forms: an
   Immunization refusal (`NMIREF^BGP0UTL1`) of an influenza vaccine with refusal reason `N` (NOT MEDICALLY
   INDICATED), and a CPT refusal of file 81 whose CPT is in `[BGP CPT FLU]` with refusal
   reason `N`: `FLU^BGP0D37` (BGP0D37.m line 37) calls
   `$$CPTREFT^BGP0UTL1(P,$$DOB^AUPNPAT(P),ED,<[BGP CPT FLU] ien>,"N")`, and `CPTREFT` walks
   `^AUPNPREF("AA",P,81,…)` requiring piece 7 = "N". No other refusal counts.

CVX 338, a zero-padded CVX such as `015`, CPT 90665, 90667, 90675, Q2040 and ICD-10 Z23 do not count.

## Window decision (open question 2)

The text says the vaccine must be documented during the Report Period (§2.3.1.5); `FLU^BGP0D37` sets `BD=ED-365`
(inclusive) to `ED`. Rook uses the intersection, `[max(period start, period end - 365 days), period end]`, inclusive,
so it never counts a vaccine outside the Report Period. For a one-year period ending Dec 31 the window start, ED-365,
is one day before the period start in every year where the 365 days before ED contain no Feb 29 (3 years in 4); in
those years CRS counts a vaccine dated the day before the period start and Rook does not (Divergence flags). For
periods longer than a year the window start is later than the period start and Rook follows CRS.

## Divergence flags

- **CVX 338 (open question 1).** The twin's `[BGP FLU IZ CVX CODES]` adds CVX 338 to the §2.3.1.5 text. Rook keeps the
  text: a 338 Immunization does not count. `[BGP CPT FLU]` and `[BGP FLU IZ DXS]` match the text.
- **Window start, one day (recurring).** In 3 years in 4 (no Feb 29 in the 365 days before ED) CRS counts a vaccine
  dated the day before the period start of a one-year period ending Dec 31 (BD=ED-365 inclusive); Rook does not. A
  recurring one-day parity divergence: fail closed, contract-mandated (the Report Period governs). Pinned by
  `test_vaccine_window_edges_in_a_one_year_period`.
- **Same-day CPT refusal conflict (rook#273).** CRS counts the N refusal: `CPTREFT^BGP0UTL1` has no conflict rule,
  so an N refusal counts even beside an R of the same code on the same day. Rook cannot determine when the
  competitor is a not-done or unreadable-status Procedure that is not itself a clean N refusal (its reason may be R,
  absent or unreadable; fail closed, issue-mandated). Pinned by
  `test_same_day_conflicting_cpt_refusals_for_the_same_code_cannot_be_determined`.
  The Immunization-refusal same-day rule is unchanged: there is no cross-record conflict rule there.

## Fail-closed rules

- Status: an Immunization counts as a vaccine only with `status` `completed`; the only other counted Immunization
  form is the NMI refusal (`not-done` with the NMI reason). `entered-in-error`, any other status, or none never
  counts. A Procedure counts as a vaccine only with status `completed`; the only other counted Procedure form is the
  CPT NMI refusal (`not-done`, every CPT-system coding in `[BGP CPT FLU]`, every `pcc-refusal-reason` coding `N`).
  An influenza-coded Immunization or Procedure dated in the vaccine window, or undated or unparseable, whose status is outside its FHIR R4 value
  set, `unknown`, absent or not a String is status-unknown: it never counts and gives the "cannot determine" gap (it
  does not change `undetermined_influenza_records`). Unreadable records never count and give the "cannot determine"
  gap as well: an NMI-reason influenza Immunization or CPT Procedure with an unknown or absent status dated
  birth..period end, and the conflicting codings and malformed verification below.
- Attribution, all five arms. `Immunization` and `AllergyIntolerance` attach by `patient.reference` only (a `subject` or
  `beneficiary` is ignored); a `patient.type` that is present must be `Patient`, a reference whose type segment is not
  `Patient` attaches to no one, and `Patient/` (no id) attaches to no one. A flu CPT `Procedure` or flu ICD-9 POV
  `Condition` is influenza evidence only when its `subject.reference` names a Patient (type segment, when present, is
  `Patient`; `Group/x`, `Practitioner/x`, `Encounter/x` are nobody's evidence, and are not counted undetermined),
  and its `subject.type`, when present, must be `Patient` (a `Group` type does not count; no `type` still does). Trio and
  dental attribution is unchanged.
- Verification: a POV that is not verified never counts (a contraindication follows the active and confirmed rule
  above instead, and is never undetermined for status). A well-formed `entered-in-error` or `refuted`
  `verificationStatus` coding rejects it (plain absence text); a Hash with no `coding` (text only, `{}`) or an absent
  status is verified; a status that is present but malformed (not a Hash, a `coding` that is not an Array, a non-Hash
  entry) never counts and, in the vaccine window, gives the
  "cannot determine" gap (`docs/measures/fhir-mapping.md`, verification rule).
- Conflicting codings fail closed on every arm. Within the one system an arm classifies by (CVX for Immunizations,
  CPT for Procedures, ICD-9 for POVs, the `rpms-immunization-contraindication` system across all reaction manifestations
  for contraindications), evidence needs at least one influenza (or `Anaphylaxis`) code and every code in that system
  to agree; codings in other systems are ignored. A record with an influenza code beside another in that system never
  counts and, dated in its window or undated, gives the "cannot determine" gap (a contraindication only when active and
  confirmed). Likewise an NMI refusal, Immunization or CPT, needs every `pcc-refusal-reason` coding to be `N` (at least
  one). A not-done CPT Procedure is read like the Immunization refusal: conflicting CPT codings on a record that
  carries reason `N`, or conflicting refusal reasons on an influenza CPT, are undetermined when dated birth..period
  end or undated. A CPT NMI refusal that shares a parseable calendar date and a `[BGP CPT FLU]` code with another
  not-done or unreadable-status Procedure that is not itself a clean N refusal (reason R, absent or unreadable) does not count, and the
  patient cannot be determined when that date is in birth..period end (Divergence flags). The Immunization refusal
  has no cross-record conflict rule. A record that fails only because of such a conflict (for example CVX 115 beside
  150, or reasons R and N) never counts and gives the "cannot determine" gap. A conflicting record is undetermined only when it would otherwise be read: a completed or
  unknown-status Immunization or Procedure, a not-done NMI refusal (Immunization or CPT), a verified or
  malformed-verification POV, or an active and confirmed contraindication. It must be dated in its window or, for
  completed, not-done, verified and active-confirmed records, undated; an unknown-status record is undetermined when
  dated in its window or undated or unparseable. A contraindication needs
  every coding of each status concept, in any or no system, to carry the wanted code (`active`, `confirmed`) with at
  least one in the HL7 system, otherwise it is a plain "no" (never undetermined). Codes must be Strings and match exactly (no padding or whitespace folding), under the declared
  system.
- Dates are read with `PatientRecord.parse_fhir_date` after the record is classified by status or form and code. A
  qualifying influenza record, including a CPT NMI refusal, with no parseable date (missing or malformed) never counts,
  never raises, and is counted by `NationalGpraReport#undetermined_influenza_records` (across every patient record,
  held-out patients included). "Same day" is the calendar date part of each `performedDateTime` as
  `PatientRecord.parse_fhir_date` reads it (no zone conversion); a competitor with no parseable date is not a same-day
  conflict (the issue's rule is same-day, and CRS counts the N refusal regardless); a refusal excluded by the rule is
  dated, so it never enters the undated count. A non-influenza record's date is never read.
- Immunizations (not `entered-in-error`) with no coding in the CVX system carrying a String code are counted by
  `#unclassified_immunizations`: Rook cannot tell whether they are influenza. They never count.
- Care gaps: a denominator patient outside the numerator who has an undated qualifying record, an unknown-status or
  conflicting record (read only as described above), a malformed POV verificationStatus or an unclassified
  Immunization gets a reason saying Rook cannot determine the answer; otherwise the reason is "No influenza vaccine,
  contraindication or NMI refusal documented".
- Influenza is not in `results`, `memberships`, the renderers or the golden master until twin parity; it is computed
  through `influenza_results` and the label lookup only (`Influenza 6 months-17`, `Influenza 18+`, `Influenza 65+`).

## Patient lists (§2.3.1.7)

Four lists, named by `NationalGpraReport::INFLUENZA_PATIENT_LISTS` and read through `patient_list(name)` /
`on_patient_list?(id, name)` (PatientRecords in resource order):

- `influenza 6 months-17 with vaccination, contraindication or NMI refusal`
- `influenza 6 months-17 without vaccination, contraindication or NMI refusal`
- `influenza 18+ with vaccination, contraindication or NMI refusal`
- `influenza 18+ without vaccination, contraindication or NMI refusal`

Membership comes from the rates, never a second implementation: a "with" list is the stratum's numerator, a "without"
list its denominator minus the numerator minus the undetermined patients, all from the same measure objects and
denominator base `influenza_results` uses (so held-out patients, DEMO patients and patients under 6 months are on no
list, and every list is empty while an undetermined Encounter is unattributed).

Denominator 5 (65+) has no list: its patients are on the 18+ lists and in the 18+ undetermined section. A User
Population patient with no usable birth date is in no influenza denominator, so on no list and in no undetermined
section; they are reported through `influenza_undetermined_age_patients` ("cannot determine age").

A denominator patient outside the numerator whose answer Rook cannot determine
(`PatientRecord#undetermined_influenza_evidence?`) is on neither list. `influenza_undetermined_list(label)` (label
`Influenza 6 months-17` or `Influenza 18+`; any other label, `Influenza 65+` included, raises ArgumentError) returns
them as `CareGap` entries whose reason is the measure's gap reason ("... cannot determine whether an influenza vaccine, contraindication or NMI refusal was documented"). One
predicate makes both the section and the exclusion from "without", so for each stratum

    without + undetermined = denominator - numerator

The lists and the undetermined section are not in `results`, `memberships`, the renderers or the golden master.

## Not encoded (fail closed; open questions)

1. A refusal recorded against the Immunization file entry, which the M resolves through `^AUTTIMM("C",CVX)`, versus
   any CVX: Rook accepts a refusal Immunization whose CVX is in the influenza list.

## Out of scope

- Denominators 1 and 2 (Active Clinical); a 65+ patient list (§2.3.1.7 names none); twin parity recording.
