# Source: CRS 2026 (v26.0) National GPRA/GPRAMA Report definitions

The published PDF is not committed: binary files stay out of this repository. This note pins
the PDF by hash, and a plain-text rendering of it is committed beside this note so evidence
extracts can be built and reviewed as text. Rook's own machine-readable measure definitions
are meant to replace both.

## The published PDF (not committed)

| Field | Value |
|---|---|
| Title | IHS Clinical Reporting System (BGP), National GPRA/GPRAMA Report, Performance Measure List and Definitions, Version 26.0, March 2026 |
| Publisher | Indian Health Service, Office of Information Technology (public U.S. government document) |
| URL | https://www.ihs.gov/sites/crs/themes/responsive2017/display_objects/documents/crsv26/GPRAMeasuresV260.pdf |
| Retrieved | 2026-12-11 |
| Pages | 100 |
| Bytes | 709433 |
| sha256 | `3f30ad4409e88c352be53e79082e77cc225f5462a09eaf5aa4441ca84586a4a4` |

A fetched copy is valid only if its sha256 matches. A copy that does not match is not this
version: stop rather than use it.

## The committed text rendering

| Field | Value |
|---|---|
| File | `GPRAMeasuresV260.txt` |
| pdftotext | poppler 24.02.0 |
| Command | `pdftotext -layout GPRAMeasuresV260.pdf -` |
| Omission step | `rake evidence:render_v26 PDF=GPRAMeasuresV260.pdf` (`test/support/contact_omission.rb`) replaces exactly the lines listed in `docs/measures/evidence/contact_omissions.json` (line number in the raw rendering and sha256 of its text) with the marker `[owner and contact omitted]`, one marker per line, so line and page structure are unchanged; it refuses on any hash mismatch or change to an unlisted line |
| Pages | 100, separated by form feeds |
| sha256 | `eb9e00ad82a4847bcbefdb92e46e53f6f36f27fc31bce33c21ce052bf1fdc909` |

Names, e-mail addresses and phone numbers of measure owners and contacts are omitted because this repository holds no real people's names or identifiers, even when the source document is public. Omission replaces exactly the lines listed in `docs/measures/evidence/contact_omissions.json` (line number in the raw rendering and sha256 of its text) and refuses on any hash mismatch or change to an unlisted line. The sha256 in the table is that of the committed (omitted) file, not of the raw pdftotext output.

Evidence extracts for CRS 26.0 cite the PDF's sha256 and the page number. Regenerate the
rendering only from a PDF whose sha256 matches the value in "The published PDF" table above.
