# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Matches CRS

- Poor Glycemic Control (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Good Glycemic Control (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Controlling High Blood Pressure (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Depression Screening 12-17 (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Depression Screening 18+ (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Dental Access (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)

### Added

- `Rook::Crs::Population` reads beneficiary class, GPRA community and IHS clinic code from supplemental-fact Observations (`Rook::Crs::Terminology::SUPPLEMENTAL_FACT_SYSTEM`), but only from resources whose `meta.source` names a `sources:` descriptor on the supplemental channel; any other such Observation is ignored and counted in `ignored_supplemental_facts`. `NationalGpraReport`, `Rook::Continuity::Run.from_gpra` and `Rook::Continuity::GpraRunBuilder.build` take `sources:` (default none, validated as `Population` validates it) and pass it through, so a continuity run reads the same facts. A fact is attached only when its `subject.reference` names type Patient (`Patient/ID`, optionally with `/_history/VERSION`, or an absolute URL ending in `/Patient/ID`); a reference to another type or a bare id is ignored and counted. A clinic-code fact whose `encounter.reference` does not name type Encounter holds the patient out under clinic-code. A missing, conflicting or unreadable fact (extension against fact, or two facts) is could not determine: the patient is held out and counted in `undetermined_fact_counts`, never treated as not 01, not a resident or a default clinic. The parity harness passes each platform's feed sources, so every platform column of the parity table now carries the rpms numbers with no mismatch, and `mismatch_causes.yml` lists no cause (rook#255).

### Changed

- A patient with no beneficiary class or no GPRA community, on any platform, is now held out as could not determine instead of being left out of the User Population, so a continuity run with such a patient is unreadable; a continuity run's `beneficiary_status` fact is true only when the evaluation determined a class (rook#255).

## [0.1.0] - 2026-12-18

### Matches CRS

No measure is yet shown to match CRS.

### Added

- The four 26.0 influenza patient lists (section 2.3.1.7; rook#275) are read through `NationalGpraReport#patient_list` and `on_patient_list?` (`INFLUENZA_PATIENT_LISTS`), built from the same measure objects as the rates: "with" is the numerator, "without" is the denominator less the numerator and the patients Rook cannot determine, who are listed with the measure's gap reason by `influenza_undetermined_list`. An unknown-status influenza record with no readable date is undetermined, and the lists are frozen. Held-out and DEMO patients are on no list. The lists stay out of `results`, `memberships`, the renderers and the golden master. Evidence: `docs/measures/influenza.md`.

- HRSA UDS is recorded as the second program under `definitions/` (rook#241, first slice): `definitions/hrsa-uds/program.yaml`, a provenance note for the Uniform Data System (UDS) 2025 Manual (its page count and sha256 pending, nothing invented) and a pending, fail-closed `hrsa-uds` 2025 layout registered with the extractor. The extractor refuses it until a person with the PDF commits its text rendering and a parser exists; the shared lock now pins `hrsa-uds/program.yaml`.

- Measure classes in `Rook::Crs::Measures` declare the definition clause ids they implement and the release they were verified against (`implements "diabetes-glycemic-control#numerator-2", release: "26.0"`), and `Rook::Definitions::CitationLint` (run by the test suite) fails when a declared clause is missing from its release, when a newer pinned release changes the clause's text, marker, codes or taxonomies, or when a measure class declares nothing. The dossiers in `docs/measures/` cite the clause ids beside their section numbers (rook#235).

- The 26.0 influenza GPRA measures (Influenza 6 months-17 and Influenza 18+; section 2.3.1) are computed by `Rook::Crs::NationalGpraReport` (`INFLUENZA_MEASURES`, `influenza_results`, `undetermined_influenza_records`, `unclassified_immunizations`) and are not yet twin-verified; they stay out of `results`, `memberships`, the renderers and the golden master. Influenza records with no parseable date are counted and never satisfy a numerator. Evidence: `docs/measures/influenza.md`. Conflicting codings fail closed on every arm (CVX, CPT, POV, contraindication reason), a flu CPT or POV needs `subject.type` Patient when present, and only an active, confirmed contraindication counts (stricter than `FLCONT^BGP0D37`, an owner decision).

- An influenza CPT NMI refusal counts: a not-done Procedure in `[BGP CPT FLU]` with PCC refusal reason `N`, dated from birth through the period end (`CPTREFT^BGP0UTL1`, rook#273). A same-day refusal of that code that is not itself a clean N refusal cannot be determined.

- The National GPRA/GPRAMA Report 2026 (v26.0) measure definitions as data under `definitions/` (rook#232, ADR 0004): one reviewable YAML file per measure topic, the denominator populations, an index and one release JSON, every clause traceable to its printed page, with a JSON Schema, a README, a CC0 LICENSE and a lock. `bin/measure-definitions extract` writes them from the pinned text rendering without a network or a PDF; `check` fails when the committed files differ from a fresh extraction.

- The 26.0 dental GPRA measures (section 2.2) are computed by `Rook::Crs::NationalGpraReport` (`DENTAL_MEASURES`, `dental_results`, `undetermined_dental_records`). Dental records with no date are counted and never satisfy a numerator; V DENTAL `1354` and D1201 to D1205 do not count toward fluoride. Evidence: `docs/measures/dental.md`.

- The parity population gains synthetic dental facts (a V DENTAL 0180, a V EXAM 30, and patients at the sealant and fluoride age edges), seeded on the twin through DDR FILER, and the golden master and the parity table carry the three dental rows (rook#150). No sealant or fluoride numerator fact is seeded yet (the twin's ADA and CPT files lack those codes), so those two numerators are not yet verified on the twin and read "not yet shown to match CRS" in the parity table.

- Rook::Crs measures (built, not yet shown to match CRS): Dental Access, Dental Sealants, Topical Fluoride.

- `Rook::MeasureTrend` evaluates a measure over a baseline period and the trailing 12 months to each given month end, through `MeasureDefinition#evaluate`, and reports each month's rate and change from the baseline in percentage points. A baseline or month with an empty denominator has a nil rate, never 0% and never carried forward (rook#124).

- A `blood_pressure` report-extract kind loads vitals rows as vital-signs Observations (LOINC 85354-9 with systolic and diastolic components in mm[Hg]) that reference their visit's Encounter, with `etc/report_mappings/vitals.yml` and a sample extract. A blood_pressure mapping must use an AMB, VR, IMP, SS or OBSENC encounter class and keep its systolic, diastolic and unit columns to itself, a row whose systolic is not above its diastolic is rejected, and `Rook::Ingest.load` raises `DuplicateVisitError` when two report extracts carry the same visit (compared by patient reference and start calendar date; malformed Encounters are skipped). In a mapping with a `blood_pressure` entry, a repeated reading, diagnosis or procedure on a later row adds nothing and keeps the first row's lineage, and a repeated lab collapses only when its value and unit are equal, so one extract can carry a visit's diagnoses beside its readings. Another entry's `patient` cannot name the blood pressure columns. Patient, other vitals and survey kinds remain follow-ups on #193.

- `Rook::SiteProfile` maps a non-RPMS site's department, location, or encounter-type codes onto the IHS clinic code and encounter class at the ingest seam. In Hospital stays undetermined until that contract gap closes.

- The golden master recorded from the twin covers every implemented measure, and the committed parity table is complete. The recorder reports unmapped and incomplete measures (rook#242).

- `Rook::Crs::NationalGpraReport` accepts `site_profile:` (a `Rook::SiteProfile::Application`) in place of `resources:`, and reports `site_profile_version`, `undetermined_encounters` and `undetermined_patients`. A patient with an undetermined Encounter is held out of every measure, neither in nor out. `ReportRenderer` names the profile version, adds a "Could not determine" section, and reads every measure not verified while any patient is held out or any undetermined Encounter row is listed. A report refuses a profile version that is empty, not a String, or carries whitespace at its edges or invisible characters; `Rook::SiteProfile.load` also rejects line and paragraph separators. A continuity run built from a report with held-out patients is unreadable, so a comparison reads not determined rather than "left" (rook#173). A reference resolves to its last non-empty segment after one trailing `/_history/VERSION` is removed, so `Patient/ID/_history/VERSION` resolves to its patient; an undetermined Encounter that resolves to no patient is counted in `unattributed_undetermined_encounters` and holds every patient out (a Patient with a blank id is left out). A version of invisible, default-ignorable or blank-filler characters is refused, and `SiteProfile` reads a lone Hash `extension` marker as a list.

- The README and CHANGELOG match lists are checked against the parity table (rook#207). A measure is listed only when the table reports a match and every platform agrees with the recording, and each entry names the recording's version, BGP build and twin image. The table's `golden_master` now carries them for a recording.

- Rails-free compute library that boots on plain Ruby (Ruby 4.0 or newer). A host application supplies persistence and HTTP.

- Rook::Crs measures (built, not yet shown to match CRS): Poor Glycemic Control, Good Glycemic Control, Controlling High Blood Pressure, Depression Screening 12-17, Depression Screening 18+.

- NDJSON ingest through `Rook::Ingest::NdjsonFeed`, merged by `Rook::Ingest.load`, and CSV report extracts through `Rook::Ingest::TabularFeed`.

- National GPRA report (`Rook::Crs::NationalGpraReport`) with text and HTML rendering (`Rook::Crs::ReportRenderer`), and summary FHIR MeasureReport output (`Rook::MeasureResult`).

- Parity table (`features/parity/report/parity_table.md`) comparing a synthetic population across platforms against a hand-written fixture golden master; measures are not yet shown to match CRS.

- `Rook::Demo`, a UDS-shaped preview over synthetic FHIR, separate from Rook::Crs.

- The test suite builds the gem, installs it into a temporary gem home, and boots it with plain Ruby.

### Changed

- Rook::Crs measure ids (and so their MeasureReport canonical URLs) move from the superseded v25 measure ids to v26 measure ids, and the parity Cucumber tag moves from the superseded v25 tag to the v26 tag. No measure logic changed.

[Unreleased]: https://github.com/lakeraven/rook/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/lakeraven/rook/releases/tag/v0.1.0
