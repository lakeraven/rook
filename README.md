# Rook

Rook is a Rails-free, EHR-agnostic Ruby compute gem. A host application supplies persistence and HTTP. The gem is the engine: it boots on plain Ruby and does not depend on Rails.

Ruby 4.0 or newer is required (`rook.gemspec` sets `required_ruby_version` to `>= 4.0.0`).

This README ships inside the gem, which packages only `lib/`, `LICENSE`, `NOTICE`, and `README.md`. Paths such as `features/`, `docs/`, `CLAUDE.md`, and `SECURITY.md` refer to the repository at https://github.com/lakeraven/rook, not the installed gem.

`Rook::Demo` is a UDS-shaped preview over synthetic FHIR. It is not the CRS engine. `Rook::Crs` targets CRS 26.0 and its GPRA measure logic is encoded from the previous release's evidence, with the 26.0 changes not yet applied.

A measure evaluation returns a summary FHIR MeasureReport (`Rook::MeasureResult`). CSV report extracts load through `Rook::Ingest::TabularFeed` (see `features/ingest/epic_report_extract.feature`).

## Install

The gem is not published. Point a Gemfile at the git repository and install:

```ruby
gem "rook", git: "https://github.com/lakeraven/rook"
```

```
bundle install
```

## Run over NDJSON

`Rook::Ingest::NdjsonFeed` reads a directory of FHIR Bulk Data NDJSON (one resource per line). The feed stamps each resource with the feed's source (`NdjsonFeed#stamp`, called from `each_resource`). `Rook::Ingest.load` merges feeds and rejects duplicate source ids and duplicate resources. `Rook::Crs::NationalGpraReport` evaluates the implemented measures for a reporting period.

The directory in the snippet is the committed synthetic demo NDJSON at `lib/rook/demo/fixtures/primary_fhir`. That tree is UDS-shaped preview data. It does not carry the CRS User Population facts (beneficiary class, GPRA community, qualifying visits), so every measure prints `0/0`. The run still exercises the ingest and `Rook::Crs` APIs.

```ruby
require "date"
require "rook"

source = Rook::SourceDescriptor.new(
  id: "synthetic-demo",
  platform: "synthetic",
  channel: :primary_fhir
)
feed = Rook::Ingest::NdjsonFeed.directory(
  "lib/rook/demo/fixtures/primary_fhir",
  source: source
)
resources = Rook::Ingest.load(feed)
period = Rook::ReportingPeriod.new(Date.new(2025, 1, 1), Date.new(2025, 12, 31))
report = Rook::Crs::NationalGpraReport.new(resources: resources, period: period)

puts "resources=#{resources.size}"
report.results.each do |result|
  puts "#{result.measure.id} #{result.numerator}/#{result.denominator}"
end
```

From the repository root, `bundle exec ruby -Ilib` on that file printed:

```
resources=140
crs-v26-diabetes-poor-glycemic-control 0/0
crs-v26-diabetes-good-glycemic-control 0/0
crs-v26-controlling-high-blood-pressure 0/0
crs-v26-depression-screening-12-17 0/0
crs-v26-depression-screening-18- 0/0
```

## Measure areas

`Rook::Crs::Measures` (`lib/rook/crs/measures.rb`) implements three areas. Dossiers are under `docs/measures/`.

- Diabetes glycemic control: poor control (most recent resulted A1c greater than 9) and good control (most recent resulted A1c below 8). See `docs/measures/diabetes-glycemic-control.md`.
- Controlling high blood pressure: last blood pressure of the period below 140/90, ages 18-85. See `docs/measures/controlling-high-blood-pressure.md`.
- Depression screening, in two age strata (12-17 and 18 and older). See `docs/measures/depression-screening.md`.

`Rook::Crs::NationalGpraReport` exposes those measures under the names in the parity table.

`Rook::Crs::ReportRenderer` (`lib/rook/crs/report_renderer.rb`) renders a `Rook::Crs::NationalGpraReport` as text and HTML. Each measure row carries a verification status read from the parity table given to the renderer: the table's crs_parity column for rpms against the CRS recording, which is not a release claim. On any other fixture set, or against an incomplete table, a measure reads `not verified`. A measure also reads `not verified` when the run is incomplete (DEMO status unreadable for a patient in a denominator, CRS 26.0 section 1.2.1); the report then states why on an `Incomplete:` line. From the repository root, `ruby -Ilib examples/crs_gpra_report_demo.rb` prints the text report and writes the HTML report.

## Parity

Parity renders one synthetic population six ways and compares each rendering with a golden master. The platform columns are rpms, epic, greenway, ecw, nextgen, and cerner.

- `rake parity:table` renders the six platforms and writes `features/parity/report/parity_table.md` and `features/parity/report/parity_table.json`.
- `rake parity:check` regenerates that table and fails when the committed report drifts.
- Cucumber features under `features/parity/` exercise the same measures (diabetes glycemic control, controlling high blood pressure, depression screening).
- A difference in a cell is recorded with a cause in `features/parity/mismatch_causes.yml`.

The golden master committed today is the CRS 26.0 recording `features/parity/golden/crs-v26-2025-01-01_2025-12-31.json`, recorded from the twin by `rake parity:record_golden`. The BGP build is `IHS CLINICAL REPORTING 26.0`. It records all eight measures: Poor Glycemic Control, Good Glycemic Control, Controlling High Blood Pressure, Depression Screening 12-17, Depression Screening 18+, Dental Access, Dental Sealants, and Topical Fluoride. The hand-written fixture `features/parity/golden_master/fixture.yml` still exists and is used by tests only.

The population is synthetic, and the RPMS twin used for a live run is synthetic. `CLAUDE.md` lists every variable the live tests need. The twin is disposable and holds only synthetic patients.

## Matches CRS

- Poor Glycemic Control (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Good Glycemic Control (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Controlling High Blood Pressure (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Depression Screening 12-17 (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Depression Screening 18+ (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)
- Dental Access (CRS 26.0, BGP build IHS CLINICAL REPORTING 26.0, twin image ghcr.io/lakeraven/openrpms:bcer-9.0-20261203-78e84d9-ydb)

The population is synthetic. The committed table is `features/parity/report/parity_table.md` (JSON beside it at `features/parity/report/parity_table.json`). In that table `golden_master.source` is `crs`. `complete` is true: the recording covers all eight measures. Every platform cell is determined and no platform has a mismatch.

A measure is listed here only when the committed table's `crs_parity` reads "matches CRS", the golden master is the CRS recording whose CRS version, BGP build and twin image the entry names, and every platform matches it: the table is complete, every platform cell is determined, and no platform has a mismatch. An entry is the measure name followed, in parentheses, by the CRS version, BGP build and twin image, with the values taken from the table's `golden_master`. The two dental measures whose CRS numerators are empty read "not yet shown to match CRS", so they are not listed.

## Built, not yet shown to match CRS

These measures are implemented in `Rook::Crs`. Their current per-platform results are in `features/parity/report/parity_table.md`.

- Dental Sealants
- Topical Fluoride

## Designed, not built

- #150 Dental parity, remaining slice: sealant and fluoride numerator facts. The twin's ADA and CPT files lack those codes, so the CRS numerators for Dental Sealants and Topical Fluoride are empty and those two rows read "not yet shown to match CRS".
- #139 The rest of the CRS national GPRA measure set. The engine today implements the eight measures listed above.
- #98 Area and National export flat file.
- #140 NDW GPRA export.
- #92 MeasureReport as the engine's native output: the subject-list form. The summary form exists as `Rook::MeasureResult`.
- #133 AI/AN stratification.
- #134 Small-count suppression.
- #135 Reviewer hold.
- #141 Run comparison and continuity report.
- #157 Supplemental file. `Rook::Crs::Population` reads beneficiary class, GPRA community and clinic code from supplemental-fact Observations on the supplemental channel (see `docs/measures/fhir-mapping.md`); the file itself and the other supplemental-data port facts are not built. The supplemental-data port is a host interface, not that file.
- #162 and #164 Scheduled loading and a product CLI.
- #177 SMART Backend Services.
- #137 Customer-defined measures supplied outside this gem's code.

## License

Apache-2.0. See `LICENSE` and `NOTICE`.

## Security

See `SECURITY.md`.
