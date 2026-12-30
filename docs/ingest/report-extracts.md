# Report extracts

A `:report_extract` source is a site-pulled tabular report export, not a FHIR
API export. `Rook::Ingest::TabularFeed` reads one CSV file through a declared,
versioned `Rook::Ingest::ReportMapping` and emits FHIR resources. The feed's
`SourceDescriptor` channel must be `:report_extract`, so a report pull stays
distinguishable from `:primary_fhir` and `:supplemental`. `Rook::Ingest.load`
merges the feed with NDJSON and in-memory feeds when resource identities are
disjoint.

The reference mappings are `etc/report_mappings/encounters.yml`,
`etc/report_mappings/labs.yml`, `etc/report_mappings/procedures.yml`, and
`etc/report_mappings/vitals.yml`. Sample extracts for the lab, procedure and
vitals mappings are `etc/report_mappings/samples/labs.csv`,
`etc/report_mappings/samples/procedures.csv`, and
`etc/report_mappings/samples/vitals.csv` (a header and two synthetic rows
each, patient ids `pt-0001` and `pt-0002`).

The standard supplemental registration file is read by the same
`TabularFeed` through a `registration` mapping, but on the `:supplemental`
channel and joined to Patients by identifier; see
[supplemental-file.md](supplemental-file.md).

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
| lab | `kind`, `patient`, `date`, `code`, `system`, `value`, `unit` |
| procedure | `kind`, `patient`, `date`, `code`, `system` |
| blood_pressure | `kind`, `patient`, `date`, `systolic`, `diastolic`, `unit` |

`columns` lists every header the extract must carry, in any file order:

| key | meaning |
|---|---|
| `name` | Header text. Exact match, case-sensitive. Unique. No leading or trailing whitespace, and no `\p{C}` character. |
| `type` | `text`, `date`, or `decimal`. |
| `format` | Required on `date`. Exactly one `%Y`, one `%m`, and one `%d`. Every other character is a literal and is not `%`. Any other directive, a time part, or a missing part is `InvalidMappingError`. A `text` column cannot declare `format`. A `decimal` column must not have a `format` key at all: a present key is rejected even when the value is false or null, with the same message (`cannot declare a format`). |
| `codes` | Optional on `text`. Map of cell value → absolute URI. A value must start with `http://`, `https://`, or `urn:` and continue with at least one character. It must not contain whitespace or a `\p{C}` character anywhere. Keys match exactly, have no leading or trailing whitespace, and contain no `\p{C}`. A column used as a `patient` reference cannot declare `codes`. A `date` column cannot declare `codes`. A `decimal` column must not have a `codes` key at all: a present key is rejected even when the value is false or null, with the same message (`cannot declare codes`). A lab `unit` column cannot declare `codes`. |

`resources` lists what each data row becomes. Builders read column names from
these entries. A mapping may mix kinds. There is still one entry per kind.
Five kinds are supported:

- `encounter` — `patient` and `date` name columns. `key` is a non-empty list
  of declared columns and must include that entry's patient and date columns.
  Every key column is `text` or `date`. A `decimal` key column is
  `InvalidMappingError`: `encounter key column <name> must be text or date,
  not decimal`.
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
  In a mapping that also has a `blood_pressure` entry the repeat adds
  nothing instead (see "Combined visit extracts").
- `lab` — does not require an `encounter` entry. `patient`, `date`, `code`,
  `system`, `value`, and `unit` each name a column. `code` must name a
  different column from `patient`, `date`, `system`, `value`, and `unit`.
  That distinctness check runs before the column-type checks, so a code that
  names the decimal column is still reported as a code that must differ.
  `unit` must name a different column from `patient`, `date`, `code`,
  `system`, and `value`. That check runs after the code-distinctness check
  and still before the column-type checks. The message is `lab unit must
  differ from its patient, date, code, system, and value columns`.
  `system` must name a text column with a codes map, and every codes value
  must be `http://loinc.org`. A code that is one of the LOINC codes the
  engine reads in a non-lab role is rejected during row validation, before
  any resource is built. The codes are `85354-9` (BP panel), `8480-6`
  (systolic), `8462-4` (diastolic), `44261-6` (PHQ-9 total), and `82810-3`
  (pregnancy status). `lib/rook/crs/population.rb` matches them by code and
  does not check category. The message is `column <name> row N is not a lab
  code`, `column` is the code column, and the message does not include the
  cell text. These codes belong to the vitals and survey kinds that are
  follow-ups on #193.
  `value` must name a `decimal` column. After the cell is normalized, the
  number must be greater than zero. `0`, `0.0`,
  `-0`, `-0.0`, and any negative are rejected: the message says `is not a
  positive result`, names the column and row, and does not include the cell
  text. `0` and negatives are not lab results because a zero is a common
  placeholder for an unresulted test. The check applies only to the lab
  entry's value column, not to every decimal column, and it runs before any
  resource is built. `unit` must name a `text` column with no codes map.
  The resource is an
  Observation with status `final`, category `laboratory`
  (`http://terminology.hl7.org/CodeSystem/observation-category`), the mapped
  LOINC coding, `subject` `Patient/<id>`, `effectiveDateTime` from the date
  column, and `valueQuantity` of `{ value, unit }` only. `valueQuantity` has
  no `system` and no `code`. A lab Observation carries no `issued`: the
  extract has one date, so the engine falls back to `effectiveDateTime`. It
  carries no `encounter` reference. The unit is not asserted to be UCUM. A
  lab row always has a result: a blank value is a rejection, never
  `dataAbsentReason`. Two rows with the same patient, date, system URI, and
  code are a duplicate: the extract is rejected, naming the later row,
  `column` is the code column, and the message contains `duplicate`. In a
  mapping with a `blood_pressure` entry a repeat with an equal value
  (numerically) and unit adds nothing, and one with a different value or
  unit still rejects. The id
  is the length-prefixed digest of the source id, the mapping name, `lab`,
  the patient, the date, the system URI, and the code. Value and unit are
  not part of the id.
- `procedure` — `patient`, `date`, `code`, and `system` each name a column.
  `code` must differ from `patient`, `date`, and `system`, checked before
  the column-type checks. `system` must name a text column with a codes map,
  and every codes value must be `http://www.ama-assn.org/go/cpt`. The
  resource is a Procedure with status `completed`, the mapped CPT coding,
  `subject` `Patient/<id>`, and `performedDateTime` from the date column. It
  carries no `encounter` reference. A duplicate is the same patient, date,
  system URI, and code on a later row, within this kind: the message names
  that row, contains `duplicate`, and `column` is the code column (in a
  mapping with a `blood_pressure` entry the repeat adds nothing). The id
  uses `procedure` where a lab id uses `lab`, then the same patient, date,
  system URI, and code.
- `blood_pressure` — requires an `encounter` entry in the same mapping.
  `patient` and `date` must name the same columns as that encounter.
  `patient`, `date`, `systolic`, `diastolic`, and `unit` must name five
  different columns, checked before the column-type checks (the message says
  the columns must differ, not a type). `systolic` and `diastolic` must name
  `decimal` columns. `unit` must name a `text` column with no codes map.
  Each row must carry `mm[Hg]` exactly in the unit column, and both readings
  must be greater than zero. The resource is an Observation with status
  `final`, category `vital-signs`
  (`http://terminology.hl7.org/CodeSystem/observation-category`), code LOINC
  `85354-9`, `subject` `Patient/<id>`, `effectiveDateTime` from the date
  column, and an `encounter` reference to the Encounter for that row's key.
  It has two components, LOINC `8480-6` (systolic) then `8462-4`
  (diastolic), each with a `valueQuantity` of `{ value, unit: "mm[Hg]",
  system: "http://unitsofmeasure.org", code: "mm[Hg]" }`. It carries no
  top-level value, no `issued`, and no `dataAbsentReason`. Several different
  readings on one visit all load against that visit's one Encounter.

  With a `blood_pressure` entry, three more rules apply, in any entry order.
  The `encounter` entry's `class` must be one of `AMB`, `VR`, `IMP`, `SS`,
  `OBSENC`; the engine excludes a reading by its visit's class for `IMP`,
  `SS` and `OBSENC` only, so any other class would let a reading through
  unjudged. The message names the class and `blood_pressure`. The
  `systolic`, `diastolic` and `unit` columns belong to the blood pressure
  entry: no other entry may name them as a lab value, unit, code or system,
  a procedure or diagnosis code or system, or an encounter key column. The
  message names the column and `blood_pressure`. `patient` and `date` stay
  shared. Mapping `class` is a literal for the whole extract, and the
  engine's ER-clinic exclusion needs a clinic code the extract Encounter
  does not carry, so an extract that mixes ER clinic visits under `AMB`
  cannot be detected. Keep ER clinic visits out of the extract.

  A `patient` column of another entry may not name the blood pressure
  systolic, diastolic or unit column: the mapping is rejected with a message
  naming the column and `blood_pressure`, before any patient type check.

  ### Combined visit extracts

  A mapping that mixes `blood_pressure` with other kinds is one row per
  combination, so a visit with two diagnoses and one reading repeats the
  reading, and one diagnosis with two readings repeats the diagnosis. Only in
  a mapping with a `blood_pressure` entry, a later row whose blood pressure
  (same encounter key values, numerically equal systolic and diastolic),
  `encounter_diagnosis` (same key, system URI and code) or `procedure` (same
  patient, date, system URI and code) has the same identity as an earlier one
  adds nothing: the first row's resource and lineage stand. A repeated lab
  collapses only when its value (numerically, so `7` equals `7.0`) and unit
  are equal. Otherwise it is rejected as `duplicate` on the later row with
  `column` the lab code column, and that conflict is reported even when the
  same row also repeats a reading. Different readings on one visit are all
  kept. Mappings without `blood_pressure` keep every duplicate rejection.
  The whole file is still validated before the first resource is yielded.

A column that no resource field copies is still required in the file and is
still validated. The reference mapping's `department_code` is part of the
visit key and is not copied onto any resource.

An absent or blank cell is a rejection. The mapping does not supply defaults.

## Fail closed

The whole file is checked — header, then every data row, then duplicate
conditions, labs, procedures, and blood pressures — before the first resource is yielded.
Any failure raises and discards the extract.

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
- A column used as a resource `code`, or as a lab `unit`, whose cell does
  not match `/\A[\x21-\x7E]+\z/` (visible ASCII, no space).
- A date that does not parse with the column's format, that does not
  round-trip (`date.strftime(format) == cell`), or whose parsed year is not
  four digits in 1800..2199. `2025-1-5` and `2025-02-30` both fail a
  `%Y-%m-%d` column. `0000-01-01`, `20250-01-01`, and `-2025-01-01` fail the
  year rule.
- A decimal cell that does not match
  `/\A-?(0|[1-9][0-9]*)(\.[0-9]+)?\z/`, or that contains more than 15 digits
  (the sign and the decimal point do not count). The message says `is not a
  decimal` and does not include the cell text. A value with no fractional
  part is an Integer. A value with a fractional part is a Float. `07`,
  `7.`, `.5`, `1e3`, `+7`, and `"7,2"` are rejected. `140` is an integer.
  `7.2` and `0.5` are floats. The grammar also accepts `0` and a leading
  `-` (so `-0.5` is a float). A quoted `"7,2"` cell is rejected as not a
  decimal. An unquoted `7,2` makes the row one cell too wide and is the
  ordinary wrong-number-of-cells rejection (no column named).
- A lab value column, after that decimal normalization, whose number is not
  greater than zero (`0`, `0.0`, `-0`, `-0.0`, and negatives, including a
  negative zero). The message says `column <name> row N is not a positive
  result` and does not include the cell text. `0` and negatives are not lab
  results because a zero is a common placeholder for an unresulted test.
  The check applies only to the lab entry's value column, before any
  resource is built. Another decimal column is not subject to it.
- A lab code the engine reads in a non-lab role: `85354-9` (BP panel),
  `8480-6` (systolic), `8462-4` (diastolic), `44261-6` (PHQ-9 total), or
  `82810-3` (pregnancy status). `lib/rook/crs/population.rb` matches them by
  code without checking category. The message says `column <name> row N is
  not a lab code`. `column` is the code column. The message does not include
  the cell text. The check runs during row validation, before any resource
  is built. These codes belong to the vitals and survey kinds that are
  follow-ups on #193.
- A blood pressure `unit` cell that is not exactly `mm[Hg]`. The message
  says `column <name> row N is not mm[Hg]` and does not include the cell
  text. A unit cell with a space or a character outside visible ASCII, like
  a lab unit, is caught first by the unit check and says `is not a unit`.
- A blood pressure row whose `systolic` is not numerically above its
  `diastolic` (swapped, equal, or equal by value such as `90.0` and `90`).
  The message says `column <systolic> row N is not above column
  <diastolic>`, `column` is the systolic column, and the message carries no
  cell text. The check runs before any resource is yielded.
- A blood pressure `systolic` or `diastolic` cell that is not greater than
  zero (`0`, `-0.0`, negatives). The message says `column <name> row N is
  not a positive result`.
- A `codes` cell that is not an exact key. `icd-10-cm` is not `ICD-10-CM`.
- A patient column whose cell is not a FHIR id: `[A-Za-z0-9\-.]{1,64}`.
- A duplicate condition on a later row: same encounter key, system URI, and
  code. The message names `row N` and contains `duplicate`.
- A duplicate lab or procedure on a later row: same patient, date, system
  URI, and code within that kind. The message names `row N` and contains
  `duplicate`. `column` is the code column.
- In a mapping with a `blood_pressure` entry these repeats (and a repeated
  reading) add nothing instead, except a repeated lab whose value or unit
  differs, which rejects as above.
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
Condition, Observation, and Procedure records the row it was read from.

Resource ids are the SHA-256 hex digest of length-prefixed parts (each part
is prefixed with its byte length). The parts are:

- Encounter: source id, mapping name, and the key values, in key order.
- Condition: source id, mapping name, the key values, the system URI, and
  the code.
- Observation (lab): source id, mapping name, `lab`, patient, date, system
  URI, and code. Value and unit are not part of the id.
- Procedure: source id, mapping name, `procedure`, patient, date, system
  URI, and code.
- Observation (blood pressure): source id, mapping name, `blood_pressure`,
  the encounter key values, and the canonical numeric forms of systolic and
  diastolic (`128` and `128.0` give the same id).

The mapping version is not part of the id. The digest is 64 characters and
stays a legal FHIR id for any source id the descriptor accepts. The id is
hex, so it never contains raw cell text. The same key values, mapping name,
and source always produce the same Encounter id, including when rows are
reordered. The same patient, date, system URI, code, mapping name, and
source always produce the same lab or procedure id, including when rows are
reordered. A different source id produces a different id.

## One visit, one extract

A report-extract Encounter id is per source: it is built from the source id,
so the same visit in two extracts would load as two Encounters and count as
two visits. `Rook::Ingest.load` therefore raises `DuplicateVisitError` when
two different `:report_extract` feeds each yield an Encounter with the same
patient reference and the same start calendar date (the first 10
characters of `period.start`). The message names both source ids and
contains `same visit`; it never names the patient. Put the blood pressure
columns on the visit extract's mapping instead of loading a second extract
for the same visits. A feed is checked only when its source is a report
extract, and an Encounter is considered only when its `subject.reference`
is a string and its `period.start` is a string beginning with a
`YYYY-MM-DD` date; any other Encounter is skipped by this rule and never
raises. One feed with several Encounters on one patient and
date (different keys) is fine, and feeds on other channels are not checked.
A primary FHIR feed plus a report extract carrying the same visit is not
detected; that overlap is out of scope for this rule.

## Not yet supported

Excel (`.xlsx`) input remains a follow-up. Blood pressure vitals now load
through the `blood_pressure` kind. Patient, other vitals, and survey kinds
remain follow-ups on issue #193. The LOINC codes a lab row rejects
(`85354-9`, `8480-6`, `8462-4`, `44261-6`, `82810-3`) belong to the vitals
and survey kinds. Lab Observations from a report
extract are not that vitals kind: they carry no `issued` (the extract has
one date, so the engine falls back to `effectiveDateTime`), no `encounter`
reference, and a unit that is not asserted to be UCUM. A lab row always has
a result. A blank value is a rejection, never `dataAbsentReason`.
