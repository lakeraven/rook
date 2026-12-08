# ADR 0002: One canonical FHIR model behind pluggable source adapters

**Status:** Proposed
**Date:** 2026-12-01

## Context

Rook computes CRS/GPRA measures and the National Data Warehouse (NDW) export
(#140) for sites that run RPMS and for sites that do not. Sites that do not run
RPMS sit on many EHRs and hosting arrangements, and each can reach its data a
different way:

- **Bulk FHIR.** ONC certification criterion 170.315(g)(10) requires certified
  EHRs to offer multi-patient export through the HL7 Bulk Data Access IG with
  SMART Backend Services authorization. The data covers USCDI, and the site's
  host must register and activate the client.
- **Tabular report extracts.** CSV or Excel files from the EHR's reporting
  tools, often delivered to an SFTP drop. These are available almost
  everywhere, but every site's columns differ, and the files change when a
  report is edited or the reporting platform moves.
- **Other routes.** Direct reporting-database SQL (self-hosted sites only),
  HL7 v2 interface feeds, and third-party aggregators or exchanges.

GPRA and the NDW also need data that USCDI does not carry:

- IHS beneficiary classification
- IHS eligibility
- community of residence
- billed CPT/HCPCS codes by visit

Tribal affiliation is in USCDI v3, but EHRs may not populate it.

`Rook::Ingest` already accepts FHIR R4 resources as NDJSON on two channels:

- `primary_fhir`, for the EHR's own export.
- `supplemental`, for extra-FHIR attributes normalized into FHIR shapes.

It stamps each resource with its source (#72) and refuses loads that would
double-count.

## Decision

1. **The canonical model is FHIR R4 in US Core shapes plus the IHS extensions
   Rook defines.** Measure logic, the site profile (#138) and the NDW export
   (#140) read only the canonical model and never a source format.
2. **Every source is an adapter in front of `Rook::Ingest`.** An adapter owns
   two things: how the bytes arrive, and how they map to canonical resources.
   Adding a site or an EHR means adding configuration, or at most an adapter.
   It never means a change to measure logic.
3. **Every adapter declares its coverage:** which NDW and GPRA data elements
   it supplies. A measure whose inputs no loaded source supplies reports
   *could not determine*. It never reports zero, "not met", or a lower
   denominator.
4. **Default and fallback order** for a site that does not run RPMS:
   1. If the site's host already produces the NDW submission, Rook validates
      and previews it rather than producing its own.
   2. **Hybrid (default).** Bulk FHIR `$export` on the `primary_fhir` channel,
      plus the **Rook standard supplemental file** on the `supplemental`
      channel for the IHS registration fields and billing codes that FHIR
      lacks.
   3. **Standard extract layouts.** Published tabular layouts that a site or
      host produces once, so the mapping is shared rather than per-site.
   4. **Site report extracts.** The site's existing reports, loaded through
      declared, versioned mappings (#155).
   5. **Niche adapters** (direct SQL, aggregators, interface feeds) only when
      nothing above is available.
5. **Sources can mix by data domain.** For example, a site can send labs
   through FHIR and registration through a file, and move up the order over
   time with no change to results logic.

## Consequences

- One NDW export and one GPRA engine serve every site, and onboarding cost
  falls as a site moves up the order.
- Rook needs a SMART Backend Services Bulk FHIR client (#64), a published
  supplemental-file contract, and per-source coverage reporting.
- Joining two channels for one patient needs a patient-identity rule that
  fails closed on disagreement.
- A third-party aggregator is never the core path. Where one is used, it is
  one adapter among several, so no vendor is coupled into measure logic.
- Platform changes on the EHR side, such as a reporting database migration,
  are absorbed by versioned adapters and mappings. They are not absorbed by
  measure code.
