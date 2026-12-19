# PCC-fact → FHIR mapping (CRS engine input contract)

How the CRS-faithful engine (`Rook::Crs`) sees RPMS/PCC-level facts as FHIR
resources. This is the contract the RPMS platform adapter must emit and the
contract the parity driver seeds — **one mapping, shared by tests and engine**,
so the two cannot drift into separate imaginations.

**DIVERGENCE FLAG — this mapping is OUR design, not CRS behavior.** CRS reads
FileMan files directly; representing those facts in FHIR is rook's adapter
contract. Faithfulness is enforced downstream: the #99 CRS driver seeds real
FileMan records from the same scenario facts, so a mapping that loses
CRS-relevant information shows up as a parity break. Entries marked
*provisional* await the RPMS adapter design and taxonomy extraction (#83–#85).

| PCC fact | FHIR representation |
|---|---|
| Registration: patient | `Patient` — `birthDate`, `gender`; alive = no `deceasedDateTime`/`deceasedBoolean` |
| Beneficiary classification | `Patient.extension` url `https://terminology.lakeraven.com/StructureDefinition/ihs-beneficiary-class`, `valueCode` a non-empty String (e.g. `01` = AI/AN), and/or a `beneficiary-class` supplemental fact (see [Supplemental facts](#supplemental-facts-non-rpms-sites)). Missing, conflicting or unreadable is *could not determine*, never "not 01" |
| GPRA community residency | `Patient.extension` url `https://terminology.lakeraven.com/StructureDefinition/gpra-community`, `valueBoolean` exactly `true` or `false`, and/or a `gpra-community` supplemental fact — adapter resolves the community taxonomy; engine trusts the flag *(provisional: becomes a community code + engine-side taxonomy once #83 lands)*. Missing, conflicting or unreadable is *could not determine*, never "not a resident" |
| DEMO/test patient (DPST membership, CRS 26.0 §1.2.1) | `Patient.extension` url `https://terminology.lakeraven.com/StructureDefinition/rpms-demo-patient`, `valueBoolean` (`true` = in the RPMS Demo/Test Patient Search Template) — adapter resolves DPST membership; engine trusts the flag. Exactly one entry per patient, carrying `valueBoolean` and no other `value[x]`, no key starting with `_value`, and only readable keys and string values (valid UTF-8, or pure ASCII in an ASCII-compatible encoding; never UTF-16 or UTF-32). A feed without it (or with a non-boolean, repeated or extra-valued entry) leaves DEMO status unreadable unless the names decide DEMO from one clear name, read as of the end of the report period (not today, so a run gives the same answer on any day): every `Patient.name` entry is readable (an object with no key starting with `_`; `use` absent or a lower-case word; `text`/`family` strings and `given` an array of strings, no null; every string, key and `use` readable, that is valid UTF-8, or pure ASCII in an ASCII-compatible encoding, never UTF-16 or UTF-32, checked before any match so nothing raises; `period` absent or an object with no key starting with `_` whose `start`/`end` are null, a FHIR full date, or a dateTime matching FHIR's dateTime pattern exactly (year 0001-9999, hour 00-23, minute 00-59, second 00-60, optional fraction, zone `Z`, `+/-hh:mm` with hh 00-13, or `+/-14:00`) on a real calendar day), at most one entry is `official`, and the deciding entries, current at the period end (`start` on or before it, `end` on or after it), each give only candidates (`text`, and `family`/`given` joined; a parts candidate with a comma inside one `family` or `given` part never decides) that read `DEMO,PATIENT` in strict form (ASCII-only upcase, whitespace runs one space, ASCII spaces stripped at the ends, no space beside a comma). The deciders are the single `official` entry when there is one, otherwise every current entry whose `use` is absent or `usual`; there must be at least one, and array order never decides. `prefix` and `suffix` are ignored: DEMO is decided by `family` and `given` (and `text`) alone. A malformed entry anywhere, two `official` entries, strictly `DEMO,PATIENT` anywhere that does not make the patient DEMO (an entry that does not decide or is not current, or disagreeing deciders), or a candidate of any entry whose loose form (NFKC, format and control characters removed, full upcase, letters only) contains `DEMOPATIENT` or `PATIENTDEMO`, is unreadable too, whatever the flag says unless it says `true`: the patient is counted as before, and the run is marked incomplete when such a patient is in a denominator; the rendered report then reads "not verified" for every measure and prints each `Incomplete: ` reason, or one `Incomplete: the report gave no reason` line when it gives none (see `populations.md`). The rpms parity rendering carries `false` on every Patient; non-RPMS feeds carry no DPST flag. A malformed `extension` is not an incomplete run. For a patient with a qualifying visit who is alive at period end, the beneficiary-class and GPRA-community reads raise when `extension` is a non-empty object, a number or a boolean, or an array whose entries the read meets include one that is neither an object nor a string before the sought entry. A null, string or empty-object `extension` leaves the patient in no denominator; an array that does not raise is read as usual *(provisional)* |
| Visit (V File encounter) | `Encounter` — `class` from v3-ActCode (`AMB` ambulatory, `SS` day surgery, `OBSENC` observation, `IMP` hospitalization, `VR` telemedicine — kept DISTINCT so day surgery/observation stay recoverable; all five qualify for User Population), `type.coding` system `https://terminology.lakeraven.com/CodeSystem/ihs-clinic-code` (RPMS clinic code; the first such coding, when its code is a non-empty String), `period.start`. A `clinic-code` supplemental fact may carry the clinic instead or as well |
| POV (V POV) | `Condition` — category `encounter-diagnosis`, ICD-10-CM coding, `encounter` reference, `recordedDate` = visit date |
| Problem List entry | `Condition` — category `problem-list-item`, `clinicalStatus` active/inactive, `recordedDate` = date entered, optional `onsetDateTime`. A DELETED entry is **not exported** (absence = deleted); CRS status rules ("not Deleted" vs "not Inactive or Deleted") are then per-measure `clinicalStatus` checks |
| Lab test (V LAB) | `Observation` — category `laboratory`, LOINC coding, `effectiveDateTime` = visit/specimen date-time, **`issued` = result date-time** (CRS orders by result date-time, falling back to visit date-time — mapped as `issued || effectiveDateTime`), `valueQuantity`. Test without result: no `value[x]`, `dataAbsentReason` `unknown`, no `issued` |
| CPT evidence (V CPT / transactions) | `Procedure` — CPT coding (influenza HCPCS G/Q codes too, as RPMS stores them in its CPT file), `performedDateTime`; dental CPT evidence and an influenza vaccine CPT count only with `status` `completed`. Gap: Access and Sealants read only V CPT in CRS, but this one mapping also carries V TRANSACTION codes, so a transaction-only D0120 or D1351 is counted that CRS would not (#150) |
| Influenza vaccine (V IMMUNIZATION) | `Immunization` — `patient.reference`, `status` `completed`, `vaccineCode.coding` system `http://hl7.org/fhir/sid/cvx` with a String code (exact match), `occurrenceDateTime`; any other or absent status never counts *(provisional)* |
| Influenza NMI refusal (PCC refusal) | `Immunization` — `status` `not-done`, a CVX in the influenza list, `statusReason.coding` system `https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason` code `N` (NOT MEDICALLY INDICATED), `occurrenceDateTime` = refusal date; any other reason never counts *(provisional)* |
| Influenza CPT NMI refusal (PCC refusal, CPT) | `Procedure` — `subject.reference` naming the patient (the influenza subject rule), `status` `not-done`, `code.coding` CPT system with a code in `[BGP CPT FLU]` (every CPT-system coding influenza), `statusReason.coding` system `https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason` every code `N`, `performedDateTime` = refusal date, birth..period end; M: `CPTREFT^BGP0UTL1` called from `FLU^BGP0D37` with `[BGP CPT FLU]` and reason `N` *(provisional)* |
| Influenza contraindication (Immunization package) | `AllergyIntolerance` — `patient.reference`, `code.coding` CVX = the contraindicated vaccine, `reaction.manifestation.coding` system `https://terminology.lakeraven.com/CodeSystem/rpms-immunization-contraindication` code exactly `Anaphylaxis`, `recordedDate` = contraindication date; counts only when every coding of `clinicalStatus`, in any or no system, is `active` and at least one is in `http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical`, and likewise every coding of `verificationStatus` is `confirmed` with at least one in `http://terminology.hl7.org/CodeSystem/allergyintolerance-verification`; anything else is a "no" (never undetermined). An `Anaphylaxis` reason beside another reason, or a CVX conflict, is undetermined. Divergence flag, owner-decided: stricter than `FLCONT^BGP0D37`, which reads no status *(provisional)* |
| Influenza POV (old ICD-9) | `Condition` — category `encounter-diagnosis`, system `http://hl7.org/fhir/sid/icd-9-cm` code `V04.8` or `V04.81`, `recordedDate` only; rejected when a `verificationStatus` coding is `entered-in-error` or `refuted` (see the influenza verification rule below) *(provisional)* |
| BP (V MEASUREMENT) | `Observation` — vital-signs, LOINC `85354-9` with `8480-6`/`8462-4` components, `effectiveDateTime`, `encounter` reference (class/clinic determine ER exclusion) |
| PHQ-9 / PHQ-T / EPDS (V MEASUREMENT) | `Observation` — survey; LOINC `44261-6` (PHQ-9 total) or system `https://terminology.lakeraven.com/CodeSystem/rpms-measurement-type` code `PHQ9`/`PHQT`/`EPDS` *(provisional)*, `valueQuantity`, `effectiveDateTime` |
| Exam (V EXAM / BH exam 36) | `Observation` — system `https://terminology.lakeraven.com/CodeSystem/bh-exam` code `36`, `valueCodeableConcept` from `…/CodeSystem/bh-exam-result` (`P`/`N`/`R`), `effectiveDateTime` *(provisional)* |
| BHS problem code (e.g. 14.1) | `Observation` — system `https://terminology.lakeraven.com/CodeSystem/bhs-problem-code` code `14.1`, `effectiveDateTime` *(provisional)* |
| Dental (V DENTAL) | `Procedure` — system `https://terminology.lakeraven.com/CodeSystem/rpms-dental-ada`, code as RPMS stores it (`0000`, `D1351`, `1206`), `performedDateTime` = visit date, optional `encounter` reference; only `status` `completed` counts, and the code must be a String *(provisional)*. A D-code counts as CPT only in the CPT system; in this system it is V DENTAL |
| Dental exam (PCC V EXAM 30) | `Observation` — system `https://terminology.lakeraven.com/CodeSystem/pcc-exam` code `30`, `effectiveDateTime`; only status `final`, `amended` or `corrected` counts *(provisional)* |
| Currently-pregnant (Reproductive Factors) | `Observation` — LOINC `82810-3` (pregnancy status), `valueCodeableConcept` SNOMED `77386006` (pregnant), `effectiveDateTime` in period |

**Birth date (influenza only).** Influenza reads `Patient.birthDate` strictly: a missing or unparseable value is "cannot determine age", the patient is in no influenza denominator and `NationalGpraReport#influenza_undetermined_age_patients` lists them. The other measures still raise `ArgumentError` on a missing or unparseable `birthDate`.

**Conflicts and subject type (influenza only).** On every arm, an influenza code beside another code in the arm's own system (CVX, CPT, ICD-9, the contraindication reason system) never counts and gives the "cannot determine" gap, but only when it would otherwise be read (a completed or unknown-status Immunization or Procedure, a not-done NMI refusal, a verified or malformed-verification POV, an active and confirmed contraindication) and is dated in its window or, for completed, not-done, verified and active-confirmed records, undated; an unknown-status record needs a date in its window. A not-done CPT NMI refusal is read like the Immunization one. The cross-record same-day CPT refusal rule, stricter than `CPTREFT^BGP0UTL1` (rook#273), cannot determine an N refusal that shares a calendar day and a `[BGP CPT FLU]` code with a competitor that is `not-done` or of unreadable status unless that competitor is itself a clean N refusal. Other systems are ignored. A CPT or POV `subject.type`, when present, must be `Patient`.

**Verification rule (influenza POVs only).** An influenza POV is verified when its `verificationStatus` is
absent, or a Hash with no `coding` key (only `text`, or `{}`); a present `coding` must be an Array of Hashes with no
`entered-in-error` or `refuted` code. A well-formed refuting coding rejects the record. Anything else present (a String,
a Hash whose `coding` is not an Array, a non-Hash entry) is malformed: the record never counts, nothing raises, and the
patient's gap says Rook cannot determine the answer. Dental POVs are read exactly as on main (no `entered-in-error` or
`refuted` coding when `coding` is an Array); this rule does not change them.

**Attribution.** Every resource type except `Immunization` and `AllergyIntolerance` attaches by `subject.reference` or
`beneficiary.reference`, exactly as on main. `Immunization` and `AllergyIntolerance` attach by `patient.reference` only: a
`subject` or `beneficiary` on either is ignored, a `patient.type` that is present must be `Patient`, and when the
reference carries a resource type it must be `Patient` (`Practitioner/x` or `Group/x` attaches to no one; `Patient/x`,
`x`, an absolute `.../Patient/x` and a trailing `/_history/<v>` attach; `Patient/` with no id attaches to no one). Influenza
CPT and POV evidence additionally requires a `subject.reference` that names a Patient by the same rule; one typed
otherwise is not influenza evidence.

**Known contract gaps (loud — from review, tracked for the adapter design):**

- **Service category I (In Hospital)** has no v3-ActCode equivalent and no row;
  it must not collapse into `IMP` (H) — BP exclusions need H and I distinct.
- **ICD-9** facts (diabetes 250.\*, HTN 401.\*, ESRD DX/procs) have no row
  (influenza V04.8/V04.81 is the exception, see the influenza POV row);
  historical POVs/Problem List entries are unrepresentable yet.
- **SNOMED Problem List sets** (PXRM DIABETES / ESSENTIAL HYPERTENSION / END
  STAGE RENAL DISEASE) have no specified coding slot and no engine support.
- **A1c string results** (`<7`, `>14`, `COMMENT`) cannot ride `valueQuantity`;
  the contract needs a `valueString` rule before the engine can band them.
- **Labs/CPTs carry no `encounter` reference**, so "last test done on the
  visit" and same-visit lab/CPT pairing are unrepresentable.
- **Encounter status** must be a real visit (`finished`/`in-progress`); the
  engine drops `cancelled`/`entered-in-error`.
- **Primary provider / CHR (code 53)** has no slot (pregnancy visit path).
- **Reproductive Factors carry-forward**: a "Currently Pregnant = Yes" recorded
  before the period that remains current has no dated row in-period and is lost.
- **BHS POV 14/15** (mood) and BHS visit clinic (BH-clinic sub-numerator) have
  no representation; only BHS problem 14.1 is mapped.
- **Standalone systolic/diastolic Observations** are not read — the contract
  requires the `85354-9` panel with components.
- **Result timestamps are parsed as UTC calendar dates**; adapters must emit
  site-local dates or period-boundary results will misfile.

Engine-side code sets live in `Rook::Crs::Terminology` with their BGP taxonomy
names cited; they are interim hand-seeded sets until the taxonomy extraction
pipeline (#83–#85) supplies them as ValueSets.

## Supplemental facts (non-RPMS sites)

A site that does not run RPMS sends beneficiary class, GPRA community and the
IHS clinic code as supplemental-fact Observations (rook#255). A
supplemental-fact Observation is an `Observation` with any `code.coding` in
system `https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact`
(`Rook::Crs::Terminology::SUPPLEMENTAL_FACT_SYSTEM`) and a `subject` reference
to the Patient. The coding's code names the fact:

| Fact | Value |
|---|---|
| `beneficiary-class` | `valueCodeableConcept.coding` in `https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class` (`Terminology::BENEFICIARY_CLASS_SYSTEM`) with a non-empty String `code` |
| `gpra-community` | `valueBoolean`, exactly `true` or `false` |
| `clinic-code` | `encounter` reference to one of the patient's Encounters, and `valueCodeableConcept.coding` in `https://terminology.lakeraven.com/CodeSystem/ihs-clinic-code` with a non-empty String `code` |

**Channel rule.** `Rook::Crs::Population.new(resources, sources:)` and
`NationalGpraReport.new(..., sources:)` take the `Rook::SourceDescriptor`s
the resources were loaded from (an Array, distinct ids; anything else is
`ArgumentError`). A fact is read only when its `meta.source` (stamped by
`Rook::Ingest`) names one of those descriptors on the `supplemental` channel.
A fact with no `meta.source`, an id not in `sources:`, a `primary_fhir` or
`report_extract` descriptor, a fact code outside the three above, or a subject
that is no Patient in the set is not read and is counted in
`ignored_supplemental_facts`. `Rook::Continuity::Run.from_gpra` and
`Rook::Continuity::GpraRunBuilder.build` take the same `sources:` (default
none, validated the same way) and pass it to `NationalGpraReport`, so a
continuity run reads the same facts; without it no fact is read.

**Reference types.** A fact's `subject.reference` must name type Patient: a
relative `Patient/ID`, optionally with one trailing `/_history/VERSION`, or an
absolute URL ending in `/Patient/ID`. A reference to any other type (for
example `Practitioner/ID` or `Group/ID`) or a bare id with no type is not read
and is counted in `ignored_supplemental_facts`. A `clinic-code` fact's
`encounter.reference` must name type Encounter in the same forms; one that
does not names no Encounter of the patient, so the patient is held out under
`clinic-code`. Other resources (Encounter, Condition, clinical Observations,
Procedure) still resolve their subject by its last segment.

**Status.** `final`, `amended` and `corrected` are read. `entered-in-error`
and `cancelled` are dropped as if absent (not counted). Any other status, or
none, makes the fact unreadable.

**Precedence and conflicts (fail closed).** The sources of a patient's
beneficiary class or GPRA community are its Patient extensions (named
`Patient.extension`) and each readable fact (named by its source id). The
sources of an Encounter's clinic are its own `type` coding (named
`Encounter.type`) and each fact referencing it. `PatientRecord#fact_determination`
and `#clinic_code_determination` report `status`, `value` and `sources`:

- One source, or every source agrees: *determined*, and that value is used.
- Two sources disagree (extension and fact, two facts, two extensions, or
  `Encounter.type` and a fact): *conflict*.
- Any source's value is not of the shape above: *unreadable*, even beside a
  readable value.
- No source: *missing*. For beneficiary class and GPRA community that is
  *could not determine*; it is never "not 01", "not a resident" or a default.
  A clinic missing from every source is unchanged: the Encounter has no IHS
  clinic, and none is invented.

A patient whose beneficiary class or GPRA community is not determined, whose
Encounter clinic is a conflict or unreadable, or who has a `clinic-code` fact
naming no Encounter of theirs, is held out of every measure like a patient
with an undetermined Encounter, and is counted per fact in
`undetermined_fact_counts` (`beneficiary-class`, `gpra-community`,
`clinic-code`; patients, not facts). A determined `04` or `false` is a known
value: the patient is out of the User Population, not held out.

## Site profile (non-RPMS sites)

A site that does not run RPMS has no IHS clinic code on the visit.
`Rook::SiteProfile` applies a versioned YAML profile at the ingest seam
(rook#138) so measure logic still reads the canonical encounter above.

The file has a non-empty string `version` and a `clinic_map`:

- `source` — `department`, `location`, or `encounter_type`
- `system` — an absolute `http://`, `https://`, or `urn:` URI for the site's codes
- `entries` — each `code` maps to an IHS clinic (`[0-9A-Z]{2}`) and a service
  category: `ambulatory`, `day surgery`, `observation`, `hospitalization`,
  `in-hospital`, or `telemedicine`. Duplicate codes are rejected.

Site codes are read only from that system:

- `department` — `Encounter.serviceType.coding[]` (`system` and `code`)
- `encounter_type` — `Encounter.type[].coding[]` (`system` and `code`)
- `location` — `Encounter.location[].location.identifier` (`system` and `value`)

Exactly one readable site code in that system, mapped to a category that has
a v3-ActCode, sets an IHS clinic coding (system
`https://terminology.lakeraven.com/CodeSystem/ihs-clinic-code`, replacing any
prior coding in that system and keeping other systems) as the first `type`
concept (`type[0]`) and sets `class` to `AMB`, `SS`, `OBSENC`, `IMP`, or
`VR`. The clinic coding and `class` each carry extension
`https://terminology.lakeraven.com/StructureDefinition/site-profile-version`
with `valueString` set to the profile version.

A coding in the profile system whose `code` is absent or not a string, or a
location identifier in that system whose `value` is absent or not a string,
makes the encounter undetermined with reason `unreadable site code`, even
when another code in that system is present. Codings and identifiers in
other systems, and location entries with no identifier, are ignored.

Anything else fails closed. The encounter loses its IHS clinic coding and
`class`, and gains extension
`https://terminology.lakeraven.com/StructureDefinition/site-profile-undetermined`
whose `valueString` is `no site code`, `multiple site codes`, `unmapped`,
`unreadable site code`, or `no canonical service category`. Those encounters
are counted. An unknown or absent value is never defaulted to a clinic or a
class.

**In Hospital** (`in-hospital`) stays undetermined (`no canonical service
category`) until the contract gap above closes. It does not become `IMP`.

Before `YAML.safe_load` (no permitted classes, aliases off), `load` walks
`Psych.parse_stream`. A stream with more than one document is rejected. A
mapping that repeats a key at any depth is `InvalidProfileError` naming that
key. A mapping key whose scalar value is `<<` is `InvalidProfileError`
(`merge key << is not allowed`). Psych merges that key — and the merged map
overrides earlier keys such as `version`, `ihs_clinic`, and
`service_category` — when it is a plain `<<`, a quoted `"<<"` or `'<<'`, or
a literal `<<`. Those forms carry no string tag, so each one is refused. An
explicit tag on any node (`!!float`, `!!str`, `!foo`, or any other tag) is
`InvalidProfileError` (`tags are not allowed`). `ArgumentError` and
`TypeError` from `YAML.safe_load` are `InvalidProfileError` too.
