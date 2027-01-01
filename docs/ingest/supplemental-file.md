# The supplemental registration file

A site that does not run RPMS sends Rook two things (ADR 0002): a Bulk FHIR
export of its EHR on the `primary_fhir` channel, and one small CSV file, laid
out the way Rook publishes, on the `supplemental` channel. The CSV carries the
IHS registration facts a vendor FHIR export does not: each patient's IHS
beneficiary classification and eligibility status. This page is for the site
staff who produce that file.

The layout is published as data in the repository:

- `etc/supplemental_layouts/ihs-registration.yml` is the layout itself
  (`name: ihs-registration`, `version: "1"`). Every resource the file produces
  records this name and version.
- `etc/supplemental_layouts/ihs-registration-template.csv` is the header line
  alone. Start from it.

## The file

A UTF-8 CSV file with a header line and one data row per patient. The file
must end with a line break. Column order does not matter; the header names do.
Every column is required, and every cell in every row is required: there are
no optional cells. A cell must not start or end with whitespace.

| Column | Type | Required | Allowed values |
| --- | --- | --- | --- |
| `patient_identifier_system` | text | yes | The identifier system of the patient's identifier, exactly as in `Patient.identifier.system` in your Bulk FHIR export. An absolute URI starting `http://`, `https://` or `urn:`, at most 256 visible ASCII characters, no spaces. |
| `patient_identifier` | text | yes | The patient's identifier value under that system, exactly as in `Patient.identifier.value`. 1 to 64 visible ASCII characters, no spaces. |
| `beneficiary_class` | text | yes | The IHS beneficiary classification, exactly two digits (for example `01`). Recorded under the code system `https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class`. |
| `eligibility_status` | text | yes | The IHS eligibility status: `C` (CHS and direct), `D` (direct only), `I` (ineligible) or `P` (pending verification). Recorded under the code system `https://terminology.lakeraven.com/CodeSystem/ihs-eligibility-status`. |

A synthetic example:

```csv
patient_identifier_system,patient_identifier,beneficiary_class,eligibility_status
urn:example:rook:synthetic-chart,P1,01,C
urn:example:rook:synthetic-chart,P2,01,D
```

## How rows join to patients

Each row joins to one Patient of the Bulk FHIR export by identifier: the row's
`patient_identifier_system` and `patient_identifier` must equal, character for
character, the `system` and `value` of one entry in that Patient's
`identifier` list. Identifiers match exactly as text: case, spacing and
leading zeros all count, so `P1` does not match `p1` and `0012` does not match
`12`. An identifier value or Patient id in the export that is a number rather
than text never matches a row. Any of the Patient's identifiers can be used,
but use one system consistently.

The join is not by FHIR resource id and never guesses. A row that matches no
Patient is reported (see below); it does not attach to anyone.

Only the file the run declares as its supplemental registration file supplies
the beneficiary classification and eligibility status. A value that looks the
same in any other feed, including the Bulk FHIR export itself or a report
extract, is ignored: it sets nothing, and a patient with no row in the
declared file stays "could not determine".

Anything extracted from a document is never read as one of these registration
facts, confirmed or not. A patient known only from document-extracted evidence
never joins to a row, so it is held out like a patient with no row.

## What rejects the whole file

Nothing from the file loads when any of these is true. The error names the
file, the column and the row number (rows count from 1 after the header) and
never repeats a cell's content, except that a repeated patient is named by its
identifier value.

- A column is missing, duplicated, or not in the layout.
- The file is empty, has no data rows, has an empty row, is not valid UTF-8,
  is not readable CSV, or does not end with a line break.
- A cell is blank, has surrounding whitespace or an invisible character, or
  breaks its column's rule in the table above. An eligibility status other
  than `C`, `D`, `I` or `P` is "not a declared code".
- Two rows name the same patient (the same identifier system and value),
  whether or not they agree. The error names both row numbers.

After the file loads, joining it to the Bulk FHIR export also rejects it when:

- one identifier matches more than one Patient of the export;
- rows from two files (or two rows) match the same Patient, for example
  through two different identifiers of that Patient;
- a Patient in the export already carries an IHS beneficiary classification
  that differs from the file's.

## What is reported

- Each loaded value records its source (the supplemental `SourceDescriptor`),
  the file name, the row number, and the layout name and version.
- Each row whose identifier matches no Patient is listed by file and row
  number. Its values are not loaded.
- Each Patient of the export with no row is listed as unknown.

## A patient with no row

A patient with no row has an unknown beneficiary classification and an
unknown eligibility status. Rook never fills them in with a default. Because
the CRS measures depend on registration, such a patient is reported as "could
not determine" and is held out of every CRS measure: it is in no denominator
and no numerator.

## Not carried yet

Version 1 of the layout carries only the beneficiary classification and the
eligibility status. It does not yet carry:

- community of residence, ZIP code or county;
- tribe of membership;
- billed CPT/HCPCS codes by visit.

Do not add columns for these: a column that is not in the layout rejects the
file. They will come in a later layout version.

The CRS measures do not yet read the beneficiary classification from this file.
The GPRA User Population needs both the classification and community of
residence, and version 1 carries no community, so a patient counts toward the
User Population only when the Bulk FHIR export itself carries both. The file
already decides which patients are held out (see above).
