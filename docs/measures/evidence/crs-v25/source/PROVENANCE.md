# Source: CRS 2025 (v25.0) National GPRA/GPRAMA Report definitions

The published PDF is not committed: binary files stay out of this repository. This note pins
the PDF by hash. A plain-text rendering of it is not committed yet (see below).

## The published PDF (not committed)

| Field | Value |
|---|---|
| Title | CRS 2025 (v25.0) National GPRA/GPRAMA Report — Performance Measure List and Definitions (IHS, November 2024) |
| Publisher | Indian Health Service, Office of Information Technology (public U.S. government document) |
| File | `GPRAMeasuresV250.pdf` |
| URL | pending |
| Pages | pending |
| sha256 | `0026f6e99a1872f7f5e28c7b356ca69a1ab6252c328555537df50302feeca429` |

The sha256 is the one `docs/measures/evidence/crs-v25/evidence.lock.json` records. The URL and
the page count are pending: they are filled in by a person holding a copy whose sha256 matches,
who reads them off that copy. The factory does not fetch from ihs.gov and invents nothing.

A copy is valid only if its sha256 matches. A copy that does not match is not this version:
stop rather than use it.

## The committed text rendering

| Field | Value |
|---|---|
| File | `GPRAMeasuresV250.txt` (not committed yet) |

The rendering is not committed yet. It is to be made the same way as the v26 one: `pdftotext
-layout` with the same poppler version, one form feed per page, with the owner and contact
lines omitted as in rook#245. Its sha256 is then added to the table above as a
`| sha256 | ... |` row. Until then this note records no rendering sha256, and the extractor
refuses release 25.0.
