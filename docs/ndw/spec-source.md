# NDW export specification: source

Status: **not pinned.** The published specification could not be read from the
build environment, so this file records no title, version, date, field or
format. Nothing below may be cited as a specification reference by the NDW
export (#140).

This is the spike for #176 (part of #140). It does **not** find that IHS has
stopped publishing a specification; it finds only that the published documents
were not reachable here. The "no current specification is published" case in
#176 has not been established either way.

## What was tried (2026-12-10)

| Target | Result |
| --- | --- |
| `https://www.ihs.gov/ndw/` and `https://www.ihs.gov/` | TLS verification fails: the server sends only its leaf certificate (subject `CN = ihs.gov`, issuer `CN = HydrantID Server CA O1, O = IdenTrust`), and the issuing intermediate is not in the environment's trust store. Error: `unable to verify the first certificate`. TLS verification was not disabled. |
| Intermediate certificate via the leaf's AIA URL, `http://validation.identrust.com/certs/hydrantidcaO1.p7c` | Not fetched: the environment's proxy accepts HTTPS tunnels only, and `validation.identrust.com:443` is not on the network allowlist. |
| `https://ihs.gov/`, `https://www.hhs.gov/`, `https://web.archive.org/` | Not on the network allowlist (proxy refused the connection). |

Earlier work (#212) hit the same `www.ihs.gov` certificate failure.

## What is therefore unknown

All of what #176 asks for:

- The document titles, versions, publication dates and URLs of the current NDW
  export specification for registration and visit data from non-RPMS sites.
- The file formats NDW accepts (HL7, delimited, or both, and which versions).
- The required fields for registration records and for visit records, and
  their formats.
- The submission route and frequency.

## Unverified claims already in the tracker

These are recorded so they get checked, not used:

- #140 says IHS GPRA 101 material describes HL7 or delimited files, with monthly
  submission recommended. No source document, version or date is cited, and it
  was not verified here.

## Open questions

Every field question is open until a source is pinned. Beyond that:

1. Which document is authoritative for non-RPMS sites, and does IHS publish it
   openly or distribute it only to enrolled submitters?
2. Do registration and visit records use one specification or separate ones?
3. Is there a published validation tool or test submission path a synthetic
   export can be checked against (#140's "validates against the published
   specification")?

## Who has to supply it

One of:

- **A person on the Rook team** places the official document(s) in
  `docs/ndw/source/` with a provenance note naming each download URL and
  retrieval date, as #212 asks for the CRS v26 definitions.
- **The environment owner** makes `www.ihs.gov` verifiable from the build
  environment (allow `validation.identrust.com` so the intermediate can be
  fetched, or add the HydrantID Server CA O1 intermediate to the trust store),
  after which this spike can be re-run.
- **IHS (the National Data Warehouse program)**, if the specification turns out
  to be distributed only to enrolled sites rather than published.

Until one of these happens, the NDW build slices of #140 should not start.
