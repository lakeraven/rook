# Denominator populations (CRS 26.0; §1.2.1–1.2.3)

Spec: `evidence/crs-v26/spec/populations.txt` (§1.2.1–1.2.3). These definitions are
shared by every measure dossier — reverse-engineered once, referenced everywhere.

## CRS 26.0 delta

Compared with the superseded v25.0 extract `evidence/crs-v25/spec/populations.txt` (superseded). Current text: `evidence/crs-v26/spec/populations.txt`.

For §1.2.2–1.2.3, the core-medical-clinic list reference moves from the FY2025 to the FY2026 Clinical Measures User Manual (lines 326 and 338). No other change in those sections. That manual is not pinned in this repository, so Rook's core clinic list is not re-checked against the FY2026 manual. Open item.

§1.2.1 is newly extracted; the superseded v25 extract `evidence/crs-v25/spec/populations.txt` (superseded) did not carry it, so its v25→v26 delta is unchecked.

Rook logic change: none from the v25→v26 delta (the v25 extract is superseded). The §1.2.1 DEMO exclusion, newly extracted rather than a delta, is now implemented (see [For All Denominators (§1.2.1)](#for-all-denominators-121) below).

The comparison is v25.0 → v26.0 directly, so it also covers anything v25.1 changed; the M source is still BGP v25.1 Build 98 (superseded) and is not re-checked for 26.0.

## For All Denominators (§1.2.1)

Part of the population base for every denominator (source lines 312–318 in the v26 rendering, carried in `evidence/crs-v26/spec/populations.txt`):

- DEMO patients are excluded: anyone named “DEMO,PATIENT”, and anyone in the RPMS Demo/Test Patient Search Template, is left out of all denominators.
- Except as noted, patient age is calculated as of the beginning of the Report Period.

**DEMO exclusion (implemented).** Source: `evidence/crs-v26/spec/populations.txt`, extract lines 12–15 (source lines 313–316): patients named “DEMO,PATIENT” or included in the RPMS Demo/Test Patient Search Template (DPST) “will be excluded automatically for all denominators.” Rook applies it in `Rook::Crs::NationalGpraReport`: every measure evaluation, membership query and patient list runs over the population with DEMO patients removed. `Rook::Crs::PatientRecord#demo_status` decides each patient:

- **DEMO** when any `Patient.name` entry reads `DEMO,PATIENT`: its `text`, or its `family` and `given` parts joined as `FAMILY,GIVEN1 GIVEN2`. Every entry is checked, not only the one `PatientRecord#name` picks, so a `usual` or `old` entry counts as much as the `official` one. Before the comparison each string is normalised: upper case, every run of whitespace (tabs and no-break spaces included) becomes one space, leading and trailing space is dropped, and no space is kept beside a comma (`" demo ,  patient "` reads `DEMO,PATIENT`). A DEMO name wins over the DPST flag and over any other entry. Otherwise DEMO when the DPST flag (`Patient.extension` url `https://terminology.lakeraven.com/StructureDefinition/rpms-demo-patient`, see `fhir-mapping.md`) is exactly one entry with `valueBoolean` `true` and no other `value[x]` key.
- **Not DEMO** when that single DPST entry has `valueBoolean` `false` (and no other `value[x]` key), and every name entry is readable and none reads, or starts with, `DEMO,PATIENT`.
- **Unreadable** otherwise. On the flag side: no DPST entry, more than one (even when they agree), a `valueBoolean` that is not a real boolean (missing, null, `"false"`, `0`), a DPST entry that also carries another `value[x]` key (`valueString`, `valueCode`, even a null one), or `extension` not an array. On the name side: `name` not an array; a malformed entry (not an object, `text` or `family` present but not a string, `given` present but not an array of strings, or any of those strings not valid UTF-8; invalid UTF-8 never raises); no entry giving a non-blank candidate; or a near-match.

**Near-match fails closed.** Whether the BGP M routine compares the name exactly or by prefix is not checked against BGP source. A normalised candidate that starts with `DEMO,PATIENT` without equalling it (`DEMO,PATIENTS`, `DEMO,PATIENT TWO`) is therefore unreadable, never not-DEMO. A name that merely contains it (`ZZDEMO,PATIENT`) is ordinary.

Unreadable fails closed without guessing: those patients are counted as before (they are not dropped). `NationalGpraReport#demo_status_unreadable_count` is the number of unreadable patients who are in at least one denominator of the measures the report runs (the denominators taken with them included). An unreadable patient in no denominator changes no count, so it is not counted and does not by itself make the run incomplete. When the count is above zero `#complete?` is false and `#incomplete_reasons` states the count and cites §1.2.1.

The rendered report carries the signal. `Rook::Crs::ReportRenderer` reads every measure of an incomplete run as "not verified", whatever the parity table says, and prints each reason on a line (text) or paragraph (HTML) starting `Incomplete: `, HTML-escaped and with control characters neutralised like other data. A complete run renders as before.

The DPST flag is an RPMS fact. The rpms rendering of the synthetic parity population carries exactly one DPST entry, `valueBoolean` `false`, on every Patient: synthetic parity patients are seeded without DPST membership. Non-RPMS feeds (Epic, Greenway, eCW, NextGen, Cerner) have no DPST flag, so their DEMO status is unreadable unless the name reads `DEMO,PATIENT`, and their runs are incomplete whenever such a patient is in a denominator.

A malformed `extension` (present but not an array) does not yield an incomplete run, although `demo_status` reads it as unreadable. The pre-existing beneficiary-class and GPRA-community reads (`PatientRecord#ext`) run first: an object, a number or a boolean `extension` makes the report raise (a loud failure, not a fail-closed count), and a string `extension` reads no beneficiary class, so the patient is in no denominator and is not counted.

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
