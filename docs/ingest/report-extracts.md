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

`ReportMapping.load` reads the file with `File.binread`, forces UTF-8, and
rejects invalid UTF-8 as `InvalidMappingError`. That check does not depend
on `Encoding.default_external`. Psych then loads the text with
`YAML.safe_load` (`permitted_classes: []`, `aliases: false`). `load` rescues
`SystemCallError` (the `Errno` family), `Psych::Exception` (syntax errors,
aliases, disallowed classes), `EncodingError`, and `InvalidMappingError`
raised while building the mapping (an empty file, for example). Each becomes
`InvalidMappingError` whose message names the file basename.
`ReportMapping.new` raises `InvalidMappingError` and does not add the
basename.

`name` and `version` are non-empty strings with no leading or trailing
whitespace, and both are frozen after load. `name` and `version` also reject
any `\p{C}` character (control, format, private use, unassigned, or
surrogate). Quote the version (`version: "1"`); a bare YAML integer is
rejected. The version travels in lineage. It is not part of resource ids.
The columns list is frozen. Every string on a column is frozen: `name`,
`type`, `format`, and each `codes` key and value. Strings and arrays on a resource entry are
dup'd from the input and frozen. The caller's objects stay unfrozen and
are not aliased.

Unknown keys are rejected. The allow-list for each level:

| level | keys |
|---|---|
| mapping | `name`, `version`, `columns`, `resources` |
| column | `name`, `type`, `format`, `codes` |
| encounter | `kind`, `patient`, `date`, `key`, `status`, `class` |
| encounter_diagnosis | `kind`, `patient`, `date`, `code`, `system` |

`columns` lists every header the extract must carry, in any file order:

| key | meaning |
|---|---|
| `name` | Header text. Exact match, case-sensitive. Unique. No leading or trailing whitespace, and no `\p{C}` character. |
| `type` | `text` or `date`. |
| `format` | Required on `date`. Exactly one `%Y`, one `%m`, and one `%d`. Every other character is a literal and is not `%`. Any other directive, a time part, or a missing part is `InvalidMappingError`. |
| `codes` | Optional on `text`. Map of cell value → absolute URI. A value must start with `http://`, `https://`, or `urn:` and continue with at least one character. It must not contain whitespace or a `\p{C}` character anywhere. Keys match exactly, have no leading or trailing whitespace, and contain no `\p{C}`. A column used as a `patient` reference cannot declare `codes`. |

`resources` lists what each data row becomes. Builders read column names from
these entries. Two kinds are supported:

- `encounter` — `patient` and `date` name columns. `key` is a non-empty list
  of declared columns and must include that entry's patient and date columns.
  A cell in a key column may contain U+0020 but no other whitespace, and it
  must be Unicode NFC. Rows whose key columns are equal become one Encounter;
  its lineage row is the first such row. `status` is `finished` or
  `in-progress`. `class` is an encounter class code, compared
  case-sensitively: `AMB`, `EMER`, `FLD`, `HH`, `IMP`, `ACUTE`, `NONAC`,
  `OBSENC`, `PRENC`, `SS`, `VR`. `class` is emitted as a v3-ActCode coding.
- `encounter_diagnosis` — requires an `encounter` entry in the same mapping.
  `patient` and `date` must name the same columns as that encounter. `code`
  must name a different column from `patient`, `date`, and `system`.
  `system` must name a text column that declares `codes`. The resource is a
  Condition with category `encounter-diagnosis`, the mapped code system, an
  `encounter` reference to the Encounter for that row's key, and
  `recordedDate` set from the date column. Two rows with the same encounter
  key, the same system URI, and the same code are a duplicate: the extract
  is rejected, naming the later row, and the message contains `duplicate`.

A column that no resource field copies is still required in the file and is
still validated. The reference mapping's `department_code` is part of the
visit key and is not copied onto any resource.

An absent or blank cell is a rejection. The mapping does not supply defaults.

## Fail closed

The whole file is checked — header, then every data row, then duplicate
conditions — before the first resource is yielded. Any failure raises and
discards the extract.

`ExtractRejectedError` (the file was read, and it does not match):

- Header checks run in order: missing columns, then duplicate names, then
  extras. A renamed header is reported as the missing declared column. A
  header-less file fails on a missing declared column and never echoes a data
  cell. Header failures leave `row` nil. A missing column is echoed, because
  it is a declared name. An extra or duplicated header is echoed in the
  message and in `column` only when that header is 1 to 64 characters and
  contains no `\p{C}`. Otherwise `column` is nil, the message says `an
  unexpected column` or `a duplicated column`, and the header text is left
  out.
- A data row whose cell count differs from the header, naming `row N`.
- Trailing completely empty CSV rows after the last data row are dropped. An
  empty row between data rows is rejected, naming that row.
- A blank cell, naming the column and row. Blank means the cell matches
  `/\A[[:space:]]*\z/` (empty after removing all Unicode whitespace).
- Leading or trailing Unicode whitespace, or any `\p{C}` character (control,
  format such as U+200B, U+00AD, or a mid-cell U+FEFF, private use,
  unassigned, or surrogate), naming the column and row. Cells are not
  trimmed.
- A key-column cell that contains whitespace other than U+0020
  (`/[[:space:]&&[^ ]]/`) or that is not Unicode NFC
  (`String#unicode_normalized?(:nfc)`). `FAM MED` is accepted. A no-break
  space, a line separator (U+2028), or a decomposed combining mark is
  rejected. The message names the column and row and does not include the
  cell text.
- A column used as a resource `code` whose cell does not match
  `/\A[\x21-\x7E]+\z/` (visible ASCII, no space).
- A date that does not parse with the column's format, that does not
  round-trip (`date.strftime(format) == cell`), or whose parsed year is not
  four digits in 1800..2199. `2025-1-5` and `2025-02-30` both fail a
  `%Y-%m-%d` column. `0000-01-01`, `20250-01-01`, and `-2025-01-01` fail the
  year rule.
- A `codes` cell that is not an exact key. `icd-10-cm` is not `ICD-10-CM`.
- A patient column whose cell is not a FHIR id: `[A-Za-z0-9\-.]{1,64}`.
- A duplicate condition on a later row: same encounter key, system URI, and
  code. The message names `row N` and contains `duplicate`.
- A header with no data rows: the message says `no data rows`.

Data-row numbers start at 1. The header is not a row.

`ExtractUnreadableError` (there is nothing to validate): a missing file, a
directory, bytes that are not valid UTF-8 (`valid_encoding?`), malformed CSV,
a zero-byte file, a file that is only Unicode whitespace, or raw bytes that
do not end with `\n`. A non-empty file whose raw bytes do not end with a
line break is rejected before parsing, so a cut-off last row is never
loaded. Its message is `could not read <basename>: the file does not end
with a line break (possibly truncated)`. A zero-byte file and the other
unreadable cases use `could not read <basename>`. Callers must not treat
either message as zero patients. A leading UTF-8 BOM is stripped and is not
an error.

Both errors expose `extract` (basename only), `column`, and `row`. Messages
name the basename, the column, and `row N`. A date rejection also names the
expected format. They never include cell text, they never echo a whole row,
and they stay short.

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
is absent. An Encounter's row is the first row that carried its key. Each
Condition records the row it was read from.

Resource ids are the SHA-256 hex digest of length-prefixed parts (each part
is prefixed with its byte length). The parts are:

- Encounter: source id, mapping name, and the key values, in key order.
- Condition: source id, mapping name, the key values, the system URI, and
  the code.

The mapping version is not part of the id. The digest is 64 characters and
stays a legal FHIR id for any source id the descriptor accepts. The id is
hex, so it never contains raw cell text. The same key values, mapping name,
and source always produce the same Encounter id, including when rows are
reordered.

## Not yet supported

Excel (`.xlsx`) input, and the Patient, Observation, and Procedure resource
kinds, are follow-ups on issue #155.
