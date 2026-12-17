# ADR 0004: The first slice's output is for the analyst only

**Status:** Proposed
**Date:** 2026-12-16
**Narrows:** ADR 0003, item 4
**Changed by:** ADR 0005, which replaces decision 2's output folder with a
database in a container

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

The inputs, which hold patient rows, sit on the shared drive (ADR 0003). The
output is still kept off it, for two reasons:

- It names providers with their productivity, which is a different
  sensitivity.
- A shared drive's audience is wider than the analyst.

## Decision

1. **The first slice publishes exact numbers for the analyst only.** The
   tables are `provider_week`, `clinic_week`, `provider_week_check`,
   `clinic_week_check` and `file_status`. They carry no "fewer than 11" text,
   no `_exact` twins and no analyst subfolder. Cell masking is removed, and
   `rules.small_count` is removed and refused.
2. **Protection moves from the numbers to where they live.**
   - The default CSV output folder is the user's own application-data
     folder, for example `%LOCALAPPDATA%\Rook\<site>\` or
     `~/.local/share/rook/<site>/`.
   - Before every publish, `check` and `load` confirm four properties of the
     output folder, after resolving links:
     - **local**: not on a network path;
     - **unsynced**: not in a recognised cloud-sync folder, such as OneDrive
       (including synced SharePoint libraries), Google Drive, Dropbox, iCloud
       or Box;
     - **separate**: not inside, or linked into, an input folder;
     - **private**: no user other than the analyst is granted access. The
       operating system's administrators and backup software can always read
       it.
   - The rules name properties, not operating-system mechanisms. The runner
     asks one platform probe, which answers yes, no or unknown for each
     property. Each supported platform supplies its own probe.
   - A "no" refuses. An "unknown" also refuses, except in one case: when the
     site's config records that the folder was checked by hand
     (`output_checked_by_hand: <date>`), an unknown "local" or "private" is
     accepted with a warning that names the promise. "Unsynced" and
     "separate" never accept unknown.
   - The refusal exits 3 and names the folder and the property it failed.
   - CSV is the default output; PostgreSQL is opt-in. The installer
     (ADR 0003) provisions a dedicated local cluster bound only to `127.0.0.1`
     and `::1`, and sets its ownership and grants.
   - With PostgreSQL, the runner connects only to a literal loopback address
     or a local socket, not a hostname. On each run it checks who has
     privileges on its schema, and refuses to publish if any role other than
     its own and the configured read role has them. It cannot exclude database
     superusers or operating-system administrators.
   - The read role is a PostgreSQL role used only by the analyst's BI tool.
   - The runner owns its schema. On each run it drops what it does not write,
     revokes all grants other than its own, and clears default privileges.
   - Server deployments are outside this ADR. A future ADR decides whether
     these tables move to a server unchanged, and defines any release database
     for a second reader.
   - `check` names any output folder left by an earlier version. The analyst
     deletes it.
3. **Sharing the output is outside what this slice supports.** That covers:
   - publishing a report built on these tables to a BI service;
   - copying the files to a shared location;
   - giving another login the read role.

   A BI report file built on these tables, such as a Power BI `.pbix`, holds
   a full copy of them. It must be saved under the same rules as the output
   folder, autosave and backup copies included. That rules out a Documents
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

What is enforced by software and what is a promise:

| Claim | How it holds |
|---|---|
| The output folder is separate from every input folder | **Enforced** on every platform, after resolving links |
| The output folder is local and private | **Enforced** where the platform's probe can answer. A folder the site records as checked by hand is a **promise** |
| The output folder is not in a cloud-sync folder | **Best effort**: recognised providers are refused. Other sync clients, locally shared folders and virtual-desktop profile shares are a **promise** |
| Only the analyst reads the output folder | **Promise**: administrators, backup software and the system can always read it |
| The database listens only on loopback | Set by the installer's dedicated cluster. A **promise** until the installer ships |
| No role other than the runner's and the read role has privileges on the schema | **Enforced** on each run. Database superusers and other users on the machine are kept out only by the cluster's configuration and passwords: a **promise** |
| No stale table or grant remains readable | **Enforced** in the database. An old output folder is named by `check`, and the analyst removes it |
| The BI report file and its backups stay off shares and sync folders | **Promise**: Rook cannot see where it is saved |
| No one but the analyst reads the tables | **Promise** |
| The disk is encrypted | **Promise** until the installer (ADR 0003) ships its check |

## Retention

- Tables are replaced on each run.
- The run log is appended. It holds run times, exit codes and file counts only: no visit counts, file names or patient data.
- Uninstall leaves the output folder and the database. The setup docs say how
  to remove both.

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
