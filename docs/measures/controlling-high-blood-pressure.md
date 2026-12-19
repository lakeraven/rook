# Controlling High Blood Pressure — Million Hearts (CRS 26.0; §2.6.2)

Clause ids (CRS 26.0):

- §1.2.3.1: `populations#criterion-1.2.3.1-1`, `populations#criterion-1.2.3.1-2`, `populations#criterion-1.2.3.1-3`, `populations#criterion-1.2.3.1-4`
- §2.6.2.3: `controlling-high-blood-pressure-million-hearts#denominator-1`
- §2.6.2.4: `controlling-high-blood-pressure-million-hearts#numerator-1`
- §2.6.2.5: `controlling-high-blood-pressure-million-hearts#definition-age`, `controlling-high-blood-pressure-million-hearts#definition-hypertension`, `controlling-high-blood-pressure-million-hearts#definition-esrd`, `controlling-high-blood-pressure-million-hearts#definition-pregnancy-definition`, `controlling-high-blood-pressure-million-hearts#definition-bp-values`

- Spec: `evidence/crs-v26/spec/controlling-high-blood-pressure.txt`
- M: `BGPXD22.m` (`BPCPT`), `BGPXD21A.m` (`BPCPTD`), mean-BP logic reached from
  `BGPXD2.m` (`DMBP`, `MEANBP`) for the diabetic-BP variant; BGP v25.1 Build 98 (`evidence/crs-v25/evidence.lock.json`; v25 evidence, superseded by CRS 26.0)
- Taxonomies: `[BGP HYPERTENSION DXS]`, `[BGP ESRD CPTS]`, `[BGP ESRD PMS DXS]`,
  `[BGP ESRD PROCS]`, pregnancy ICD-10 set (→ #83–#85)

## CRS 26.0 delta

Compared with the superseded v25.0 extract `evidence/crs-v25/spec/controlling-high-blood-pressure.txt` (superseded). Current text: `evidence/crs-v26/spec/controlling-high-blood-pressure.txt`.

Only the target year changes (GPRA 2025 → 2026). The rate stays 48.2%. No other change.

Rook logic change: none.

The comparison is v25.0 → v26.0 directly, so it also covers anything v25.1 changed; the M source is still BGP v25.1 Build 98 (superseded) and is not re-checked for 26.0.

## Denominator (GPRA — NQF 0018)

**User Population** patients ages **18–85** (age as of period end) with:

- **hypertension**: POV or Problem List entry (status not Inactive/Deleted),
  ICD-9 401.\* / ICD-10 I10, **during the Report Period or the year prior** —
  or SNOMED set PXRM ESSENTIAL HYPERTENSION (Problem List only);
- **no documented history of ESRD — ever** (CPT, diagnosis, or procedure sets);
- **no current diagnosis of pregnancy** (Reproductive Factors "Currently Pregnant"
  = Yes during the period, or a qualifying visit with a pregnancy POV where the
  primary provider is not a CHR [code 53]).

## Numerator (GPRA)

BP **< 140/90** — systolic < 140 AND diastolic < 90.

## Selection rules

- CRS uses the **last blood pressure documented during the Report Period**.
- **Same-day tie-break favors control**: if more than one BP is documented on that
  day, CRS first looks for a reading < 140/90; if none, a reading < 150/90 (spec
  text; encode and probe-confirm).

## Divergence flags

- Demo measure `ControllingHighBloodPressure`: no ESRD/pregnancy exclusions,
  hypertension matched ever (not period-or-year-prior), Active-Clinical-less base,
  most-recent-BP without the same-day controlled-preference tie-break. Not CRS
  behavior. Fenced as demo.
- Hypertension dx **window** (period + prior year) and **status not Inactive** are
  easy to miss — both spec-explicit.
- **ENGINE GAP (loud):** the pregnancy exclusion is implemented via the
  Reproductive Factors path only; the spec's second path — a qualifying visit
  with a pregnancy POV where the primary provider is not a CHR (code 53) — is
  NOT implemented and has no scenario. A pregnant patient recorded only by
  POV is wrongly retained in the denominator until this lands (needs the O-code
  taxonomy from #83 plus a provider-role mapping).
- **Rook-only: unplaced readings (rook#251).** CRS reads V MEASUREMENT, which always
  carries a visit. Rook ingests FHIR, where `Observation.encounter` can be missing or
  dangling. Rook counts a BP only when the reference resolves to exactly one of the
  patient's own encounters (strict form: optional absolute base URL, then
  `Encounter/<id>`; a versioned `/_history/<vid>` reference must match the encounter's
  `meta.versionId`). An unplaced reading (for example `Encounter/E-GONE` with no such
  encounter) never counts and is reported as "Blood pressure readings not placed on a
  known visit"; when it is dated after the last placed reading the patient fails the
  numerator closed, with the gap reason "Most recent blood pressure is not placed on a
  known visit". No CRS counterpart.

## Open questions (differential probing, #99)

1. `MEANBP` behavior — the routine name suggests same-day averaging the prose
   doesn't mention; the engine implements last-BP + qualifying-setting filter
   (spec's BP exclusions: hospital-side service categories H/I/S/O ≈ IMP/SS/OBSENC
   classes, excluded clinics 23/30/44/79/C1/D4 — implemented). The service-
   category-I mapping (no ActCode equivalent) is unresolved in fhir-mapping.md.
2. Multiple same-day BPs across different visits vs one visit.
3. Age boundary at exactly 18 / 85 on period end.
