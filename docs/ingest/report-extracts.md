# Report extracts

A `:report_extract` source is a site-pulled tabular report export, not a FHIR
API export. `Rook::Ingest::TabularFeed` reads one CSV file through a declared,
versioned `Rook::Ingest::ReportMapping` and emits FHIR resources. The feed's
`SourceDescriptor` channel must be `:report_extract`, so a report pull stays
distinguishable from `:primary_fhir` and `:supplemental`. `Rook::Ingest.load`
merges the feed with NDJSON and in-memory feeds when resource identities are
disjoint.

The reference mapping is `etc/report_mappings/encounters.yml`.

## Mapping file

Psych loads the file with `YAML.safe_load` (`permitted_classes: []`,
`aliases: false`). `name` and `version` are non-empty strings. Quote the
version (`version: "1"`); a bare YAML integer is rejected.

`columns` lists every header the extract must carry, in any file order:

| key | meaning |
|---|---|
| `name` | Header text. Exact match, case-sensitive. Unique. |
| `type` | `text` or `date`. |
| `format` | Required on `date`. A `Date.strptime` format. |
| `codes` | Optional on `text`. Map of cell value → FHIR system URI. Keys match exactly. |

`resources` lists what each data row becomes. Builders read column names from
these entries. Two kinds are supported:

- `encounter` — `patient` and `date` name columns. `status` and `class` are
  literals (`finished`, `AMB`). `class` is emitted as a v3-ActCode coding.
- `encounter_diagnosis` — `patient`, `date`, `code`, and `system` name
  columns. The `system` column must declare `codes`. The resource is a
  Condition with category `encounter-diagnosis`, the mapped code system, an
  `encounter` reference to the row's Encounter when the mapping emits one,
  and `recordedDate` set from the date column.

A column the resources do not read is still required in the file and is still
validated. Its value is not copied onto any resource. The reference mapping's
`department_code` is that kind of column.

An absent or blank cell is a rejection. The mapping does not supply defaults.

## Fail closed

The whole file is checked — header, then every data row — before the first
resource is yielded. Any failure raises and discards the extract.

`ExtractRejectedError` (the file was read, and it does not match):

- Missing, extra, renamed, or duplicate headers. Header failures name the
  column and leave `row` nil. A renamed header is reported as the missing
  declared column.
- A data row whose cell count differs from the header, naming `row N`.
- A blank cell, naming the column and row.
- A date that does not parse with the column's format, or that does not
  round-trip (`date.strftime(format) == cell`). `2025-1-5` and `2025-02-30`
  both fail a `%Y-%m-%d` column.
- A `codes` cell that is not an exact key. `icd-10-cm` is not `ICD-10-CM`.
- A patient column whose cell is not a FHIR id: `[A-Za-z0-9\-.]{1,64}`.
- A header with no data rows: the message says `no data rows`.

Data-row numbers start at 1. The header is not a row.

`ExtractUnreadableError` (there is nothing to validate): a missing file, a
directory, bytes that are not valid UTF-8 (`valid_encoding?`), malformed CSV,
or a zero-byte file. The message is `could not read <basename>`. Callers must
not treat that as zero patients. A leading UTF-8 BOM is stripped and is not
an error.

Both errors expose `extract` (basename only), `column`, and `row`. Messages
name the basename, the column, and `row N`. They never echo a whole row. The
offending cell is included only for date columns and for columns that declare
`codes`. A patient id cell is never included.

Only `SystemCallError` (the `Errno::*` family), `IOError`,
`CSV::MalformedCSVError`, and `ArgumentError` / `EncodingError` from reading
bytes are turned into `ExtractUnreadableError`. A bad date stays a rejection.

## Lineage

Every resource gets `meta.source` set to the source URI
(`urn:lakeraven:source:<id>`) and one extension:

`https://terminology.lakeraven.com/StructureDefinition/report-extract-row`

Nested extensions:

| url | value |
|---|---|
| `extract` | `valueString`, the extract basename |
| `row` | `valueInteger`, the data-row number |
| `mapping` | `valueString`, the mapping name |
| `mappingVersion` | `valueString`, the mapping version |

`TabularFeed.lineage(resource)` returns
`{ extract:, row:, mapping:, mapping_version: }`, or nil when the extension
is absent.

Resource ids are the SHA-256 hex digest of the source id, mapping name,
mapping version, resource kind, and row. The digest is 64 characters and
stays a legal FHIR id for any source id the descriptor accepts. The same
extract, mapping, and source always produce the same ids.

## Not yet supported

Excel (`.xlsx`) input, and the Patient, Observation, and Procedure resource
kinds, are follow-ups on issue #155.
