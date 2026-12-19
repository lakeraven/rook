# Depression Screening (CRS 26.0; §2.5.4)

Clause ids (CRS 26.0):

- §1.2.3.1: `populations#criterion-1.2.3.1-1`, `populations#criterion-1.2.3.1-2`, `populations#criterion-1.2.3.1-3`, `populations#criterion-1.2.3.1-4`
- §1.2.1: `populations#criterion-1.2.1-2`
- §2.5.4.3: `depression-screening#denominator-3`, `depression-screening#denominator-4`
- §2.5.4.4: `depression-screening#numerator-1`
- §2.5.4.5: `depression-screening#definition-depression-screening`, `depression-screening#definition-mood-disorders`

- Spec: `evidence/crs-v26/spec/depression-screening.txt`
- M: `BGPXD25.m`, `BGPXD27.m`, `BGPXPC11.m`; BGP v25.1 Build 98 (`evidence/crs-v25/evidence.lock.json`; v25 evidence, superseded by CRS 26.0)
- Taxonomies: `[BGP DEPRESSION SCRN DXS]`, `[BGP DEPRESSION SCREEN CPTS]`,
  `[BGP MOOD DISORDERS]` (→ #83–#85)

## CRS 26.0 delta

Compared with the superseded v25.0 extract `evidence/crs-v25/spec/depression-screening.txt` (superseded). Current text: `evidence/crs-v26/spec/depression-screening.txt`.

Only the target year changes (GPRA 2025 → 2026). The rates stay 36.1% (ages 12–17) and 39.6% (18+). No change to denominators, numerators, definitions, codes or patient lists.

Rook logic change: none.

The comparison is v25.0 → v26.0 directly, so it also covers anything v25.1 changed; the M source is still BGP v25.1 Build 98 (superseded) and is not re-checked for 26.0.

## Age

GPRA strata age at the **report period start** (BGPBDATE). CRS age is whole
days from the date of birth to that date, integer-divided by 365.25
(`$$AGE^AUPNPAT3`: `S %=$$FMDIFF^XLFDT(D,DOB)` then `S %1=%\365.25`). Whether
an 18th birthday on the period start gives CRS age 18 depends on the leap days
in the span. For the parity period start 2025-01-01 it does (date of birth
2007-01-01, 6575 days). For 2027-01-01 it does not (date of birth 2009-01-01,
6574 days, CRS age 17). Date of birth 2008-03-01 is 17 on 2026-03-01.

BGP0D25 tag IA on the CRS 26.0 twin
(`;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18`):
`I BGPACTUP,BGPAGEB>11,BGPAGEB<18 S BGPD4=1` (GPRA 12-17) and
`I BGPACTUP,BGPAGEB>17 S BGPD5=1` (GPRA 18+), with
`BGPAGEB=$$AGE^AUPNPAT(DFN,BGPBDATE)`.

§1.2.1 (`evidence/crs-v26/spec/populations.txt`, source lines 317–318) states
that, except as noted, patient age is calculated as of the beginning of the
Report Period. §2.5.4 notes no exception. The period start is corroborated by
the Depression Screening logic section of
`test/parity/fixtures/crs_npl_three_measures.txt` line 396 ("Age is calculated
at beginning of the Report Period") and the day-count by the routine source.

## Denominators

1. Active Clinical patients **12–17**.
2. Active Clinical patients **18+**.
3. **GPRA**: User Population **12–17**, broken down by sex.
4. **GPRA**: User Population **18+**, broken down by sex.
5. **Active Diabetic** patients, by sex — the diabetes qualifier applied to the
   **Active Clinical** base (NOT the User Pop Diabetic cohort of §2.1.2); see
   `populations.md` for the two-cohort distinction.

## Numerator (GPRA)

Screened for depression **OR diagnosed with a mood disorder** at any time during
the Report Period (refusals excluded). Sub-numerators: screened; mood-disorder
diagnosed; screened in a Behavioral Health clinic (codes C4, C9, 14, 43, 48).

- **Screening** is any of: exam code 36; POV ICD-10 Z13.3\*; CPT 1220F / 3725F /
  G0444; BHS problem code 14.1; **measurement of PHQ-9, PHQ-T, or EPDS**.
- **Mood disorder**: at least **two visits** during the period with a POV from
  `[BGP MOOD DISORDERS]` (or BHS POV 14/15).
- Visit data can come from **PCC or BHS**.

## Selection rules (M-glimpsed, verify in full pass)

- BH exam-36 records count only with a result of **P or N** (`^AMHREC` result
  check in `BGPXD25`/`BGPXPC11`) — refusals (result R) excluded, matching the
  spec's "does not include refusals" note. Confirm the result-code set.

## Divergence flags

- Demo measure `Gpra::DepressionScreening`: single 12+ denominator, PHQ-9-only
  numerator, no mood-disorder arm, no refusal handling, no BH data source. Not CRS
  behavior. Fenced as demo.
- CRS splits 12–17 / 18+ and reports GPRA on **User Population** (not Active
  Clinical) — the Active Clinical variants are the non-GPRA denominators here.

## Engine gaps (loud)

- **BHS POV 14/15** as mood-disorder evidence is NOT implemented (ICD-10 mood
  POVs only); no scenario exists. BHS-side mood diagnoses are missed until then.
- **PCC V Exam 36** is represented only via the BH exam mapping; whether a
  PCC-side exam-36 record (and its refusal coding) follows the same P/N rule is
  the open question below — not implemented, not invented.

## Open questions (differential probing, #99)

1. Full BH exam result-code semantics (P/N/R and anything else).
2. Whether the two-visit mood-disorder rule requires distinct days.
   **INTERIM ENGINE CHOICE (loud):** distinct calendar dates — two same-day
   mood POVs count once until the probe settles it.
3. EPDS/PHQ-T measurement capture paths in PCC (V Measurement type codes).
