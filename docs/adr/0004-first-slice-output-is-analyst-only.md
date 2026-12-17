# ADR 0004: The first slice's output is for the analyst only

**Status:** Proposed
**Date:** 2026-12-16
**Narrows:** ADR 0003, items 4 and 5
**Depends on:** ADR 0005, which says where the tables live and how that
place is protected

## Context

ADR 0003 puts the runner on the analyst's workstation and has the BI tool read
its tables (item 4). It does not say who else may read those tables.

The first site's analyst does three things each week. They pull the encounter
and appointment extracts, count completed visits, no-shows and work RVUs for
each provider and week, and reconcile those counts against the numbers the
site already publishes. Each step needs exact numbers, per provider and per
week, on both sides.

The first runner slice hid counts from 1 to 10 cell by cell in the tables the
BI tool reads, and kept the exact values in analyst-only tables. Two
independent reviews found nine ways to recover the hidden cells from what was
left visible. They included:

- totals minus the visible cells;
- a Match/Differs column next to one of its operands;
- the same records summed at two grains;
- file row counts;
- the BI folder connector reading the analyst subfolder;
- stale tables and default privileges in the database.

Each fix opened a new overlap. On synthetic data shaped like the site's, the
masking also hid 103 of 112 weekly no-show cells from the analyst.

Masking protects the data from a second reader. In this slice there is none:
the analyst is the only reader, and they already hold the patient-level
extracts. Exact counts tell them nothing they cannot already see.

That premise was confirmed for the first site on 2026-12-16. It must be
confirmed again with each site before go-live, because ADR 0003 describes
analysts who publish from the desktop.

## Basis

- The analyst is a workforce member of the covered entity, using the data for
  health care operations.
- Before go-live, the covered entity documents that this role's stated use
  and access satisfy its role-based minimum necessary policy. The analyst's
  existing access to the patient-level extracts supports that determination
  but is not the determination.
- Nothing leaves the site, including the run log and `file_status` in a
  support request.

The tables are kept where only the analyst's own tools reach them (ADR 0005),
not beside the extracts on the shared drive, for two reasons:

- They name providers with their productivity, which is a different
  sensitivity.
- A shared drive's audience is wider than the analyst.

## Decision

1. **The first slice publishes exact numbers for the analyst only.** The
   tables are `provider_week`, `clinic_week`, `provider_week_check`,
   `clinic_week_check` and `file_status`. They carry no "fewer than 11" text,
   no `_exact` twins and no analyst subfolder. Cell masking is removed, and
   `rules.small_count` is removed and refused.
2. **Protection moves from the numbers to where they live.** ADR 0005 says
   where the tables live and which of its protections are enforced or only
   promised. Whatever the storage, the runner:
   - owns its reporting schema, and on each run drops what it does not write,
     revokes all grants other than its own and the read role's, and clears
     default privileges;
   - keeps the patient-key crosswalk (#163) in a separate schema that
     persists across runs and that the read role cannot read. On each run it
     revokes every grant on that schema except its own;
   - checks on each run who can read each schema. The reporting schema must
     be readable only by its own role and the read role; the crosswalk schema
     only by its own role. The check covers direct grants, membership in
     either role, the predefined roles that can read data or server files
     or that can read, write or execute on the server (`pg_read_all_data`,
     `pg_read_server_files`, `pg_write_server_files`,
     `pg_execute_server_program`),
     and any non-superuser role that can create roles or has replication
     rights. If the check fails,
     the runner drops every reporting table except `run_log`, publishes
     nothing, records the failure in `run_log` and exits 2, so last run's
     tables do not stay readable by the role it found. `run_log` holds no
     patient data;
   - checks on each run that its own role is not a superuser, and exits 2 if
     it is;
   - is never a database superuser. Rook cannot stop database superusers or
     anyone who administers the machine or the storage from reading the
     tables; the site restricts those accounts.

   The read role is for the analyst's BI tool only. That is a promise.

   Server and hosted deployments are outside this ADR. A future ADR decides
   whether these tables move there unchanged, and defines any release
   database for a second reader.
3. **Sharing the output is outside what this slice supports.** That covers:
   - publishing a report built on these tables to a BI service;
   - exporting the tables to a shared location;
   - giving another login the read role.

   A BI report file built on these tables, such as a Power BI `.pbix`, can
   hold a full copy of them (when the data is imported) and their connection
   details. It must be saved somewhere local, unsynced and
   private, autosave and backup copies included. That rules out a Documents
   folder that a sync client manages.

   This narrows ADR 0003 item 4: "Publishing stays the analyst's step" now
   means publishing the analyst's own work outside Rook, under the site's
   rules. It does not mean publishing these tables. `docs/runner/desktop.md`
   will say so in its first section.
4. **A screen-share audience is a second reader.** Hiding small counts for a
   screen share is a setting in the BI report, and a promise, not a control.
5. **A second reader gets a separate release output, never masked copies of
   the analyst's tables.**
   - It ships only under a new ADR.
   - The config has no key for it.
   - Second readers include vacation cover, a successor, IT administrators,
     backup operators and a screen-share audience.

What is enforced by software and what is a promise, independent of storage
(ADR 0005 has the storage rows):

| Claim | How it holds |
|---|---|
| No non-superuser role other than the runner's and the read role can read the reporting tables, directly, by membership, through the predefined roles decision 2 names, or by being able to create roles or replicate | **Enforced** on each run: a failure drops every reporting table except `run_log`, which holds no patient data and stays readable |
| No non-superuser role other than the runner's holds a grant on the crosswalk schema | **Enforced** on each run: such grants are revoked |
| No role reads the crosswalk through membership or a predefined role | **Enforced** as detection: the run stops (exit 2). Removing that access is a **promise** by the site |
| The runner's role is not a superuser | **Enforced** on each run (exit 2) |
| `rules.small_count` is refused | **Enforced** at config load (exit 3) |
| The run log holds no visit counts, file names or patient data | **Enforced** by its fixed columns |
| No stale table or grant remains readable | **Enforced** on each run |
| Database superusers and machine or storage administrators are restricted by the site | **Promise**: Rook cannot prevent them reading the tables |
| The BI report file and its backups stay local, unsynced and private | **Promise**: Rook cannot see where it is saved |
| No one but the analyst reads the tables | **Promise** |
| The read role is used only by the analyst's BI tool | **Promise** |
| Nothing leaves the site, support requests included | **Promise** |
| Small counts are hidden during a screen share | **Promise**: a BI report setting |
| Each site confirms the analyst is the only reader before go-live | **Promise** |
| The covered entity documents its minimum necessary determination before go-live | **Promise** |

## Retention

- Reporting tables are replaced on each run. The crosswalk persists.
- The run log is a `run_log` table in the reporting schema. It is appended,
  not replaced, and holds run times, exit codes, a fixed reason code and file
  counts only: no visit counts, file names or patient data.
- Where the data, backups and secrets are kept, how long backups are kept,
  and what uninstall removes and leaves, is in ADR 0005.

## Deferred: the release output for a second reader

When a site wants these numbers read by anyone other than the analyst, a new
ADR adds a second output that shares no tables with the analyst's. The
proposed shape:

- **Two tables only.**
  - `measure_week`: long format, with a numeric `value` column.
  - `run_status`: outcome codes and file counts only, with no file names, row
    counts or dates.
- **One grain per measure.** For each released measure, the contributing
  records are split across its released rows with no overlap. No other grain,
  overlapping subtotal or linked measure that would let one be derived from
  another is published.
- **A minimum per released number.** Small cells are combined into "Other
  providers". If that row is still under the minimum, the smallest named
  provider is folded in until it reaches it. If the whole period is under the
  minimum, the period is withheld.
- **Nothing that invites subtraction.** No totals, comparison tables or
  "fewer than 11" text.
- **Settle, then freeze.** A period is released once settled and then frozen,
  so a later release never restates an earlier one.
- **Checked before every swap.** An independent verifier checks the release
  first. An attack harness must first show it recovers each known leak from
  the masked design. It must then fail to recover, or narrowly bound, any
  withheld value from the candidate release.
- **Locked-down database.** The release has its own database. The read role
  checks what it can reach on every run.

Open questions for that ADR:

- Who the second reader is, and who approves each release.
- The legal basis for the threshold.
- Whether the threshold counts records or distinct patients. Ten no-shows can
  be one patient, and work RVUs are sums.
- Whether a missing row, or a provider who is named one week and folded the
  next, can be differenced.
- The release grain for each measure.
- Freezing, and whether restatement is allowed.
- What happens when the site's own published report already carries small
  cells.

## Consequences

- The analyst reconciles in the BI tool or a spreadsheet against exact
  numbers. That is their current job without the copying and pasting.
- The tables are simpler than the masked design, and all count and RVU
  columns are numeric.
- The main remaining risk is a reader going around the controls by publishing
  or copying the output, the BI report file included. Software cannot prevent that.
  The docs name it, and the release output is the supported way to share.
- A site that wants to share the numbers waits for the release output. It does
  not get a configuration switch.
