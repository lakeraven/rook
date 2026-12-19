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

- **DEMO** when the names decide DEMO from one clear name, or when the DPST flag (`Patient.extension` url `https://terminology.lakeraven.com/StructureDefinition/rpms-demo-patient`, see `fhir-mapping.md`) is exactly one entry with `valueBoolean` `true` and no other `value[x]` key; a flag of `true` makes the patient DEMO whatever the name entries say. The owner's rule: "Any doubt reads unreadable, which keeps the patient counted and marks the run incomplete. DEMO is decided only from one clear name." The name side reads as follows, and never raises:
  - **Currency is judged at the end of the report period, not today.** `PatientRecord#demo_status(as_of)` takes that day as a required argument (`NationalGpraReport` passes the period end) and never consults the clock, so a run gives the same answer on any day. An entry is current when its `period.start` (if present) is on or before that day and its `period.end` (if present) is on or after it; an entry that starts or ends on the period end is current. Dates only are compared, with no timezone shift.
  - **Period dates.** A `period.start` or `period.end` that is present and not null must be a string that is exactly a FHIR full date (`YYYY-MM-DD`) or dateTime matching FHIR's dateTime pattern exactly (`YYYY-MM-DDThh:mm:ss`, optional fraction, then a zone), with the date part a real calendar day (read with `Date.iso8601`, so `2025-02-30` fails). The year is `0001`-`9999` (`0000` is malformed), the hour `00`-`23`, the minute `00`-`59`, the second `00`-`60` (a leap second), and the zone `Z`, `+hh:mm`/`-hh:mm` with `hh` `00`-`13` and `mm` `00`-`59`, or `+14:00`/`-14:00`; so `T24:00:00Z`, `T10:60:00Z`, `T10:00:61Z`, `+15:00`, `+14:30` and `+05:60` are malformed, and `T23:59:60Z`, `+14:00` and `-12:00` are read. A partial date (`2025`, `2025-03`), surrounding space or a trailing newline, a dateTime without seconds or zone, a number, an array or an object is malformed. So is a date string that is not readable (see **Encodings**, below), a `period` that is present and not an object, or one carrying any key that starts with `_` (`_start`, `_end`: a primitive extension, such as a data-absent-reason).
  - **Every entry must be readable.** Any malformed entry anywhere in `Patient.name` makes the name side unreadable, whichever entry it is and wherever it sits: not an object; `use` present and not a string of lower-case ASCII letters (`Official`, `OLD`, an empty string, ` usual`, `nick-name`, a number, an array, an object or a boolean); `text` or `family` present but not a string; `given` present but not an array of strings (a null inside `given` included, which is malformed and never raises); any of those strings, or `use`, not readable (see **Encodings**); any key on the entry that starts with `_` (`_use`, `_text`, `_family`, `_given`, `_period`: a primitive extension, whatever its value, even null or an array); or a malformed `period` (above). A lower-case use Rook does not know (such as `foo`) is not malformed, but it never decides. Two or more entries with `use` `official`, current or not, are ambiguous and unreadable.
  - **Encodings.** Every string read on a name entry (`use`, `text`, `family`, each `given` part, `period.start`, `period.end`, and every key) is checked for its encoding before any pattern match or comparison, so no encoding raises. A string is readable when it is UTF-8 and valid UTF-8, or in another ASCII-compatible encoding and pure ASCII. One that is not valid UTF-8 (such as `usual\xFF`), or is in UTF-16, UTF-32 or another wide encoding (even when its characters would read `official` or `2025-01-01`), makes the entry malformed, and so the name side unreadable. It is never transcoded to decide DEMO.
  - **prefix and suffix are ignored.** They are not read and not validated: DEMO is decided by `family` and `given` (and `text`) alone. A prefix or suffix never makes a name DEMO, and never stops one being DEMO.
  - **Which entries decide.** When exactly one entry is `official`, it alone may decide: it must be current, and it makes the patient DEMO only when every candidate it gives reads `DEMO,PATIENT` in strict form. When no entry is `official`, the deciders are the current entries whose `use` is absent or `usual`; the patient is DEMO only when there is at least one and every candidate of every one of them reads strictly `DEMO,PATIENT`. Array order never decides: a usual entry and an unlabelled entry, or two usual or two unlabelled entries, that disagree read unreadable in either order. Entries with any other use (`old`, `maiden`, `nickname`, `temp`, `anonymous`) never decide, and an entry that is not current never decides.
  - **Candidates.** An entry's candidates are its `text`, and its `family` and `given` parts joined as `FAMILY,GIVEN1 GIVEN2` (or whichever side is present); every candidate present must agree, so `text` `PATIENT DEMO` or `TESTFAMILY,ALPHA` with family `DEMO` and given `PATIENT` (or `text` `DEMO,PATIENT` with other parts) does not read DEMO. A comma inside a single `family` or `given` part (family `DEMO,PATIENT`, given `DEMO,PATIENT`, family `DEMO,`, given `,PATIENT`) is not the `FAMILY,GIVEN` join, so that entry's parts candidate never decides DEMO: it fails closed, and the loose form (below) then reads it unreadable. The comma that `text` holds, or that joining `family` and `given` makes, still decides.
- **Not DEMO** when that single DPST entry has `valueBoolean` `false` (and no other `value[x]` key), every name entry is readable, at least one entry gives a candidate, and no candidate of any entry is strictly `DEMO,PATIENT` or loosely reads DEMO PATIENT (below).
- **Unreadable** otherwise. On the flag side: no DPST entry, more than one (even when they agree), a `valueBoolean` that is not a real boolean (missing, null, `"false"`, `0`), a DPST entry that also carries another `value[x]` key (`valueString`, `valueCode`, even a null one) or any key starting with `_value` (`_valueBoolean`, `_valueString`, `_valueCode`: a primitive extension), a DPST entry with a key or a string value that is not readable (see **Encodings**; a UTF-16 `valueString` key included), or `extension` not an array. On the name side: `name` not an array; any malformed entry, or two official entries (above); no entry giving a non-blank candidate; any strict `DEMO,PATIENT` candidate that does not make the patient DEMO (on an entry that does not decide, on a decider that is not current, on a decider whose candidates disagree, or beside a decider that is not DEMO); or a candidate of any entry that loosely reads DEMO PATIENT without the deciders making the patient DEMO.

**Strict form.** Each string is upcased for ASCII letters only (`upcase(:ascii)`, so a dotless `ı` stays as it is), every run of whitespace (tabs and no-break spaces included) becomes one space, ASCII spaces at either end are dropped (a NUL or any other character at an end is kept), and no space is kept beside a comma. So `" demo ,  patient "` and `"DEMO,\tPATIENT"` are strictly `DEMO,PATIENT`; `"demo,patıent"` and `"DEMO,PATIENT\u0000"` are not.

**Loose form fails closed.** How the BGP M routine matches the name (exactly, by prefix, after which normalisation) is not checked against BGP source, so a name that reads as DEMO PATIENT without the deciding entries reading strictly `DEMO,PATIENT` is unreadable, never not-DEMO. The loose form of a candidate is: Unicode NFKC normalisation, format (`\p{Cf}`) and control (`\p{Cc}`) characters removed, full Unicode upcase, then only letters (`\p{L}`) kept. A candidate of any entry whose loose form contains `DEMOPATIENT` or `PATIENTDEMO` makes the status unreadable: `DEMO,PATIENTS`, `DEMO,PATIENT TWO`, `ZZDEMO,PATIENT`, `DEMO PATIENT`, `DEMO;PATIENT`, `Patient Demo`, `PATIENT,DEMO`, full-width letters, a zero-width space or byte-order mark inside or before the name, a NUL at either end, `demo,patıent`, and family `DEMO,` with given `PATIENT`. A name whose loose form contains neither (`TESTFAMILY,ALPHA`, `DEMOLITION,PATRICK`) is ordinary. A string that cannot be normalised fails closed the same way; the rule never raises. *Open items:* look-alike letters that NFKC does not fold (Cyrillic or Greek homoglyphs such as Cyrillic `Е` or `А`, accented letters such as `É`, the digit zero for `O`) are not caught by the loose form, so such a name reads as ordinary. The `prefix` and `suffix` parts of a name entry are ignored by design (see above), not an open item.

Unreadable fails closed without guessing: those patients are counted as before (they are not dropped). `NationalGpraReport#demo_status_unreadable_count` is the number of unreadable patients who are in at least one denominator of the measures the report runs (the denominators taken with them included). An unreadable patient in no denominator changes no count, so it is not counted and does not by itself make the run incomplete. When the count is above zero `#complete?` is false and `#incomplete_reasons` gives one reason that states the count, says DEMO status, and cites §1.2.1 without naming a single cause: "DEMO status unreadable for N patient(s) in a denominator (CRS §1.2.1): they are counted as before; each needs a current, usable name and exactly one rpms-demo-patient flag".

The rendered report carries the signal. `Rook::Crs::ReportRenderer` reads every measure of an incomplete run as "not verified", whatever the parity table says, and prints each reason on a line (text) or paragraph (HTML, class `incomplete`) starting `Incomplete: `, HTML-escaped and with control characters neutralised like other data. A report that says it is incomplete but gives no reason (an empty or nil `incomplete_reasons`) still reads "not verified" for every measure and prints one `Incomplete: the report gave no reason` line (text) and paragraph (HTML). A complete run renders as before.

The DPST flag is an RPMS fact. The rpms rendering of the synthetic parity population carries exactly one DPST entry, `valueBoolean` `false`, on every Patient: synthetic parity patients are seeded without DPST membership. Non-RPMS feeds (Epic, Greenway, eCW, NextGen, Cerner) have no DPST flag, so their DEMO status is unreadable unless the name reads `DEMO,PATIENT`, and their runs are incomplete whenever such a patient is in a denominator.

A malformed `extension` does not yield an incomplete run, although `demo_status` reads a non-array `extension` as unreadable. The pre-existing beneficiary-class and GPRA-community reads (the `PatientRecord#extension_entry` walk, reached through `#user_population?` and `#held_out?`) are reached only for a patient with a qualifying visit in the three-year window who is alive at period end; the GPRA-community read only when the beneficiary class is `01`. When reached, the report raises (a loud failure, not a fail-closed count) when `extension` is a non-empty object, a number or a boolean, or an array in which the read meets an entry that is not an object or a string (null, a number, a boolean, an array) before it finds the entry it looks for. Otherwise nothing raises. A shape that does not raise (null, a string, an empty object, an empty or strings-only array) reads as no extension; without a supplemental fact the beneficiary class could not be determined (rook#255), so the patient is held out of every denominator and the run stays complete. A patient the reads are not reached for is in no denominator either. In an array that does not raise, string entries are passed over and entries after the one found are never looked at, so the patient is read as usual. `test/crs/malformed_extension_claim_test.rb` pins each case.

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
