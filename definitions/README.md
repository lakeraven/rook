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
<program>/<release>/populations.yaml   the denominator populations the topics refer to (headings and criteria)
<program>/<release>/index.yaml         every topic with its section, title, group and markers
<program>/<release>/fhir/<slug>.json   one FHIR R4 Measure per topic, projected from the YAML (programs that publish them: ihs-crs)
<program>/<release>.json               the whole release in one file (same content as the YAML files)
<program>/<release>.lock.json          the sha256 of every file of the release
definitions.lock.json                  the sha256 of the shared files above (LICENSE, README.md, the schema, each program's program.yaml)
```

Today there are two programs. `ihs-crs` is the Indian Health Service Clinical Reporting
System National GPRA/GPRAMA Report (release `26.0` committed, `25.0` pending). `hrsa-uds` is the
Health Resources and Services Administration Uniform Data System (release `2025` pending: its
rendering is not committed yet, so it has no release directory or lock).

## FHIR Measures

For `ihs-crs`, `<program>/<release>/fhir/<slug>.json` holds one FHIR R4 Measure per topic, so
a FHIR MeasureReport can name its measure by a canonical URL that is real, versioned and
traceable to the pinned PDF. It is generated from the YAML files of the release only (never the
rendering or the PDF), is not a `definition-1` data file, and, like every other file of the
release, is pinned by `<program>/<release>.lock.json`.

- `url` is the Rook canonical `https://rook.lakeraven.com/fhir/Measure/<program>-<slug>`, the
  same for every release of a topic. There is no `id`: some slugs are longer than FHIR's 64
  characters.
- `version` is the release. `status` is `active` for the newest committed release of the
  program, `retired` for an older one and `draft` for one not committed or newer. Status
  therefore depends on the newest committed release: committing a newer release retires the
  older one's Measures, so the older release is regenerated and re-locked at the same time.
- `scoring` is `proportion`.
- `relatedArtifact` has one `citation` entry: the label (`<program> <release> §<section>`),
  the source document's title and URL from `source.yaml`, and a citation text that gives the
  section, the page (`page N`, or `pages A-B` over every clause of the topic) and
  `PDF sha256 <hash>` from `source.yaml`.
- There is one `group` per numerator. Its `code` is a coding in
  `https://rook.lakeraven.com/fhir/CodeSystem/definition-clause-id` whose code is that
  numerator's clause id; a MeasureReport group for the same clause carries the same coding.
  Its `population` list is every denominator of the topic followed by that numerator. Each
  population's `description` is the clause `text` verbatim and its `extension`
  (`https://rook.lakeraven.com/fhir/StructureDefinition/definition-clause-id`) carries the
  clause id. The YAML records no pairing of denominators with numerators, so none is invented:
  every denominator is listed with each numerator, so the groups are R4-structural and not a
  computable proportion until the pairing is recorded.
- There is no CQL: no `criteria.expression` is written and the Measure has no `library`, because
  no CQL Library exists. `criteria` has `language` `text/plain` and a `reference`
  (`urn:rook:definitions:<program>:<release>:<clause id>`) back to the clause.
- The generator fails closed on its inputs and names every topic it leaves out. No Measure is
  written for any topic when `source.yaml` is missing, unparsable, of another program or release,
  or has no valid `pdf_sha256`. A single topic is left out when its file does not parse, its
  `kind` is unknown, its `program` or `release` differs, it has no numerators or no
  denominators, a clause lacks a `page` or has one that is not an Integer >= 1 (every
  denominator, numerator, definition, patient list, note, `national_reporting` and non-null
  `target` clause), a denominator or numerator `id` does not start with `<slug>#` or its `text`
  is not a non-empty String, two clauses share an `id`, `title` or `section` is not a non-empty
  String, its `slug` is not lowercase letters and digits joined by single hyphens or differs from
  its file name without `.yaml`, or another file has the same slug (both files
  are named, neither is projected). `extract` writes the rest, prints `not generated: <entry>`
  to stderr for each and exits 1; `check` prints the same lines and exits non-zero.

A MeasureReport Rook emits for a measure that cites these clauses carries
`measure` = `<url>|<version>`, and its denominator and numerator populations carry the clause id
of the denominator and numerator they count in the same `definition-clause-id` extension, so
strata (for example the influenza age groups) stay distinguishable. `FhirMeasure.project` raises
ArgumentError for a `status` other than active, retired or draft.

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
A page footnote is not part of the clause it interrupts: a footnote block is taken out of the
text around it, so a clause that runs across the page is contiguous, and each footnote becomes
a note of its topic (see below). A footnote block starts at a line that is only a one or two
digit number printed left of the page's body margin (column 4 or less) and runs to the page
footer; it is accepted only when it starts after the page's last body line, when the footnote
numbers on a page are consecutive and continue the document's sequence (1, 2, 3, ...), and
when each number is referenced on the page where the footnote is printed: a bare token with
that number directly after a word or a closing parenthesis, not after `than`, `(<)`, `(>)`,
`(≥)`, `(≤)`, `to`, `through`, `age` or `ages`, and not itself a code of a labelled code run
(a footnote numeral a code run skips, below, is a reference). A number on an earlier page, such
as one in the table of contents, is not a reference. Otherwise the extraction fails naming the
page and the footnote.

`taxonomies` records only taxonomy names. The text inside `[ ]`, with a hyphen that ended a
printed line rejoined, is split on `, ` and ` and `; a part is a taxonomy name when it is
capitals, digits and `/ . -` and spaces with at least two words (`BGP HGBA1C CPTS`). Acronyms
such as `[ER]` or `[ETDRS]`, health factor ids such as `[F003]`, `[Problem List only]` and the
comparison symbols `[>]` are not taxonomy names and are not recorded; they stay in `text`.

`codes` records a code only in a code run, which starts after a printed code-system label
(`ICD-9`, `ICD-10`, `POV ICD-10`, `Procedure ICD-10`, `CPT`, `Current Procedural Terminology
(CPT)`, `LOINC taxonomy`, `Immunization (CVX) codes`, `Clinic code`, ...) and a code, and
records each code literally as printed (wildcards such as `E10.*` kept). The run:

- continues past the descriptions printed after a code (`23 (Surgical), 30 (Emergency Room
  [ER]), 44`, `2021F Dilated macular exam, 2022F`) and past `old codes`, whether printed
  `(old code)` or `or old codes 90918 through 90925`;
- continues past a taxonomy bracket when `and`, `or` or a comma follows it and then a code
  (`995.0 through 995.3 [BGP ASA ALLERGY 995.0-995.3] and E942.9`), and joins codes with
  `with` / `WITH` when a code follows it (`(CPT) 82043 WITH 82570`; `with modifier 09950` is
  not a code and is skipped);
- ends a code at a `[` glued to it (`B19.1*[BGP ECQM HEP B DXS]` is the code `B19.1*` and the
  taxonomy `BGP ECQM HEP B DXS`);
- never reads parenthesised text as codes (`I21.* (excluding I21.A1), I22.0` has I21.* and
  I22.0, not I21.A1), nor a number inside a description (`CPT 3044F represents A1c less than
  (<) 7`: 3044F only);
- makes `through` or `to` (also printed glued, `through77049`) and a second code a range,
  `{code, through}`; a hyphenated code whose two sides are codes is a range too, whatever
  their lengths (`200-202`, `I23.0-I23.6`, `F10.220-F10.29`), unless it has the LOINC shape
  (digits, a hyphen, one check digit: `17855-8`), which is one code;
- after a label that introduces a list "containing" strings and codes (`Patient Education
  codes containing`, `Patient education code containing`; a leading `All` is not part of the
  label, which is recorded as printed from `Patient`), skips the printed strings and words
  before the first code (`“TO-”`, `“-SHS,”`, `AOD-BNI`: no digit, not codes), and reads the
  code-shaped tokens after them as usual, with `(old codes)` transparent; a `SNOMED` inside
  the list starts its own run under its own label;
- skips a number right after a code that is the number of a footnote printed on the same
  page (`Clinic codes 17 7 or 18 8` has the codes 17 and 18; 7 and 8 are footnote
  references);
- ends at a `[` taxonomy not followed by a continuation (above), a bullet or dash, the next
  label, a `;` or `.` printed right after a code, a `.` or `:` that ends a description, an
  unmatched `)`, or the end of the clause. A `;` after a description word separates entries as
  a comma does and does not end the run.

Labels match whatever their case and are recorded as printed (`clinic code 39` has the label
`clinic code`). `SNOMED` and `SNOMED code` are labels: `SNOMED 408947007` is a code, while
`SNOMED data set PXRM DIABETES` names a data set and records none. Codes outside a run are
still in `text`.

## Clause ids

An id is `<topic-slug>#<part>`. The slug is the title downcased with every run of
characters other than `a-z0-9` replaced by `-` and trimmed of `-`.

| id | clause |
|---|---|
| `<slug>#denominator-N` | denominator number N, as printed |
| `<slug>#numerator-N` | numerator number N, as printed |
| `<slug>#definition-<title-slug>` | the definition titled so (a title may end in `:`, which the slug drops); a repeated title gets `-2`, `-3` |
| `<slug>#patient-list-N` | the Nth patient list entry |
| `<slug>#target` | the target |
| `<slug>#national-reporting` | the national reporting statement |
| `<slug>#note-N` | the Nth note, in the order printed: a `Note:` paragraph that belongs to no numbered item, definition or list entry, or a page footnote |
| `populations#criterion-<section>-N` | the Nth bulleted criterion of that section of `populations.yaml` |

A definition title is a line at the body margin of a Definitions subsection, not a bullet,
`Note:` or `Table N` caption, with deeper text (or a bullet) under it, whatever its last
character (`Tdap Immunization:`). A margin line that ends in `.` and has deeper text under it
could be a sentence or a title, and the extraction fails naming the subsection.

A note printed between a topic's heading and its first numbered subsection (a topic-level
note) has the topic's own section (`2.4.3`); no section number is invented. A page footnote is a note whose `text` is the
footnote verbatim, starting with its printed number (`1 Validation study ...`); its `page` and
`pdf_page` are those of the page it is printed on and its `section` the numbered subsection
open there.

`populations.yaml` keeps every numbered heading of section 1.2 in `sections` (`section`,
`title`, `page`, `pdf_page`, in order) beside the `criteria`, one clause per bulleted
criterion. A heading in that range that is not under 1.2 fails the extraction.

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

The topic files, `populations.yaml`, `index.yaml`, `fhir/<slug>.json`, `<release>.json` and the lock are
written by the extractor from the pinned text rendering of the document, and never edited by
hand:

```
measure-definitions extract ihs-crs 26.0
measure-definitions lock
measure-definitions check ihs-crs 26.0
```

`extract` reads the rendering, refuses it unless its sha256 is the one its provenance note
records, builds every file in memory, and writes only if all of it succeeded. It fails
rather than drop printed text: a numbered line out of sequence at any indent (lettered
sub-items `A.` are allowed), text before item 1 or under a topic heading that is not a
`Note:`, a footnote block that breaks the rules above, a heading in section 1.2 that is not
under 1.2, a margin line ending in `.` that could be a definition title, or a title that is
not the one the document's table of contents prints. Running it twice writes identical bytes. `check` re-extracts, names every
committed file that differs, and checks the locks. `source.yaml` and `program.yaml` are
written by hand; the locks pin them too.

Two locks cover every file of `definitions/`: `<program>/<release>.lock.json`, written by
`extract`, pins the files of one release, and `definitions.lock.json`, written by
`measure-definitions lock`, pins a fixed set: `LICENSE`, `README.md`, `schema/definition-1.json`
and the `<program>/program.yaml` of each registered program, and nothing else. A release lock
exists only for a registered (program, release) pair. A hand edit to a pinned file, a file no
lock pins (an extra file next to the extractor's output stays unpinned however often `lock` is
run), a lock of an unregistered release, a file named like a lock anywhere else, or a binary
file fails `check` naming the file; the shared lock and the release locks of registered
releases are the only files no lock pins. Edit a shared file, then run
`measure-definitions lock`.

The files are YAML in a restricted style: every string double-quoted, integers and `null`
bare, no anchors, aliases or tags, an empty list written `[]`, a fixed key order.
