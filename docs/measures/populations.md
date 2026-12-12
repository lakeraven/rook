# Denominator populations (CRS 26.0; §1.2.1–1.2.3)

Spec: `evidence/crs-v26/spec/populations.txt` (§1.2.1–1.2.3). These definitions are
shared by every measure dossier — reverse-engineered once, referenced everywhere.

## CRS 26.0 delta

Compared with the superseded v25.0 extract `evidence/crs-v25/spec/populations.txt` (superseded). Current text: `evidence/crs-v26/spec/populations.txt`.

For §1.2.2–1.2.3, the core-medical-clinic list reference moves from the FY2025 to the FY2026 Clinical Measures User Manual (lines 326 and 338). No other change in those sections. That manual is not pinned in this repository, so Rook's core clinic list is not re-checked against the FY2026 manual. Open item.

§1.2.1 is newly extracted; the superseded v25 extract `evidence/crs-v25/spec/populations.txt` (superseded) did not carry it, so its v25→v26 delta is unchecked.

Rook logic change: none from the v25→v26 delta (the v25 extract is superseded); the §1.2.1 DEMO exclusion is a separate open divergence (see [For All Denominators (§1.2.1)](#for-all-denominators-121) below).

The comparison is v25.0 → v26.0 directly, so it also covers anything v25.1 changed; the M source is still BGP v25.1 Build 98 (superseded) and is not re-checked for 26.0.

## For All Denominators (§1.2.1)

Part of the population base for every denominator (source lines 312–318 in the v26 rendering, carried in `evidence/crs-v26/spec/populations.txt`):

- DEMO patients are excluded: anyone named “DEMO,PATIENT”, and anyone in the RPMS Demo/Test Patient Search Template, is left out of all denominators.
- Except as noted, patient age is calculated as of the beginning of the Report Period.

**DIVERGENCE FLAG — Rook does not apply the DEMO exclusion.** The rule was not in the superseded v25 extract `evidence/crs-v25/spec/populations.txt` (superseded; `evidence/crs-v25/evidence.lock.json`), so it was never encoded. It is an open item, not a v25→v26 delta. No seeded or fixture patient is named DEMO,PATIENT at this commit (checked by search), so parity results are unaffected today.

## Active Clinical Population (National GPRA/GPRAMA)

- **Two face-to-face visits to medical clinics** in the three years prior to the end
  of the Report Period — chart reviews and telephone calls do not count; at least
  one visit must be to a **core medical clinic** (clinic list: CRS FY2026 Clinical
  Measures User Manual; not pinned here, so Rook's list is not re-checked — open
  item in CRS 26.0 delta).
- Alive on the last day of the Report Period.
- AI/AN — Beneficiary 01.
- Resides in a community in the site's **GPRA community taxonomy** (PRC catchment).

Local (non-national) reports relax the AI/AN and community rules to user choices.

## User Population (National GPRA/GPRAMA)

- Seen **at least once** in the three years prior to period end, any clinic type;
  visit must be ambulatory (incl. day surgery/observation), hospitalization, or
  telemedicine — other service categories excluded.
- Alive on the last day of the Report Period; AI/AN (Beneficiary 01); GPRA
  community taxonomy residency.

## The Diabetic qualifier — two derived cohorts, two bases

The same three-part diabetes qualifier — diabetes diagnosed **prior to** the
Report Period + **≥2 visits during** the Report Period + (2 DM-related visits
ever OR DM Problem List entry) — is applied to BOTH population bases, yielding
two distinct cohorts the spec names separately:

- **User Pop Diabetic** = User Population + qualifier — the GPRA denominator of
  Diabetes: Glycemic Control (§2.1.2, `diabetes-glycemic-control.md`).
- **Active Diabetic** = **Active Clinical** + qualifier — used as a non-GPRA
  denominator elsewhere (e.g. Depression Screening denominator 5, §2.5.4).

They are not interchangeable: a patient with one qualifying medical visit in
three years is User Population but not Active Clinical, so can be a User Pop
Diabetic while not an Active Diabetic. Dossiers must name which cohort they
mean.

## Divergence flags

- **None of these exist in the demo measures** (`Rook::Demo`), which use "has
  condition code" over the whole population with eCQM-style age bands. The demo trio
  is UDS/eCQM-shaped, not CRS-shaped — do not treat it as a CRS reference.
- Rook's production denominators must model: qualifying-visit selection (service
  category, clinic codes, face-to-face), Beneficiary 01, community taxonomy
  residency, and alive-at-period-end. These come from PCC visit/registration data —
  ingest (#96) and the warehouse (#59/#64) must carry them.
