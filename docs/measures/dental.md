# Dental: Access, Sealants, Topical Fluoride (CRS 26.0; §2.2.1–2.2.3)

- Spec: `evidence/crs-v26/spec/dental.txt` (§2.2.1 Access to Dental Services, §2.2.2 Dental Sealants,
  §2.2.3 Topical Fluoride)
- Age rule: `evidence/crs-v26/spec/populations.txt` (§1.2.1)
- M: the CRS 26.0 routines read from the CRS twin (`;;26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18`,
  openrpms image `bcer-9.0-20261203-78e84d9-ydb`). The twin's routines are not committed, so these
  checksums are recorded here, not locked: sha256 of each routine file as read.

  | Routine | sha256 |
  |---|---|
  | `BGP0D1.m` | `63c2467326268c404242f98dccb44d603733b420352b57bb7536c8742e08fc59` |
  | `BGP0D21.m` | `7b7624f7d1521dc4632062859c1e614f4dbeeba39c528480f46153bacb4bb86e` |
  | `BGP0D211.m` | `344a354c579de46fe72f40421368827097f0cafb432ee5b122e8bcbfd3b5ad06` |
  | `BGP0D3.m` | `169392744280fca451ffff95c16f59f954d8afc3387143aafda490ad47953c68` |
  | `BGP0D3A.m` | `288066254ff727d176de3b1a100b2ef4715d2efe321696d3b2e48d66e0f3ed98` |
  | `BGP0DU.m` | `a838b97e8908e4347411193c35603bf37f06d615c5457cfe0f8126769b6a4bbb` |

  `CPT^BGPXDU` (`BGPXDU.m`) is the superseded earlier form of `CPT^BGP0DU`; it is pinned in `evidence/crs-v25/evidence.lock.json` (superseded by CRS 26.0).
- Taxonomies: `[BGP DENTAL VISIT CPT CODES]`, `[BGP DENTAL VISIT DXS]`,
  `[BGP TOPICAL FLUORIDE ADA CODES]`, `[BGP CPT TOPICAL FLUORIDE]`, `[BGP TOPICAL FLUORIDE DXS]`
  (→ #83–#85). The twin build holds no entries for these taxonomies, so the code lists come from the
  §2.2 text (open question 1).

## CRS 26.0 delta

Compared with the superseded v25.0 text. Current text: `evidence/crs-v26/spec/dental.txt`.

The §2.2 text changes only the targets:

- Access target 27.0% → 27.8%.
- Sealants target 11.8% → 11.8% (unchanged).
- Fluoride target 27.4% → 28.4%.

Code lists, denominators and numerators are unchanged.

Rook logic change: none relative to v25, because Rook had no dental logic before.

## Age

All three measures age at the **report period start**: `BGPAGEB=$$AGE^AUPNPAT(DFN,BGPBDATE)`
(`BGP0D1`), the CRS day-count age (days ÷ 365.25, truncated), i.e. `PatientRecord#crs_age_on(period.start_date)`.
§1.2.1 (`evidence/crs-v26/spec/populations.txt`) agrees: except as noted, age is as of the beginning
of the Report Period. A patient who is 15 at the period start and 16 at its end is in the 2–15 and 1–15
strata.

BGP0D1 also reads `I 'BGPACTUP,'$G(BGPXPXPX),'$G(BGPIISO) Q`: the national run evaluates only User
Population patients, so I10's missing `BGPACTUP` test (`BGP0D3`) does not widen the sealant denominator.

## Access to Dental Services (§2.2.1)

- Denominator: User Population, no age limit (`I9^BGP0D21`: `I '$G(BGPACTUP) S BGPSTOP=1 Q`).
- Numerator (`I9^BGP0D21` → `$$DENTSRVD^BGP0D211`), any dated within the Report Period, inclusive.
  `DENTSRVD` arms in order:
  1. V DENTAL (RPMS Dental/ADA) code `0000` (LAST ADA 0000);
  2. V DENTAL `0190` (LAST ADA 0190);
  3. CPT in `[BGP DENTAL VISIT CPT CODES]` via `CPT^BGP0DU` (no service-category exclusion):
     D0110–D0390, D0415–D9952, D9970–D9974, D9995, D9996, D9999, CPT coding system only
     (`CPT^BGPXDU` is the superseded earlier form);
  4. PCC exam code 30 (LAST EXAM 30);
  5. POV ICD-10 Z01.20, Z01.21, Z13.84, Z29.3 (`LASTDX^BGP0UTL1`, `[BGP DENTAL VISIT DXS]`);
  6. any other V DENTAL code accepted by `DVADA^BGP0D211` (ALL ADA), skipping chart-review (C) and
     telephone (T) visits. DVADA ranges, M wins (they match the prose list): numeric 110–390, 415–471,
     601–603, 999–9974, 9995, 9996, 9999 (so `0110` counts; `0472` and `0007` do not); D-codes
     D0120–D0389, D0415–D0470, D0701–D0804, D0999–D9974, D9995, D9996, D9999.
- Refusals: not counted (no refusal is evidence); the spec notes the numerator excludes refusals.

## Dental Sealants (§2.2.2)

- Denominator: User Population, CRS age 2–15 (`I10^BGP0D3`: `BGPD7` is `BGPAGEB>1,BGPAGEB<16`).
- Numerator (`I10`/`I101^BGP0D3`: `BGPN7` from the `SEAL`+`SEALR` count, else
  `SEALDEV^BGP0D3A(DFN,$$FMADD^XLFDT(BGPEDATE,-1096),BGPEDATE)`), any of:
  - V DENTAL 1351, 1352, 1353, D1351, D1352, D1353 in the period (`SEAL`/`SEALR^BGP0D3A`: ADA 1351/1352/D1351/D1352
    and 1353/D1353);
  - CPT D1351, D1352, D1353 in the period (`SEAL`/`SEALR^BGP0D3A`: CPT only on a visit with no ADA sealant, a
    count-only effect; either qualifies for the rate);
  - IHS Dental Tracking `0007` within the 1,096 days ending at the period end, inclusive. For the 2025 period the
    window starts 2022-12-31. The prose says "past three years"; **M wins** (1,096 days).

## Topical Fluoride (§2.2.3)

- Denominator: User Population, CRS age 1–15 (`I11^BGP0D3`: `BGPACTUP` gate; `BGPD2` is `BGPAGEB>0,BGPAGEB<16`).
- Numerator: `BGPN3` is the `TF^BGP0D3A` count > 0. `TF` reads, per visit in the Report Period, in order:
  - V DENTAL ADA in `[BGP TOPICAL FLUORIDE ADA CODES]`: 1201, 1203, 1204, 1205, 1206, 1208, 5986, D1206, D1208,
    D1354, D5986;
  - CPT (V CPT and V TRANSACTION) in `[BGP CPT TOPICAL FLUORIDE]`: D1201, D1203, D1204, D1205, D1206, D1208,
    D5986, 99188, 0792T;
  - POV `[BGP TOPICAL FLUORIDE DXS]`: ICD-10 Z29.3.
- `TF^BGP0D3A` also hard-codes D1201, D1203, D1204, D1205, D1206, D1208, 1354, D5986 and reads them with
  `$$VAL^XBDIQ1(9999999.31,Y,.01)`, where Y is the V DENTAL entry number and not the ADA pointer, so which ADA code
  that compares is unrelated to the patient's code. Rook does not encode that arm (fail closed): V DENTAL `1354`
  and V DENTAL D1201–D1205 do not count; CPT D1201–D1205 still do.

## Divergence flags

- Chart review and telephone visits are not representable in the Encounter contract, so the DVADA arm
  (`DENTSRVD^BGP0D211` arm 6) counts a code only when the Procedure's `encounter` reference resolves to an
  Encounter of this patient whose class is AMB, SS, OBSENC, IMP or VR (fail closed: no reference, an
  unresolvable reference or another class does not count). Arms 1–5 need no encounter.
- Undated dental records are counted (`NationalGpraReport#undetermined_dental_records`) and never satisfy a
  numerator: an undated record is neither absent nor evidence.
- V DENTAL `1354` and D1201–D1205 do not count toward fluoride (see Topical Fluoride).
- Dental measures are not in `results`, `memberships`, the renderers or the golden master until twin parity
  (#150); they are computed through `dental_results` and the label lookup only.

## Engine gaps (loud)

- Not implemented, out of scope for #121: the count-only numerators, the age-group breakdowns, and the Access
  dental-exam, treatment-completed and pregnancy sub-numerators.
- Chart-review and telephone service categories (above).
- Refusals are not read: no refusal is evidence.
- Not twin-verified: the dental measures are computed from the §2.2 text and the 26.0 M read, but no golden master
  has been recorded for them.

## Open questions (twin parity, #150)

1. The twin build holds no entries for the dental taxonomies (`[BGP DENTAL VISIT CPT CODES]`,
   `[BGP DENTAL VISIT DXS]`, `[BGP TOPICAL FLUORIDE ADA CODES]`, `[BGP CPT TOPICAL FLUORIDE]`,
   `[BGP TOPICAL FLUORIDE DXS]`), so the code lists come from the §2.2 text; confirm against a twin that carries them.
2. Whether the `TF^BGP0D3A` hard-coded arm ever matches on real data (the `VAL^XBDIQ1` lookup by V DENTAL entry number).
3. How chart-review (C) and telephone (T) visits should be carried in the Encounter contract.
