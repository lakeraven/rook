# ADR 0004: Published measure definitions are versioned, structured data, starting with CRS

**Status:** Proposed
**Date:** 2026-12-11

## Context

IHS publishes the CRS National GPRA/GPRAMA Report "Performance Measure List and
Definitions" once a year as a PDF. Rook pins each release by sha256 and cites
it from hand-cut text extracts, dossiers and code comments
(`§2.1.2.4 numerator 2`).

That chain works for the three or four measure areas built so far. It does not
scale to the rest of the national list (#139) or to the yearly release:

- A citation like `§2.1.2.4 numerator 2` is free text. Nothing checks that the
  clause exists in the current release, or that its wording has not changed
  since the code was written.
- The v25-to-v26 delta (#214) has to be found by reading two PDFs side by side.
  The next release repeats that work for every measure Rook implements.
- ADR 0001 names the ability to re-verify against every new CRS release as the
  durable advantage. Re-verification starts with knowing exactly what changed.

The PDF is far more regular than its prose suggests. Version 26.0 has 26
measure topics. Every topic has the same numbered subsections: Owner and
Contact, National Reporting, Denominators, Numerators, Definition(s),
GPRA target (absent on two topics) and Patient Lists. Denominators and
numerators are numbered lists with a GPRA, GPRAMA, `+` or `§` marker.
Definitions name their code lists as bracketed taxonomies
(`[SURVEILLANCE DIABETES]`); v26 references 141 distinct taxonomy names.

Options considered for the machine-readable form:

1. **CQL libraries** (one per measure, eCQM style). CQL is the format of
   record for eCQMs and is where computable measures end up (#1, #2). But CQL
   is logic, not a transcription: writing it is the encoding work itself, it
   needs an engine Rook has deliberately deferred (#1, #59), and it cannot be
   diffed against the PDF clause by clause.
2. **FHIR Measure resources.** Good for identity, versioning, scoring and the
   population structure, and the natural canonical for the MeasureReport Rook
   already emits (#92). But Measure holds logic only by reference
   (`criteria.expression` into a Library), so on its own it carries the
   clause text in `description` fields and nothing more. Its JSON is poor for
   review and diffs.
3. **Structured data transcribed from the PDF**, one file per topic per
   release, every clause carrying its section, list position and page.
4. Keep hand-cut text extracts only.

For option 3 the serialization was weighed separately:

- **JSON** is what tools consume and what a published dataset should offer,
  but long verbatim clause text in JSON strings is hard to review and diff.
- **YAML** reads and diffs well and takes block text cleanly. Its known
  traps (unquoted `26.0` becoming a number, `no` becoming false, anchors)
  are closed by a strict schema and by the extractor always quoting strings.
- **FHIR Measure JSON** is a published standard but has nowhere structured
  to put a clause's page, marker, taxonomies or codes.

The definitions are also meant to be published openly, so the choice has to
serve outside readers as well as Rook.

## Decision

**Program-neutral.** CRS is the first *program*, not the only one. A program
is an issuer's published measure set with its own release cycle: IHS CRS,
HRSA UDS, NCQA HEDIS, CMS eCQMs, or another government's indicator set. The
schema, folder layout, clause ids and tools name the program and never assume
CRS. Everything below that says CRS applies to every program.

**Definitions are separate from logic.** A definition file records what the
issuer published: quoted text, markers, code lists, targets. How a clause is
computed lives elsewhere, in a *binding* for one data model, which cites the
clause ids it implements. Rook's Ruby measures over FHIR-shaped records are
one binding. CQL over FHIR, SQL-on-FHIR views and openEHR AQL over a roost
store are others. One definition can have several bindings, so supporting a
new data model or a new country's records never means re-transcribing the
definitions.

Adopt option 3 as the source of truth for **what CRS says**, and generate
option 2 from it. CQL stays the target for **how Rook computes**, later.

The structured definitions **replace** the PDF in the repository. No PDF, or
other binary source document, is committed. A release's source is recorded as
text only: publisher URL, title, page count and sha256, in a provenance file
beside that release's definitions. Every clause traces to the PDF by that URL,
hash and page.

1. **One YAML file per measure topic per CRS release**, at
   `definitions/<program>/<release>/<topic-slug>.yaml`
   (for example `ihs-crs/26.0/diabetes-glycemic-control.yaml`). A release is a
   directory, so two releases diff with ordinary tools and the release a file
   belongs to is never ambiguous. YAML is the reviewed form in the
   repository; the extractor writes it in a restricted style (every string
   quoted, no anchors or tags, fixed key order).
2. **A JSON Schema is the contract, and JSON is the published form.**
   `definitions/schema/` holds a versioned JSON Schema (draft 2020-12) with a
   stable `$id`. CI validates every definition file against it. Each release
   also has a generated JSON export (one file per release holding every
   topic) for consumers who do not read YAML. Each file records the schema
   version it conforms to; a breaking schema change is a new schema version,
   never an edit to the old one.
3. **Extracted by a deterministic tool, never edited by hand.** The extractor
   reads a committed text rendering of the PDF (`pdftotext -layout`, one form
   feed per page, pinned tool version), pinned by its own sha256 and by the
   sha256 of the PDF it was rendered from. The rendering is text, not a
   binary, so it can be committed and reviewed. Staff names and contacts in
   it are replaced by a fixed marker in a recorded, deterministic step, so
   the committed text names no person, and extraction runs anywhere
   without network access to the issuer. Producing the rendering is the only
   step that needs the PDF, and anyone with the PDF can reproduce it and check
   both hashes. The extractor refuses a rendering whose hash does not match,
   and writes the same bytes on every run. The extracted files are pinned by checksum, so a hand edit
   fails CI the same way a changed text extract does today.
4. **Every clause is addressable and traceable.** A clause id is
   `<topic-slug>#<part>-<n>` (`diabetes-glycemic-control#numerator-2`), unique
   within a program release; the full reference is
   `<program>/<release>/<topic-slug>#<part>-<n>`. Each clause records its section number, page, its
   reporting marker (GPRA, GPRAMA, `+`, `§` or none), its verbatim text, and
   the bracketed taxonomy names and literal codes it mentions.
5. **The file transcribes; it does not interpret.** No field says what a
   clause means in code. Interpretation stays in dossiers, parity features and
   `lib/rook/crs/`, which cite clause ids. Where the M source disagrees with the
   prose, the dossier still records it (the M-wins rule in
   `docs/measures/README.md` is unchanged).
6. **People are not transcribed.** Owner and Contact keeps the program name
   only; staff names are left out.
7. **A release-to-release diff is a generated artifact.** A diff tool compares
   two releases clause by clause and writes the result into the repo:
   clauses added, removed, renumbered, reworded, codes and taxonomy names
   gained or lost, target changes. A clause it cannot match is reported as
   unmatched, never dropped.
8. **Code cites clauses, and a lint keeps the citations honest.** A measure
   class declares the clause ids it implements and the release it was verified
   against. The lint fails when a cited clause does not exist in that release,
   and flags an implementation whose clauses changed in a newer pinned release
   it has not been re-verified against.
9. **FHIR Measure is a projection.** A generator writes one FHIR R4 Measure per
   topic per release (`version` = the CRS release, `relatedArtifact` = the
   PDF's URL and sha256, one group per numerator with the clause text as
   `description`). It gives MeasureReport a real `measure` canonical. When a
   CQL Library exists for a measure, the projection references it; until then,
   no `criteria.expression` is invented.

10. **Each program records its source as text.** A program folder holds a
    `program.yaml` (issuer, jurisdiction, release cadence, licence status of
    the source) and, per release, a `source.yaml` (document title, URL,
    sha256, pages). Where a program already publishes machine-readable
    logic (eCQMs in CQL), the definition links to that artifact by its
    identifier and version instead of transcribing it.
11. **Built to be published on its own.** `definitions/` is
    self-contained: its own README, LICENSE, schema, source records,
    per-release data, JSON exports and diffs, and nothing in it refers to a
    path outside it. Tools that build or read it live outside it. It can then
    be split into its own public repository or package without rewriting
    history or ids. Clause ids and the schema `$id` do not encode where the
    files are hosted.
12. **Data license separate from code.** The code stays Apache-2.0. The
    definition data carries its own license in `definitions/LICENSE`. The
    source PDFs are works of the US federal government and in the public
    domain in the US. The definition data is dedicated to the public domain
    under CC0 1.0, so that anyone (states, vendors, IHS itself) can reuse it
    as a reference without conditions. Each program's `program.yaml` states
    the source's own terms; a program whose source is not public domain is
    added only once its terms allow redistribution of the transcription.
13. **Publish-time metadata.** When the definitions are published, each
    release also gets schema.org `Dataset` metadata and a JSON-LD `@context`
    for the JSON export, so catalogues and linked-data tools can find and
    read it. This is an add-on to the JSON export and does not change the
    schema.

## Relation to existing work

- **UDS** is the second program. HRSA's UDS clinical quality measures are
  largely CMS eCQMs with UDS-specific changes, so UDS definitions link to
  the eCQM by identifier and version and transcribe only UDS's own text.
- **roost and aviary (openEHR)**: an AQL binding over a roost store cites the
  same clause ids as the FHIR binding (rook#69).

- **#214 (v26 evidence and delta) is unchanged and stays on the 0.1.0 path.**
  Its text extracts remain valid evidence. Once the YAML exists, extracts can be
  generated from it or retired, and later delta work uses the diff tool instead of
  reading PDFs.
- **#139 (encode every national measure), step 1** is the list of measures
  per release. The v26 YAML set is that list, with GPRA markers, so #139 can
  open its per-group issues from it.
- **#83 to #85 (taxonomies)** join on the bracketed taxonomy names the YAML
  records, giving a per-release inventory of which taxonomies each topic needs.
- **#2 and #1 (CQL)**: a future CQL `define` cites the clause id it encodes,
  the same way Ruby does today. Nothing here commits Rook to a CQL engine.
- **#137 (customer-defined measures)** is a different thing: customer measures
  are computable definitions authored as data. This ADR covers transcription
  of a published document only.

## Consequences

- Each new CRS release costs one PDF pin, one extractor run and a review of a
  generated diff, before any measure logic is touched.
- Every measure clause Rook implements is reviewable by a GPRA coordinator in
  plain text, next to the page it came from, without reading Ruby or M.
- Others can validate their own CRS implementations against the published
  definitions and schema, which is the standard-setting position ADR 0001
  argues for.
- The extractor depends on the PDF's layout. A release that changes layout
  fails extraction loudly; it does not produce a partial file. Fixing the
  extractor for that release is the cost.
- Older releases (v25 and earlier) need only their URL and sha256 recorded
  before they can be extracted and diffed.
- If IHS moves or withdraws a PDF, the URL breaks but the hash still identifies
  the document. Anyone holding a copy can prove it is the one extracted, and
  the definitions in the repository remain the readable record of what it
  said.
- The extractor's text tool and version are pinned, since a different
  `pdftotext` can change bytes.
