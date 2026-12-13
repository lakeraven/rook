# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `Rook::SiteProfile` maps a non-RPMS site's department, location, or encounter-type codes onto the IHS clinic code and encounter class at the ingest seam. In Hospital stays undetermined until that contract gap closes.

- The golden master recorded from the twin covers every implemented measure, and the committed parity table is complete. The recorder reports unmapped and incomplete measures (rook#242).

- `Rook::Crs::NationalGpraReport` accepts `site_profile:` (a `Rook::SiteProfile::Application`) in place of `resources:`, and reports `site_profile_version`, `undetermined_encounters` and `undetermined_patients`. A patient with an undetermined Encounter is held out of every measure, neither in nor out. `ReportRenderer` names the profile version, adds a "Could not determine" section, and reads every measure not verified while any patient is held out or any undetermined Encounter row is listed. A report refuses a profile version that is empty, not a String, or carries whitespace at its edges or invisible characters; `Rook::SiteProfile.load` also rejects line and paragraph separators. A continuity run built from a report with held-out patients is unreadable, so a comparison reads not determined rather than "left" (rook#173). A reference resolves to its last non-empty segment after one trailing `/_history/VERSION` is removed, so `Patient/ID/_history/VERSION` resolves to its patient; an undetermined Encounter that resolves to no patient is counted in `unattributed_undetermined_encounters` and holds every patient out (a Patient with a blank id is left out). A version of invisible, default-ignorable or blank-filler characters is refused, and `SiteProfile` reads a lone Hash `extension` marker as a list.

### Changed

- Rook::Crs measure ids (and so their MeasureReport canonical URLs) move from the superseded v25 measure ids to v26 measure ids, and the parity Cucumber tag moves from the superseded v25 tag to the v26 tag. No measure logic changed.

### Matches CRS

No measure is yet shown to match CRS.

## [0.1.0] - 2026-12-07

### Matches CRS

No measure is yet shown to match CRS.

### Added

- Rails-free compute library that boots on plain Ruby (Ruby 4.0 or newer). A host application supplies persistence and HTTP.
- Rook::Crs measures (built, not yet shown to match CRS): Poor Glycemic Control, Good Glycemic Control, Controlling High Blood Pressure, Depression Screening 12-17, Depression Screening 18+.
- NDJSON ingest through `Rook::Ingest::NdjsonFeed`, merged by `Rook::Ingest.load`, and CSV report extracts through `Rook::Ingest::TabularFeed`.
- National GPRA report (`Rook::Crs::NationalGpraReport`) with text and HTML rendering (`Rook::Crs::ReportRenderer`), and summary FHIR MeasureReport output (`Rook::MeasureResult`).
- Parity table (`features/parity/report/parity_table.md`) comparing a synthetic population across platforms against a hand-written fixture golden master; measures are not yet shown to match CRS.
- `Rook::Demo`, a UDS-shaped preview over synthetic FHIR, separate from Rook::Crs.
- The test suite builds the gem, installs it into a temporary gem home, and boots it with plain Ruby.
