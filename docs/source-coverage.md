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
| `problem-list` | problem list |
| `allergies` | allergies |
| `lab-results` | lab results |
| `vital-signs` | vital signs |
| `pregnancy-status` | pregnancy status |
| `screenings` | screenings |
| `procedures` | procedures |
| `immunizations` | immunizations |

## Declarations

Each adapter declares what it supplies as data next to it. Anything without
an entry supplies nothing.

- `Rook::Ingest::ReportMapping::SUPPLIED_ELEMENTS`, keyed by resource kind.
  `ReportMapping#supplied_elements` is the union over the mapping's kinds.
  A report extract never supplies the registration elements, `problem-list`,
  `allergies` or `pregnancy-status`: its `encounter_diagnosis` kind carries
  visit diagnoses only.
- `Rook::Ingest::FolderSource::Run#supplied_elements` counts only the
  mappings with at least one active file in that run, no failed file of that
  mapping in the run's log and no missing week for it. A mapping with no
  file loaded, a failed file or a missing week supplies nothing, even when
  another of its weeks loaded.
- `Rook::Ingest::BulkExport::SUPPLIED_ELEMENTS`, keyed by FHIR resource type
  (`AllergyIntolerance` supplies `allergies`). Condition is keyed further by
  `:category`, the code of its first category's first coding whatever its
  system, as the engine reads it: `encounter-diagnosis` supplies `diagnoses`
  and `problem-list-item` supplies `problem-list`; a Condition with no
  category or another one supplies nothing. Observation is keyed further:
  `:category` by observation-category code, and `:code` by `[system, code]`
  of its first code coding, so a LOINC 82810-3 Observation supplies
  `pregnancy-status` whatever its category (the engine reads it by that
  code). An Observation supplies the union of both.
  `BulkExport.supplied_elements(resources)` counts only the types,
  categories and codes present. `BulkExport::Result#supplied_elements` is `[]` unless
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
| Poor and Good Glycemic Control (and the Diabetes: Glycemic Control alias) | diagnoses, problem list (DM evidence and entry), lab results, procedures (A1c CPT bands) |
| Controlling High Blood Pressure | diagnoses, problem list (hypertension entries), vital signs, pregnancy status (current-pregnancy exclusion) |
| Depression Screening (both strata) | diagnoses (mood disorder and screening POVs), screenings, procedures (screening CPT) |
| Dental Access | diagnoses (dental POVs), screenings (PCC exam 30), procedures |
| Dental Sealants | procedures |
| Topical Fluoride | diagnoses (fluoride POVs), procedures |
| Influenza (all strata) | diagnoses (POVs), allergies (Anaphylaxis contraindications), procedures (CPT vaccines and refusals), immunizations |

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
  `#numerator`, `#rate`, `#rate_percent` and `#care_gaps` raise
  `Rook::MeasureResult::NotDeterminedError`. Its MeasureReport has status
  `error`, no population count or measureScore, one
  `https://rook.lakeraven.com/fhir/StructureDefinition/could-not-determine-element`
  extension (`MeasureResult::COULD_NOT_DETERMINE_EXTENSION`) per missing element (`valueString` the element id, in element
  order), and the improvementNotation a counted result would carry. It never
  reads as a rate, zero, "not met" or an empty care-gap worklist;
- its membership queries and patient lists raise `NotDeterminedError`, and
  `#memberships` maps its label to `{ could_not_determine: [...] }`;
- its site-wide readers raise `NotDeterminedError` too:
  `#unresolved_bp_readings` for Controlling High Blood Pressure;
  `#influenza_undetermined_age_patients`, `#undetermined_influenza_records`
  and `#unclassified_immunizations` when any influenza measure is
  undetermined; `#undetermined_dental_records` when any dental measure is;
- the report is not complete, with one
  `could not determine <measure>: no loaded source supplies <elements>`
  reason per such measure.

Covered measures evaluate exactly as without coverage, and a report built
without coverage behaves as before. `Rook::Crs::ReportRenderer` prints a
"Source coverage" section after the measure lines, and shows an undetermined
measure as `could not determine (no source for <elements>) not verified`,
with no count or rate. While Controlling High Blood Pressure is undetermined
it leaves out the "Blood pressure readings not placed on a known visit" line.
