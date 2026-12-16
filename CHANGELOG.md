# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `Rook::Crs::Population` reads beneficiary class, GPRA community and IHS clinic code from supplemental-fact Observations (`Rook::Crs::Terminology::SUPPLEMENTAL_FACT_SYSTEM`), but only from resources whose `meta.source` names a `sources:` descriptor on the supplemental channel; any other such Observation is ignored and counted in `ignored_supplemental_facts`. `NationalGpraReport` takes `sources:` and passes it through. A missing, conflicting or unreadable fact (extension against fact, or two facts) is could not determine: the patient is held out and counted in `undetermined_fact_counts`, never treated as not 01, not a resident or a default clinic. The parity harness passes each platform's feed sources, so every platform column of the parity table now carries the rpms numbers with no mismatch, and `mismatch_causes.yml` lists no cause (rook#255).

- The 26.0 dental GPRA measures (Access to Dental Services, Dental Sealants, Topical Fluoride; section 2.2) are computed by `Rook::Crs::NationalGpraReport` (`DENTAL_MEASURES`, `dental_results`, `undetermined_dental_records`) and are not yet twin-verified (rook#150); they stay out of `results`, `memberships`, the renderers and the golden master. Dental records with no date are counted and never satisfy a numerator; V DENTAL `1354` and D1201 to D1205 do not count toward fluoride. Evidence: `docs/measures/dental.md`.

- `Rook::MeasureTrend` evaluates a measure over a baseline period and the trailing 12 months to each given month end, through `MeasureDefinition#evaluate`, and reports each month's rate and change from the baseline in percentage points. A baseline or month with an empty denominator has a nil rate, never 0% and never carried forward (rook#124).

- A `blood_pressure` report-extract kind loads vitals rows as vital-signs Observations (LOINC 85354-9 with systolic and diastolic components in mm[Hg]) that reference their visit's Encounter, with `etc/report_mappings/vitals.yml` and a sample extract. A blood_pressure mapping must use an AMB, VR, IMP, SS or OBSENC encounter class and keep its systolic, diastolic and unit columns to itself, a row whose systolic is not above its diastolic is rejected, and `Rook::Ingest.load` raises `DuplicateVisitError` when two report extracts carry the same visit (compared by patient reference and start calendar date; malformed Encounters are skipped). In a mapping with a `blood_pressure` entry, a repeated reading, diagnosis or procedure on a later row adds nothing and keeps the first row's lineage, and a repeated lab collapses only when its value and unit are equal, so one extract can carry a visit's diagnoses beside its readings. Another entry's `patient` cannot name the blood pressure columns. Patient, other vitals and survey kinds remain follow-ups on #193.

- `Rook::SiteProfile` maps a non-RPMS site's department, location, or encounter-type codes onto the IHS clinic code and encounter class at the ingest seam. In Hospital stays undetermined until that contract gap closes.

- The golden master recorded from the twin covers every implemented measure, and the committed parity table is complete. The recorder reports unmapped and incomplete measures (rook#242).

- `Rook::Crs::NationalGpraReport` accepts `site_profile:` (a `Rook::SiteProfile::Application`) in place of `resources:`, and reports `site_profile_version`, `undetermined_encounters` and `undetermined_patients`. A patient with an undetermined Encounter is held out of every measure, neither in nor out. `ReportRenderer` names the profile version, adds a "Could not determine" section, and reads every measure not verified while any patient is held out or any undetermined Encounter row is listed. A report refuses a profile version that is empty, not a String, or carries whitespace at its edges or invisible characters; `Rook::SiteProfile.load` also rejects line and paragraph separators. A continuity run built from a report with held-out patients is unreadable, so a comparison reads not determined rather than "left" (rook#173). A reference resolves to its last non-empty segment after one trailing `/_history/VERSION` is removed, so `Patient/ID/_history/VERSION` resolves to its patient; an undetermined Encounter that resolves to no patient is counted in `unattributed_undetermined_encounters` and holds every patient out (a Patient with a blank id is left out). A version of invisible, default-ignorable or blank-filler characters is refused, and `SiteProfile` reads a lone Hash `extension` marker as a list.

- The README and CHANGELOG match lists are checked against the parity table (rook#207). A measure is listed only when the table reports a match and every platform agrees with the recording, and each entry names the recording's version, BGP build and twin image. The table's `golden_master` now carries them for a recording.

### Changed

- A patient with no beneficiary class or no GPRA community, on any platform, is now held out as could not determine instead of being left out of the User Population, so a continuity run with such a patient is unreadable; a continuity run's `beneficiary_status` fact is true only when the evaluation determined a class (rook#255).

- Rook::Crs measure ids (and so their MeasureReport canonical URLs) move from the superseded v25 measure ids to v26 measure ids, and the parity Cucumber tag moves from the superseded v25 tag to the v26 tag. No measure logic changed.

### Matches CRS

- Poor Glycemic Control (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Good Glycemic Control (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Controlling High Blood Pressure (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Depression Screening 12-17 (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Depression Screening 18+ (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)

## [0.1.0] - 2026-12-07

### Matches CRS

- Poor Glycemic Control (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Good Glycemic Control (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Controlling High Blood Pressure (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Depression Screening 12-17 (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Depression Screening 18+ (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)

### Added

- Rails-free compute library that boots on plain Ruby (Ruby 4.0 or newer). A host application supplies persistence and HTTP.
- Rook::Crs measures (built, not yet shown to match CRS): Poor Glycemic Control, Good Glycemic Control, Controlling High Blood Pressure, Depression Screening 12-17, Depression Screening 18+.
- NDJSON ingest through `Rook::Ingest::NdjsonFeed`, merged by `Rook::Ingest.load`, and CSV report extracts through `Rook::Ingest::TabularFeed`.
- National GPRA report (`Rook::Crs::NationalGpraReport`) with text and HTML rendering (`Rook::Crs::ReportRenderer`), and summary FHIR MeasureReport output (`Rook::MeasureResult`).
- Parity table (`features/parity/report/parity_table.md`) comparing a synthetic population across platforms against a hand-written fixture golden master; measures are not yet shown to match CRS.
- `Rook::Demo`, a UDS-shaped preview over synthetic FHIR, separate from Rook::Crs.
- The test suite builds the gem, installs it into a temporary gem home, and boots it with plain Ruby.
