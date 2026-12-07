# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-12-07

### Matches CRS

No measure is yet shown to match CRS. The parity table
(`features/parity/report/parity_table.md`) is where that will be proven once
the golden master is recorded from CRS.

### Added

- Rails-free compute library that boots on plain Ruby (Ruby 4.0 or newer). A host application supplies persistence and HTTP.
- Rook::Crs measures (built, not yet shown to match CRS): Poor Glycemic Control, Good Glycemic Control, Controlling High Blood Pressure, Depression Screening 12-17, Depression Screening 18+.
- NDJSON ingest through `Rook::Ingest::NdjsonFeed`, merged by `Rook::Ingest.load`, and CSV report extracts through `Rook::Ingest::TabularFeed`.
- National GPRA report (`Rook::Crs::NationalGpraReport`) with text and HTML rendering (`Rook::Crs::ReportRenderer`), and summary FHIR MeasureReport output (`Rook::MeasureResult`).
- Parity table (`features/parity/report/parity_table.md`) comparing a synthetic population across platforms against the hand-written fixture golden master.
- `Rook::Demo`, a UDS-shaped preview over synthetic FHIR, separate from the CRS engine.
- The test suite builds the gem, installs it into a temporary gem home, and boots it with plain Ruby.
