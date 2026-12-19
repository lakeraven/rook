# Parity step vocabulary — canonical seed facts

Every Given step maps to a **deterministic** bundle of PCC/BHS-level facts, so
the rook driver and the CRS FileMan-seeding driver (#99) materialize the SAME
patient from the same scenario. A driver may not invent or default anything not
listed here; a fact a scenario needs that this vocabulary can't express gets a
new explicit step, never a looser parse.

## Patient macros

**`a User Population patient "X" aged N at period end`**
- Sex female; use `a male User Population patient …` to override.
- Born exactly `period_end − N years − 183 days` (mid-year offset keeps the age
  unambiguous at both period boundaries).
- Beneficiary 01 (AI/AN); resides in a community in the site's GPRA community
  taxonomy; alive at period end.
- One qualifying User-Population visit: **ambulatory** (service category A),
  general clinic (code 01), dated `period_start − 6 months`.
- NOT Active Clinical unless visits added by other steps qualify it (User
  Population requires one visit in 3 years; Active Clinical requires two
  face-to-face medical-clinic visits, one core — seed only what's stated).

**`a User Population patient "X" born <date>`**
- Sex female; use `a male User Population patient …` to override.
- `birthDate` is `<date>` (ISO-8601), so Depression Screening can age the
  patient at the report period start.
- Beneficiary 01 (AI/AN); resides in a community in the site's GPRA community
  taxonomy; alive at period end.
- One qualifying User-Population visit: **ambulatory** (service category A),
  general clinic (code 01), dated `period_start + 151 days`.

**`a User Population patient "X" with no birth date`**
- As `born <date>`, but the Patient resource carries no `birthDate` (rook#274):
  Rook cannot compute a CRS age for the patient.

**`a qualifying GPRA diabetic patient "X"`** ≡ User Population patient aged 50
(above) + diabetes POV (below) first recorded `2018-06-15` + diabetes Problem
List entry (population status `active`, filed as Chronic, entered `2018-06-15`)
+ 2 ambulatory visits (service category A, clinic 01) during the period at
`period_start + 60d` and `period_start + 240d`.

**`an otherwise-qualifying patient "X" aged N with beneficiary class "<c>"`** /
**`an otherwise-qualifying patient "X" aged N outside the GPRA community taxonomy`**
— the User Population macro with exactly one attribute changed (beneficiary
class, or community flag false). For population-fence scenarios.

**`a qualifying GPRA hypertensive patient "X"`** ≡ User Population patient aged
62 (above) + hypertension POV (below) recorded `period_start + 30d`; no ESRD
facts; not pregnant.

## Clinical facts (one step, one FileMan-shaped fact)

| Step phrase | Canonical fact |
|---|---|
| `has a diabetes POV first recorded <date>` | V POV ICD-10 **E11.9** on an ambulatory visit (svc cat A, clinic 01) dated `<date>` |
| `has a diabetes Problem List entry with status "<s>" entered <date>` | Problem List **E11.9**, status `<s>`, date entered `<date>`, no onset date |
| `has a diabetes Problem List entry with status "<s>" onset <d1> entered <d2>` | Problem List **E11.9**, status `<s>`, onset `<d1>`, date entered `<d2>` |
| `has a hypertension Problem List entry with status "<s>" entered <date>` | Problem List **I10**, status `<s>`, date entered `<date>`, no onset date |
| `has a depression screening POV recorded <date>` | V POV ICD-10 **Z13.31**, ambulatory visit dated `<date>` |
| `has an EPDS measurement recorded <date>` | V MEASUREMENT type **EPDS** (score 6) on an ambulatory visit dated `<date>` |
| `has a hypertension POV recorded <date>` | V POV ICD-10 **I10**, ambulatory visit (svc cat A, clinic 01) dated `<date>` |
| `has an ESRD diagnosis recorded <date>` | V POV ICD-10 **N18.6**, ambulatory visit dated `<date>` |
| `is documented currently pregnant during the report period` | Reproductive Factors "Currently Pregnant" = Yes, recorded `period_start + 30d` |
| `has an A1c lab result of <v> resulted <date>` | V LAB, test in site taxonomy `DM AUDIT HGB A1C TAX` (LOINC **4548-4**), result `<v>`, result date/time `<date> 09:00` |
| `has an A1c lab test with no result on <date>` | Same test, blank result, visit date `<date> 08:00` |
| `has no A1c documented during the report period` | Absence — seed nothing |
| `has CPT "<code>" recorded <date>` | V CPT `<code>` dated `<date>` (visit linkage deferred — the driver emits a Procedure without an Encounter until the contract carries lab/CPT visit links) |
| `has a BP reading of <s>/<d> on <date> at an ambulatory visit` | V MEASUREMENT type BP `<s>/<d>` on an ambulatory visit (svc cat A, clinic 01 — **never ER/clinic 30**: ER handling of BP readings is an OPEN #99 question, so seeds stay on unambiguous visits; the engine does not yet enforce an ER exclusion) dated `<date>` |
| `has no BP reading during the report period` | Absence — seed nothing |
| `has <n> ambulatory visit(s) during the report period` | `<n>` visits, svc cat A, clinic 01, evenly spaced from `period_start + 60d` |
| `has <n> hospitalization(s) during the report period` | `<n>` visits, class `IMP` (svc cat H), clinic 01, evenly spaced from `period_start + 60d` |
| `has a BP reading of <s>/<d> on <date> at an ER visit` | Same BP fact on a visit with **clinic 30** (excluded setting) |
| `has a BP reading of <s>/<d> on <date> referencing an encounter not in the data` | Same BP fact whose visit link points at a visit id that is not in the data (rook#251: unresolved, never counted) |
| `has a BP reading of <s>/<d> on <date> with no encounter reference` | Same BP fact with no visit link at all (rook#251: unresolved, never counted) |
| `has an ambulatory visit with no id on <date>` | Visit svc cat A, clinic 01, dated `<date>`, emitted with no Encounter id (nothing can reference it) |
| `has an ER visit with no id on <date>` | Visit svc cat A, **clinic 30**, dated `<date>`, emitted with no Encounter id (nothing can reference it) |
| `died on <date>` | `Patient.deceasedDateTime` = `<date>` |
| `has a PHQ-9 measurement recorded <date>` | V MEASUREMENT type **PHQ9** (score 4) on an ambulatory visit dated `<date>` |
| `has a mood disorder POV recorded <date>` | V POV ICD-10 **F32.9**, ambulatory visit dated `<date>` (distinct visit per step) |
| `has a BHS depression screening (problem code 14.1) recorded <date>` | BHS visit, problem code 14.1, dated `<date>` |
| `has a BH depression screening exam recorded <date> with result "<r>"` | BHS record, exam code 36, result `<r>` (`^AMHREC` result field), dated `<date>` |
| `has no depression screening during the report period` | Absence — seed nothing |
| `has no hypertension Problem List entry` | Absence — seed nothing |
| `has RPMS dental code "<c>" recorded <date>` | V DENTAL, RPMS Dental/ADA code `<c>` exactly as RPMS stores it (e.g. `0000`, `0007`, `D1351`), on an ambulatory visit (svc cat A, clinic 01) dated `<date>`; the `Procedure` (system `https://terminology.lakeraven.com/CodeSystem/rpms-dental-ada`) references that visit |
| `has a dental exam recorded <date>` | V EXAM, PCC exam code **30** (dental exam), on an ambulatory visit dated `<date>` (`Observation`, system `https://terminology.lakeraven.com/CodeSystem/pcc-exam`) |
| `has a topical fluoride POV recorded <date>` | V POV ICD-10 **Z29.3**, ambulatory visit dated `<date>` |
| `has a topical fluoride application with no date` | V DENTAL RPMS Dental/ADA code **D1206** with no visit date (no visit seeded, no `performedDateTime`): an undetermined dental record |
| `has influenza vaccine CVX "<c>" recorded <date>` | V IMMUNIZATION, CVX `<c>` exactly as RPMS stores it (no padding), on an ambulatory visit (svc cat A, clinic 01) dated `<date>`; the `Immunization` (status `completed`, `vaccineCode` system `http://hl7.org/fhir/sid/cvx`, `occurrenceDateTime` `<date>`) references that visit |
| `has influenza vaccine CVX "<c>" with no date` | V IMMUNIZATION, CVX `<c>`, with no visit date (no visit seeded, no `occurrenceDateTime`): an undetermined influenza record |
| `has an influenza vaccine refusal with reason "<r>" recorded <date>` | PCC refusal of immunization CVX **88** (influenza, unspecified formulation), refusal reason `<r>` (`N` is NOT MEDICALLY INDICATED), refusal date `<date>`, no visit: an `Immunization` with status `not-done` and `statusReason` system `https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason` code `<r>` |
| `has an influenza vaccine CPT "<code>" refusal with reason "<r>" recorded <date>` | PCC refusal of CPT (file **81**) in `[BGP CPT FLU]`, refusal reason `<r>` (`N` is NOT MEDICALLY INDICATED), refusal date `<date>`, no visit: a `Procedure` with status `not-done`, `code` system `http://www.ama-assn.org/go/cpt`, `statusReason` system `https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason` code `<r>`, `performedDateTime` `<date>`, `subject` `Patient/<id>`. Two such refusals of the same code on the same date with `N` and another reason are the recorded rook#273 divergence (CRS counts the N refusal; Rook cannot determine) |
| `has an influenza vaccine CPT "<code>" refusal with reason "<r>" with no date` | The same CPT refusal with no `performedDateTime`: an undetermined influenza record |
| `has an "<reason>" contraindication to influenza vaccine recorded <date>` | Immunization-package contraindication (BI PATIENT CONTRAINDICATIONS) to CVX **88**, reason `<reason>` exactly as RPMS names it (e.g. `Anaphylaxis`), dated `<date>`, no visit: an `AllergyIntolerance` whose `code` is the CVX and whose `reaction.manifestation` is system `https://terminology.lakeraven.com/CodeSystem/rpms-immunization-contraindication` code `<reason>`, with `clinicalStatus` `active` (system `http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical`) and `verificationStatus` `confirmed` (system `http://terminology.hl7.org/CodeSystem/allergyintolerance-verification`) |
| `has an inactive "<reason>" contraindication to influenza vaccine recorded <date>` | The same contraindication with `clinicalStatus` `inactive`: only an active, confirmed contraindication counts. A recorded divergence: an owner decision stricter than `FLCONT^BGP0D37`, which reads no status, so CRS would count this patient (see docs/measures/influenza.md) |

## Population rows: dentals and exams

A patient may carry two optional lists (an absent key is an empty list). Each
row is `{ code:, visit: }`, and `visit` names one of that patient's visits.

| Population key | Code | Rendered as | Filed on the twin |
|---|---|---|---|
| `dentals` | the four-digit RPMS Dental/ADA code as the twin stores it, `"0180"` | `Procedure` `<patient id>-dental-<n>`, completed, system `https://terminology.lakeraven.com/CodeSystem/rpms-dental-ada`, `performedDateTime` the visit date, `encounter` that visit | `seed_dental`: one DDR FILER ADD on V DENTAL (#9000010.05), .01 the ADA (#9999999.31) entry whose .01 is exactly the code |
| `exams` | the PCC exam code, `"30"` (DENTAL EXAM) | `Observation` `<patient id>-exam-<n>`, final, system `https://terminology.lakeraven.com/CodeSystem/pcc-exam`, `effectiveDateTime` the visit date, `encounter` that visit | `seed_exam`: one DDR FILER ADD on V EXAM (#9000010.13), .01 the EXAM (#9999999.15) entry whose .02 is exactly the code |

Both are filed with .02 the patient and .03 the visit, as the provider, and
read back on those three fields. The cohort tag `dental` marks RP022-RP025.

The twin's ADA file (#9999999.31) and CPT file (#81) lack every sealant and
topical fluoride code (the twin stores CDT codes without the `D`, and has no
1351 or 1206). So the shipped population seeds only ADA `0180` (a DVADA-range
visit) and exam `30`, and no sealant or fluoride numerator fact is seeded in
this slice: the Dental Sealants and Topical Fluoride numerators record empty.
On the twin CRS prints `UP,DV` in the denominator column of the Sealants and
Fluoride lists for a 2-15 patient with a dental visit; the report parser
accepts `DV` on those two measures' lists only.

## Problem status filed on the twin

Population problem status is filed through this table. Anything else is a
render error naming the patient.

| Population status | Filed status |
|---|---|
| `active` | Chronic |
| `inactive` | Inactive |

## SNOMED CT concepts read back from the twin

Read back from BEHOENPC SAVE on openrpms `bcer-9.0-20261203-78e84d9-ydb`.
RPMS spells essential hypertension as `I10.`; this map uses the population's
spelling, `I10`.

| SNOMED CT concept | ICD-10 code |
|---|---|
| `44054006` | E11.9 |
| `38341003` | I10 |
| `105401000119101` | E08.9 |
| `8801005` | E13.9 |

No probed concept files as Z13.31 on that build (171207006 files as Z13.89),
so the shipped population's RP004 is screened by a PHQ-9 measurement instead.

The shipped population seeds its visits at clinic 28 because the twin has no
hospital location carrying stop 01. The BDD vocabulary's clinic 01 is
unchanged for the rook driver.

The harness files three A1c laboratory tests. LOINC 4548-4 (`ZZROOKPARITY HGB A1C`)
is a member of `DM AUDIT HGB A1C TAX`, and that LOINC is also in
`BGP HGBA1C LOINC CODES`. LOINC 17856-6 (`ZZROOKPARITY HGB A1C 17856`) is in
that LOINC list and is not a taxonomy member, so CRS counts a result filed
with it through the LOINC. LOINC 59261-8 (`ZZROOKPARITY HGB A1C MMOL`) is in
neither, so CRS does not count it as an A1c. A lab row with no value files a
V LAB whose result (.04) is empty. `ZZROOKPARITY CHARLIE` is a community
outside the GPRA community taxonomy; a patient who lives there is in no GPRA
denominator.

RPMS files a problem-list entry for a POV whose concept has no problem on
file (BEHOENPC SAVE; status Episodic, date entered the seeding day). The
renderer seeds a patient's problems before its POVs so a POV reuses the
population's problem; a POV whose concept has no problem row in the
population therefore leaves a problem the population and its FHIR rendering
do not carry (for example a hypertension POV with "has no hypertension
Problem List entry"). Replaying those rows is a parity decision for the
replay driver.

## Membership labels (Then side)

`"<label>" GPRA denominator/numerator`, `"<label>" numerator`, and
`"<label>" patient list` name CRS report lines:

- `Diabetes: Glycemic Control` — the GPRA denominator (User Pop Diabetic)
- `Poor Glycemic Control` — GPRA numerator (A1c > 9)
- `Good Glycemic Control` — non-GPRA numerator (A1c < 8)
- `Controlling High Blood Pressure` — GPRA denominator 1 / numerator 1 (NQF 0018)
- `Depression Screening 12-17` / `Depression Screening 18+` — the two GPRA
  (denominator, numerator) strata of §2.5.4 (one numerator definition applied
  per denominator; the suffix names the stratum, not a separate spec numerator)
- `diabetic patients without a documented A1c` — patient list (§2.1.2.7)
- `Dental Access` / `Dental Sealants` / `Topical Fluoride` — the GPRA
  (denominator, numerator) pairs of §2.2.1, §2.2.2 and §2.2.3
- `Influenza 6 months-17` / `Influenza 18+` — the two GPRA (denominator,
  numerator) pairs of §2.3.1 (GPRA denominators 3 and 4; one numerator
  definition applied per denominator)
- `Influenza 65+` — the (denominator, numerator) pair of §2.3.1 denominator 5
  (User Population, CRS age 65 or older at the period start; not GPRA-marked,
  so scenarios write `"Influenza 65+" denominator` without `GPRA`)

## Run counts (Then side)

- `the run counts <n> undetermined dental record(s)` — the number of dental
  records (V DENTAL, dental CPT, V EXAM 30, dental POV) across the run that
  carry no date: undetermined, never counted toward a numerator
- `the run counts <n> undetermined influenza record(s)` — the number of
  otherwise-qualifying influenza records (completed CVX immunization, NMI
  refusal, completed influenza CPT, influenza ICD-9 POV, Anaphylaxis
  contraindication) across the run, held-out patients included, with no
  parseable date: undetermined, never counted toward a numerator
- `"<patient>" has a "<label>" care gap saying Rook cannot determine the answer`
  — the patient's influenza care gap for that GPRA label (`Influenza 6 months-17`
  or `Influenza 18+`) has a reason that includes `cannot determine` (undated,
  unknown-status, conflicting codings, malformed POV verification, unclassified
  Immunization, or same-day CPT refusal conflict per rook#273)
- `"<patient>" is in no influenza denominator` — the patient is in no
  influenza denominator or numerator (`Influenza 6 months-17`, `Influenza 18+`,
  `Influenza 65+`)
- `"<patient>" is reported as "cannot determine age"` — the patient is listed
  by the report's influenza undetermined-age patients: a User Population
  patient, not held out, whose birth date is missing or unparseable
