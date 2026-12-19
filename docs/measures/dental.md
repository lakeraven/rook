# Dental: Access, Sealants, Topical Fluoride (CRS 26.0; §2.2.1–2.2.3)

Clause ids (CRS 26.0):

- §1.2.3.1: `populations#criterion-1.2.3.1-1`, `populations#criterion-1.2.3.1-2`, `populations#criterion-1.2.3.1-3`, `populations#criterion-1.2.3.1-4`
- §1.2.1: `populations#criterion-1.2.1-2`
- §2.2.1.3: `access-to-dental-services#denominator-1`
- §2.2.1.4: `access-to-dental-services#numerator-1`
- §2.2.1.5: `access-to-dental-services#definition-documented-dental-visit`
- §2.2.2.3: `dental-sealants#denominator-1`
- §2.2.2.4: `dental-sealants#numerator-1`
- §2.2.2.5: `dental-sealants#definition-intact-dental-sealant`
- §2.2.3.3: `topical-fluoride#denominator-1`
- §2.2.3.4: `topical-fluoride#numerator-1`
- §2.2.3.5: `topical-fluoride#definition-topical-fluoride-application`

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
  (→ #83–#85). The code lists are the §2.2 text; the twin's taxonomies (`^ATXAX`, read-only) match
  four of the five exactly and differ for `[BGP TOPICAL FLUORIDE ADA CODES]` (Divergence flags; open question 1).

## CRS 26.0 delta

Current text: `evidence/crs-v26/spec/dental.txt`.

**Loud: the older side of this comparison is not reproducible from this tree.** The v25.0 section 2.2 text (`GPRAMeasuresV250.pdf`, the superseded source whose sha256 is pinned in `evidence/crs-v25/evidence.lock.json`) was compared by hand at extraction time. No v25 dental extract is committed, not because of its owner and contact lines (the repo can strip those with `rake evidence:omit_contacts`), but because the v25 PDF is not in this tree and could not be fetched in this environment (TLS refused). The v25 figures were compared from an earlier unmerged extraction and remain unverified here: verify them when the v25 PDF is available (open question 8).

By that hand comparison against the superseded `evidence/crs-v25/evidence.lock.json` source, the §2.2 text changes only the targets:

- Access target 27.0% → 27.8%.
- Sealants target 11.8% → 11.8% (unchanged).
- Fluoride target 27.4% → 28.4%.

Code lists, denominators and numerators read as unchanged.

Rook logic change: none relative to the superseded v25 text, because Rook had no dental logic before.

## Age

All three measures age at the **report period start**: `BGPAGEB=$$AGE^AUPNPAT(DFN,BGPBDATE)`
(`BGP0D1`), the CRS day-count age (days ÷ 365.25, truncated), i.e. `PatientRecord#crs_age_on(period.start_date)`.
§1.2.1 (`evidence/crs-v26/spec/populations.txt`) agrees: except as noted, age is as of the beginning
of the Report Period. A patient who is 15 at the period start and 16 at its end is in the 2–15 and 1–15
strata.

BGP0D1 also reads `I 'BGPACTUP,'$G(BGPXPXPX),'$G(BGPIISO) Q`: it skips non-User-Population patients only while
`BGPXPXPX` and `BGPIISO` are unset (open question 5). Rook applies the User Population gate to all three
denominators, as §2.2.1.3, §2.2.2.3 and §2.2.3.3 state; I10's missing `BGPACTUP` test (`BGP0D3`) is not encoded.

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
- Status gate (refusals and errors are not evidence; §2.2.1.4, §2.2.2.4 and §2.2.3.4 note the numerators do not
  include refusals): a Procedure counts only with `status` `completed`; a PCC exam 30 Observation only with status
  `final`, `amended` or `corrected`; a POV Condition is not evidence when `verificationStatus` is `entered-in-error`
  or `refuted`. Records failing the gate are not counted as undetermined either. Codes and systems must be Strings.
  One exception to "not undetermined": a V DENTAL or CPT Procedure, or a PCC exam 30 Observation, whose `status` is
  `unknown`, absent (no key, or not a String), or not an exact match for a value in its FHIR R4 status value set (a
  different case, a near miss or an empty String; no normalisation) is still never evidence, but each measure that would accept the record
  by code gets "cannot determine" in its care gap, naming the status. Known non-evidence statuses (Procedure
  `not-done`, `entered-in-error`, `preparation`, `in-progress`, `on-hold`, `stopped`; Observation `entered-in-error`,
  `preliminary`, `registered`, `cancelled`) keep the absence text. The date of a status-unknown record is not read, and
  the undated count (`undetermined_dental_records`) is unchanged.
- Encounter rule for the DVADA arm (`DENTSRVD^BGP0D211` links the V DENTAL entry to its visit): the reference must
  name an Encounter (`Encounter/<id>`, a URL ending so, or with one trailing `/_history/<v>`), resolving to this
  patient's Encounter of an AMB, SS, OBSENC, IMP or VR class whose `period.start` date equals the Procedure's date.
- Undated dental records are counted (`NationalGpraReport#undetermined_dental_records`) and never satisfy a
  numerator: an undated record is neither absent nor evidence.
- V DENTAL `1354` and D1201–D1205 do not count toward fluoride (see Topical Fluoride).
- Dental measures are not in `results`, `memberships` or the renderers; they are computed through `dental_results`
  and the label lookup only. The parity harness records them (first slice of #150): the CRS golden master and the
  parity table carry Dental Access, Dental Sealants and Topical Fluoride for the shipped population's dental patients
  (RP022-RP025).

## Engine gaps (loud)

- Per-measure care-gap reason: "cannot determine" is said only from records that measure could accept. Access: an
  undated V DENTAL 0000/0190 or any undated V DENTAL code DVADA accepts (an RPMS V DENTAL entry is dated by its
  visit), an undated dental-visit CPT, exam 30 or dental-visit POV, or an in-period V DENTAL code accepted by DVADA
  whose visit link fails; an undated record still never counts. Sealants: an undated sealant V DENTAL or CPT, or V
  DENTAL 0007. Fluoride: an undated fluoride V DENTAL or CPT, or a Z29.3 POV. Otherwise the absence text is kept,
  including for a V DENTAL code no measure accepts (for example 0472). `undetermined_dental_records` keeps its wider
  definition. A status-unknown record (Procedure or exam 30 Observation with status `unknown`, no status or a status outside its FHIR R4 value set) that the
  measure would accept by code also gives "cannot determine" (naming the status); precedence is undated, then
  status-unknown, then unlinked. Known non-evidence statuses keep the absence text.
- A POV is rejected when any `verificationStatus` coding is `entered-in-error` or `refuted`.
- `CPT^BGP0DU` (Access arm 3) and `SEAL`/`SEALR^BGP0D3A` read only V CPT (`^AUPNVCPT`); only `TF` also reads V
  TRANSACTION (`^AUPNVTC`). The FHIR contract maps "V CPT / transactions" to one CPT Procedure, so Rook cannot tell
  them apart and counts a transaction-code D0120 or D1351 that CRS would not. Loud contract gap for #150.
- Care-gap reason: a patient outside a numerator who has an undated dental record that measure could accept (the
  per-measure rule in the first bullet; `undetermined_dental_records` counts the wider set) gets a reason saying a
  dental record has no date and the measurement cannot be determined, not the absence text. Absence text is kept
  when there is no such record.
- Dental POVs are dated by `recordedDate` only (an onset date is not the visit date). A dental POV without a usable
  `recordedDate` is counted undetermined and is not evidence. Problem-list entries are not POVs.
- The DVADA arm's linked Encounter must have status `finished`: R5 `completed` is not in this contract (fail closed).
- The undetermined count reads a record's date only after it is known to be dental, so a non-dental record with a
  malformed date is never read; a malformed date on a dental record still raises.
- Only `code.coding[0]` is read for Procedures and exam Observations: a dental coding at a later index is neither
  evidence nor counted. A POV is matched on any of its codings.
- A record Rook rejects on form (a V DENTAL code stricter than M's `+A`, such as `0120A`; a dental coding at a later
  index of a Procedure or exam) keeps the absence text in the care gap, not "cannot determine": the text means "no
  record Rook accepts". Loud, for #150.
- A dental record whose subject resolves to no Patient is not counted.
- An absolute Encounter URL on another server resolves by id only.
- The same-date check compares calendar dates as written; different UTC offsets can miss a visit (fails closed).
- DVADA code parsing is stricter than M's `+A` (for example `0120A` is rejected; fails closed).
- Not implemented, out of scope for #121: the count-only numerators, the age-group breakdowns, and the Access
  dental-exam, treatment-completed and pregnancy sub-numerators.
- Chart-review and telephone service categories (above).
- Refusals are not read: no refusal is evidence.
- Twin-verified only in part: the dental measures are computed from the §2.2 text and the 26.0 M read. The golden
  master records all three measures with patient-level membership for the shipped population (Access has 21
  denominator patients), seeded with one V DENTAL ADA 0180 and one V EXAM 30, so the Access numerator holds RP022 and
  RP023. No sealant or topical fluoride numerator fact is seeded (the twin's ADA and CPT files lack those codes), so
  both CRS numerators are empty. The parity table therefore reads Dental Sealants and Topical Fluoride as "not yet
  shown to match CRS", whatever Rook computes; their numerator logic is still unverified against the twin.

## Open questions (twin parity, #150)

1. Taxonomy comparison on the twin (openrpms `bcer-9.0-20261203-78e84d9-ydb`, `^ATXAX` read-only):
   `[BGP CPT TOPICAL FLUORIDE]` (IEN 689): 0792T, 99188, D1201, D1203–D1206, D1208, D5986;
   `[BGP DENTAL VISIT CPT CODES]` (IEN 1878): D0110–D0390, D0415–D9952, D9970–D9974, D9995–D9996, D9999;
   `[BGP DENTAL VISIT DXS]` (IEN 1879): Z01.20–Z01.21, Z13.84, Z29.3;
   `[BGP TOPICAL FLUORIDE DXS]` (IEN 1467): Z29.3. These four match Rook's lists exactly.
   `[BGP TOPICAL FLUORIDE ADA CODES]` (IEN 1514) holds two ADA pointers, 50 and 18, which on the twin resolve to ADA
   7980 and 9996. Read from the twin (`^AUTTADA` read-only, 2026-12-16):
   - The twin's ADA file has 323 entries; CDT codes are stored as four digits without the `D` prefix (the only
     `D`-initial entries are ten local mnemonics, none a CDT code). It is a partial file: it lacks, for example,
     0000, 0190, 0120 and 1351.
   - None of Rook's eleven §2.2.3.5 fluoride codes (1201, 1203, 1204, 1205, 1206, 1208, 5986, D1206, D1208, D1354,
     D5986) exists in it. IEN 30 is `1354` (CDT D1354 without its prefix), and it is not in the taxonomy.
   - Consequence for #150: if production RPMS also stores CDT codes without the prefix, Rook's D-prefixed V DENTAL
     entries (D1206, D1208, D1354, D5986, and the sealant D1351–D1353) never match stored data. V DENTAL `1354`
     does not count toward fluoride in Rook; in the twin's M the taxonomy never matches it and the hard-coded arm
     matches entry number 30, not the code. (Rook does count V DENTAL 1354 for Access, DVADA 999–9974.) Rook keeps
     the published list; decide in #150.
   Rook keeps the §2.2.3.5 list (the published definition; the twin's pointer set looks like install-time pointers
   that do not match this ADA file). **Loud divergence:** on the twin CRS would count V DENTAL 9996 and 7980
   (taxonomy) and any V DENTAL entry whose own entry number is 30, whatever its code (hard-coded arm, see question 2),
   as fluoride, and never code 1206 or D1206. Verify for #150.
2. Whether the `TF^BGP0D3A` hard-coded arm ever matches on real data (the `VAL^XBDIQ1` lookup by V DENTAL entry
   number). Answered for the twin: yes. `BGP0D3A.m` line 24 is `S B=$$VAL^XBDIQ1(9999999.31,Y,.01)`, with Y the V DENTAL
   (9000010.05) entry number, compared on line 25 with "D1201","D1203","D1204","D1205","D1206","D1208","1354","D5986".
   The twin's ADA entry 30 is `1354`, so CRS counts as topical fluoride any V DENTAL entry whose own entry number is
   30, whatever its code; no other hard-coded value exists in the twin's ADA file, so no other entry number fires. The
   twin has no V DENTAL entries today (`^AUPNVDEN` empty), so the 30th entry seeded for #150 will trip it. Rook cannot
   see V DENTAL entry numbers and never reproduces this (fails closed): a loud divergence for #150. Still open for
   production data. (The only `D`-initial ADA entries on the twin are ten local mnemonics: DC/F, DCMS, DEEP15, DEEPA15,
   DEIMP, DEOSIMP, DP/S, DPTR, DUMN, DUMX.)
2a. `docs/measures/fhir-mapping.md`'s dental row and `features/parity/VOCABULARY.md` give `0000`, `D1351`, `1206`,
   `D1206` as V DENTAL codes "as RPMS stores it", while the twin stores CDT codes without `D` and lacks 0000, 0190 and
   1351. Scenarios DN-SEAL15 (D1351), DN-UNDATED (D1206) and those using 0000 cannot be seeded on the twin as written.
   Decide the stored form in #150.
3. How chart-review (C) and telephone (T) visits should be carried in the Encounter contract.
4. Answered: the taxonomy's "B" index holds ADA pointers, so `TF`'s `$D(^ATXAX(Z,21,"B",A))` with A the pointer is
   the right test; there is no overcount concern from that.
5. `BGP0D1` line 53 skips non-User-Population patients only when `BGPXPXPX` and `BGPIISO` are unset; where the
   national run sets them is not shown.
6. Closed: `DATE^BGP0UTL` returns MM/DD/YY (`BGP0UTL.m` lines 30–32), which FileMan reads as the intended date, so the
   `SEALDEV` window edge matches 1,096 days.
7. VR is accepted as a non-telephone class on the DVADA arm; a source that maps telephone contacts to VR would let
   through visits M excludes.
8. The superseded v25 figures in the CRS 26.0 delta (`evidence/crs-v25/evidence.lock.json`) came from an earlier unmerged extraction.
   Verify them when the PDF is available.
