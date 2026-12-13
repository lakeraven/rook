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

- **DEMO** when the chosen `Patient.name` entry decides and every one of its candidates reads `DEMO,PATIENT` in strict form. The chosen entry is the one `PatientRecord#name` uses: the first object entry with `use` `official`, otherwise the first object entry. It decides only when all of these hold: its `use` is absent or exactly the string `official` or `usual` (any other use, such as `old`, `maiden`, `nickname`, `temp` or `anonymous`, or an invalid one such as `Official`, `OLD`, an empty string, an array or a number, does not decide); it is current, meaning its `period` is absent, or an object with no `end` (any value, past, future or unparseable) whose `start` is absent or a string that parses as a FHIR date or dateTime (the date part, read with `Date.parse`) on or before today (a `period` that is not an object, a `start` that is not a string, one that does not parse, or one after today is not current); and, when its `use` is `official`, it is the only object entry in `Patient.name` whose `use` is `official` (two official entries are ambiguous, even when both read `DEMO,PATIENT`). The check never raises. Its candidates are its `text`, and its `family` and `given` parts joined as `FAMILY,GIVEN1 GIVEN2` (or whichever side is present); every candidate present must agree, so `text` `PATIENT DEMO` or `ROE,JANE` with family `DEMO` and given `PATIENT` (or `text` `DEMO,PATIENT` with other parts) is unreadable. A current, self-consistent DEMO name on the chosen entry wins over the DPST flag and over every other entry. Otherwise DEMO when the DPST flag (`Patient.extension` url `https://terminology.lakeraven.com/StructureDefinition/rpms-demo-patient`, see `fhir-mapping.md`) is exactly one entry with `valueBoolean` `true` and no other `value[x]` key; a flag of `true` makes the patient DEMO whatever the name entries say.
- **Not DEMO** when that single DPST entry has `valueBoolean` `false` (and no other `value[x]` key), every name entry is readable, and no candidate of any entry is strictly `DEMO,PATIENT` or loosely reads DEMO PATIENT (below).
- **Unreadable** otherwise. On the flag side: no DPST entry, more than one (even when they agree), a `valueBoolean` that is not a real boolean (missing, null, `"false"`, `0`), a DPST entry that also carries another `value[x]` key (`valueString`, `valueCode`, even a null one), or `extension` not an array. On the name side: `name` not an array; a malformed entry (not an object, `text` or `family` present but not a string, `given` present but not an array of strings, or any of those strings not valid UTF-8; invalid UTF-8 never raises); no entry giving a non-blank candidate; any strict `DEMO,PATIENT` candidate that does not make the patient DEMO (on an entry that is not the chosen one, or on a chosen entry that does not decide or whose candidates disagree); or a candidate of any entry that loosely reads DEMO PATIENT without the chosen entry making the patient DEMO.

**Strict form.** Each string is upcased for ASCII letters only (`upcase(:ascii)`, so a dotless `ı` stays as it is), every run of whitespace (tabs and no-break spaces included) becomes one space, ASCII spaces at either end are dropped (a NUL or any other character at an end is kept), and no space is kept beside a comma. So `" demo ,  patient "` and `"DEMO,\tPATIENT"` are strictly `DEMO,PATIENT`; `"demo,patıent"` and `"DEMO,PATIENT\u0000"` are not.

**Loose form fails closed.** How the BGP M routine matches the name (exactly, by prefix, after which normalisation) is not checked against BGP source, so a name that reads as DEMO PATIENT without being strictly `DEMO,PATIENT` on the chosen entry is unreadable, never not-DEMO. The loose form of a candidate is: Unicode NFKC normalisation, format (`\p{Cf}`) and control (`\p{Cc}`) characters removed, full Unicode upcase, then only letters (`\p{L}`) kept. A candidate of any entry whose loose form contains `DEMOPATIENT` or `PATIENTDEMO` makes the status unreadable: `DEMO,PATIENTS`, `DEMO,PATIENT TWO`, `ZZDEMO,PATIENT`, `DEMO PATIENT`, `DEMO;PATIENT`, `Patient Demo`, `PATIENT,DEMO`, full-width letters, a zero-width space or byte-order mark inside or before the name, a NUL at either end, `demo,patıent`, and family `DEMO,` with given `PATIENT`. A name whose loose form contains neither (`TESTFAMILY,ALPHA`, `DEMOLITION,PATRICK`) is ordinary. A string that cannot be normalised fails closed the same way; the rule never raises. *Open items:* look-alike letters that NFKC does not fold (Cyrillic or Greek homoglyphs such as Cyrillic `Е` or `А`, accented letters such as `É`, the digit zero for `O`) and the `prefix` and `suffix` parts of a name entry are not caught by the loose form, so such a name reads as ordinary.

Unreadable fails closed without guessing: those patients are counted as before (they are not dropped). `NationalGpraReport#demo_status_unreadable_count` is the number of unreadable patients who are in at least one denominator of the measures the report runs (the denominators taken with them included). An unreadable patient in no denominator changes no count, so it is not counted and does not by itself make the run incomplete. When the count is above zero `#complete?` is false and `#incomplete_reasons` gives one reason that states the count, says DEMO status, and cites §1.2.1 without naming a single cause: "DEMO status unreadable for N patient(s) in a denominator (CRS §1.2.1): they are counted as before; each needs a current, usable name and exactly one rpms-demo-patient flag".

The rendered report carries the signal. `Rook::Crs::ReportRenderer` reads every measure of an incomplete run as "not verified", whatever the parity table says, and prints each reason on a line (text) or paragraph (HTML, class `incomplete`) starting `Incomplete: `, HTML-escaped and with control characters neutralised like other data. A report that says it is incomplete but gives no reason (an empty or nil `incomplete_reasons`) still reads "not verified" for every measure and prints one `Incomplete: the report gave no reason` line (text) and paragraph (HTML). A complete run renders as before.

The DPST flag is an RPMS fact. The rpms rendering of the synthetic parity population carries exactly one DPST entry, `valueBoolean` `false`, on every Patient: synthetic parity patients are seeded without DPST membership. Non-RPMS feeds (Epic, Greenway, eCW, NextGen, Cerner) have no DPST flag, so their DEMO status is unreadable unless the name reads `DEMO,PATIENT`, and their runs are incomplete whenever such a patient is in a denominator.

A malformed `extension` does not yield an incomplete run, although `demo_status` reads a non-array `extension` as unreadable. The pre-existing beneficiary-class and GPRA-community reads (`PatientRecord#ext`, inside `#user_population?`) are reached only for a patient with a qualifying visit in the three-year window who is alive at period end; the GPRA-community read only when the beneficiary class is `01`. When reached, the report raises (a loud failure, not a fail-closed count) when `extension` is a non-empty object, a number or a boolean, or an array in which the read meets an entry that is not an object or a string (null, a number, a boolean, an array) before it finds the entry it looks for. Otherwise nothing raises. A non-array `extension` that does not raise (null, a string, an empty object) reads no beneficiary class, so the patient is in no denominator and is not counted; neither is a patient the reads are not reached for. In an array that does not raise, string entries are passed over and entries after the one found are never looked at, so the patient is read as usual. `test/crs/malformed_extension_claim_test.rb` pins each case.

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
