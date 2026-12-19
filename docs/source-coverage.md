# Source coverage

Under ADR 0002 a site's data can come from several sources: a Bulk FHIR
export, the supplemental file, report extracts. Each supplies some NDW and
GPRA data elements and not others. Absence of data is never verification, so
Rook records which loaded source supplies each element and refuses to
evaluate a measure whose inputs no loaded source supplies (rook#158).

## Elements

`Rook::SourceCoverage::ELEMENTS` is the canonical vocabulary, in report order:

| id | label |
| --- | --- |
| `patient-demographics` | patient demographics |
| `ihs-beneficiary-class` | IHS beneficiary classification |
| `gpra-community` | GPRA community of residence |
| `encounters` | encounters |
| `diagnoses` | diagnoses |
| `lab-results` | lab results |
| `vital-signs` | vital signs |
| `screenings` | screenings |
| `procedures` | procedures |
| `immunizations` | immunizations |

## Declarations

Each adapter declares what it supplies as data next to it. Anything without
an entry supplies nothing.

- `Rook::Ingest::ReportMapping::SUPPLIED_ELEMENTS`, keyed by resource kind.
  `ReportMapping#supplied_elements` is the union over the mapping's kinds.
  A report extract never supplies the registration elements.
- `Rook::Ingest::FolderSource::Run#supplied_elements` counts only the
  mappings with an active file in that run. A mapping with no file loaded,
  or whose every file failed, supplies nothing.
- `Rook::Ingest::BulkExport::SUPPLIED_ELEMENTS`, keyed by FHIR resource type
  (and Observation by observation-category code).
  `BulkExport.supplied_elements(resources)` counts only the types and
  categories present. `BulkExport::Result#supplied_elements` is `[]` unless
  the export loaded. A Bulk FHIR export is never the declared source of
  `ihs-beneficiary-class` or `gpra-community`, even when a Patient carries
  the extensions.

Each CRS measure declares the elements it reads in a frozen
`REQUIRED_ELEMENTS` constant (`#required_elements`). Every measure needs the
User Population elements (`patient-demographics`, `ihs-beneficiary-class`,
`gpra-community`, `encounters`), plus every element whose evidence can move a
patient in or out of its denominator or numerator:

| measure | adds |
| --- | --- |
| Poor and Good Glycemic Control | diagnoses, lab results, procedures (A1c CPT bands) |
| Controlling High Blood Pressure | diagnoses, vital signs |
| Depression Screening (both strata) | diagnoses (mood disorder and screening POVs), screenings, procedures (screening CPT) |
| Dental Access | diagnoses (dental POVs), screenings (PCC exam 30), procedures |
| Dental Sealants | procedures |
| Topical Fluoride | diagnoses (fluoride POVs), procedures |
| Influenza (all strata) | diagnoses (POVs and contraindications), procedures (CPT vaccines and refusals), immunizations |

## The coverage report

A run wraps each declared source in
`Rook::SourceCoverage::Source.new(descriptor:, elements:, loaded:)`. A source
that is declared but failed to load (`loaded: false`) supplies nothing,
whatever it declared. `Rook::SourceCoverage.new(sources)` answers
`#suppliers`, `#supplied?`, `#uncovered`, `#failed_sources` and `#rows`, and
`#to_s` lists one line per element (`lab results: cov-bulk`, or
`lab results: none`) followed by one `failed to load: <id> (supplies
nothing)` line per failed source.

## Could not determine

`Rook::Crs::NationalGpraReport.new(..., coverage:)` takes the coverage report.
A measure whose required elements include one no loaded source supplies is
"could not determine" for the whole site:

- its result is `Rook::MeasureResult.could_not_determine`, whose
  `#missing_elements` names the uncovered elements and whose `#denominator`,
  `#numerator`, `#rate` and `#rate_percent` raise
  `Rook::MeasureResult::NotDeterminedError`. Its MeasureReport has status
  `error` and no population count or measureScore. It never reads as a rate,
  zero or "not met";
- its membership queries and patient lists raise `NotDeterminedError`, and
  `#memberships` maps its label to `{ could_not_determine: [...] }`;
- the report is not complete, with one
  `could not determine <measure>: no loaded source supplies <elements>`
  reason per such measure.

Covered measures evaluate exactly as without coverage, and a report built
without coverage behaves as before. `Rook::Crs::ReportRenderer` prints a
"Source coverage" section after the measure lines, and shows an undetermined
measure as `could not determine (no source for <elements>) not verified`,
with no count or rate.
