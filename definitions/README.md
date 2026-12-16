# Measure definitions as data

This directory holds published clinical quality measure definitions as plain text data:
one reviewable, diffable file per measure topic, every clause traceable to the page of the
document it came from. It stands alone: nothing here refers to a path outside this
directory, and no PDF or other binary is kept in it. The data is licensed CC0 1.0
Universal (see `LICENSE`); the documents it was extracted from are US federal works in the
public domain.

## What is here

```
LICENSE                       CC0 1.0 Universal
README.md                     this file
schema/definition-1.json      the JSON Schema (draft 2020-12) every data file satisfies
<program>/program.yaml        the program: issuer, jurisdiction, release cadence, source terms
<program>/<release>/source.yaml        the source document: title, publisher, URL, page count, PDF sha256
<program>/<release>/<topic-slug>.yaml  one file per measure topic
<program>/<release>/populations.yaml   the denominator populations the topics refer to
<program>/<release>/index.yaml         every topic with its section, title, group and markers
<program>/<release>.json               the whole release in one file (same content as the YAML files)
<program>/<release>.lock.json          the sha256 of every file of the release
```

Today there is one program, `ihs-crs` (the Indian Health Service Clinical Reporting System
National GPRA/GPRAMA Report), and one release, `26.0`.

## The schema

`schema/definition-1.json` is a JSON Schema, draft 2020-12, with the stable identifier
`urn:rook:definitions:schema:definition-1`. Every data file begins with `schema_version`
(`"1"`) and `kind`, and `kind` selects the rest of the schema:

| `kind` | file |
|---|---|
| `program` | `<program>/program.yaml` |
| `source` | `<program>/<release>/source.yaml` |
| `topic` | `<program>/<release>/<topic-slug>.yaml` |
| `populations` | `<program>/<release>/populations.yaml` |
| `index` | `<program>/<release>/index.yaml` |
| `release` | `<program>/<release>.json` |

The schema is program-neutral. Every key is required, no other key is allowed, and a file
that breaks the schema is rejected with the file and the JSON pointer of the failure.

A `topic` file has, in this order: `schema_version`, `kind`, `program`, `release`, `slug`,
`source`, `section`, `title`, `group`, `owner_program`, `national_reporting`, `denominators`,
`numerators`, `definitions`, `target` (a clause, or `null` for a topic with no target),
`patient_lists` and `notes`. `source` names the text rendering the topic was extracted from
(`file`, `sha256`) and the extractor (`tool`, `version`). `owner_program` is `null`: the
rendering omits owners and contacts, and the extractor never invents them.

A clause has, in this order:

| key | meaning |
|---|---|
| `id` | the clause id, see below |
| `section` | the printed section number of the subsection the clause is in, for example `2.1.2.4` |
| `page` | the page number printed in the document's footer, where the clause starts |
| `pdf_page` | the 1-based page of the text rendering (and of the PDF) where the clause starts |
| `marker` | `GPRA`, `GPRAMA`, `+` or `§` when the printed item starts with that marker, else `null` |
| `text` | the printed words, verbatim |
| `taxonomies` | the names printed inside `[ ]`, in order, without duplicates |
| `codes` | `{label, code, through}` for each code printed after a code-system label |

`text` is whitespace-normalised only: each printed line is stripped, runs of spaces collapse
to one, and lines are joined with one space. The item number, a leading `GPRA:` or
`GPRAMA:`, and a leading bullet are not part of `text`; page headers and footers never are.
A footnote printed at the foot of a page that a clause runs across stays in that clause's
text, where it is printed.

`codes` records a code only after a printed code-system label (`ICD-9`, `ICD-10`,
`POV ICD-10`, `Procedure ICD-10`, `CPT`, `Current Procedural Terminology (CPT)`,
`LOINC taxonomy`, `Immunization (CVX) codes`, `Clinic code`, ...), literally as printed
(wildcards such as `E10.*` kept). A range printed with `through` or `to` has its end in
`through`. A code run ends at the first word that is not a code; codes outside a run are
still in `text`.

## Clause ids

An id is `<topic-slug>#<part>`. The slug is the title downcased with every run of
characters other than `a-z0-9` replaced by `-` and trimmed of `-`.

| id | clause |
|---|---|
| `<slug>#denominator-N` | denominator number N, as printed |
| `<slug>#numerator-N` | numerator number N, as printed |
| `<slug>#definition-<title-slug>` | the definition titled so; a repeated title gets `-2`, `-3` |
| `<slug>#patient-list-N` | the Nth patient list entry |
| `<slug>#target` | the target |
| `<slug>#national-reporting` | the national reporting statement |
| `<slug>#note-N` | the Nth note: printed text that belongs to no numbered item, definition or list entry |
| `populations#criterion-<section>-N` | the Nth bulleted criterion of that section of `populations.yaml` |

A note printed between a topic's heading and its first numbered subsection has the section
`<topic section>.0`.

## Page and pdf_page

`page` is the number printed in the footer of the document, the one its table of contents
cites. `pdf_page` counts pages of the rendering from 1, covers and contents pages included,
so it is larger (in release 26.0 by 3). A clause is cited by its page and its id.

## How to cite

Cite the release, the clause id and the printed page: for example *IHS CRS 26.0,
`diabetes-glycemic-control#numerator-2`, p. 10*. The clause `section` gives the printed
section number and `source.yaml` the document's title, publisher, URL and PDF sha256, so
the citation can be checked against the published PDF.

## Regenerating

The topic files, `populations.yaml`, `index.yaml`, `<release>.json` and the lock are
written by the extractor from the pinned text rendering of the document, and never edited by
hand:

```
measure-definitions extract ihs-crs 26.0
measure-definitions check ihs-crs 26.0
```

`extract` reads the rendering, refuses it unless its sha256 is the one its provenance note
records, builds every file in memory, and writes only if all of it succeeded. Running it
twice writes identical bytes. `check` re-extracts and names every committed file that
differs. `source.yaml` and `program.yaml` are written by hand; the lock pins them too.

The files are YAML in a restricted style: every string double-quoted, integers and `null`
bare, no anchors, aliases or tags, an empty list written `[]`, a fixed key order.
