# ADR 0004: The first slice's output is for the analyst only

**Status:** Proposed
**Date:** 2026-12-16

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
left visible:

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

## Decision

1. **The first slice publishes exact numbers for the analyst only.** The
   tables keep numeric columns: `provider_week`, `clinic_week`,
   `provider_week_check`, `clinic_week_check` and `file_status`. They carry no
   "fewer than 11" text, no `_exact` twins and no analyst subfolder. Cell
   masking is removed.
2. **Protection moves from the numbers to where they live.**
   - The default CSV output folder is per user: `%LOCALAPPDATA%\Rook\<site>\`
     on Windows and `~/.local/share/rook/<site>/` elsewhere.
   - `check` and `load` refuse an output folder that is inside, or resolves
     through a link or junction to, any of these:
     - an input folder;
     - a network path;
     - a known cloud-sync root (OneDrive, Google Drive, Dropbox, iCloud).
   - The refusal exits 3 and names the folder and the rule it broke.
   - PostgreSQL listens on localhost only (ADR 0003). The read role is the
     analyst's own login. The runner refuses a database host other than
     localhost or a Unix socket.
   - On each run the runner drops any table in its schema that the current
     version does not write, so no older table stays readable.
3. **Sharing the output is outside what this slice supports.** That covers
   publishing a report built on these tables to a BI service, copying the
   files or a `.pbix` to a shared location, and giving another login the read
   role. This narrows ADR 0003 item 4: "Publishing stays the analyst's step"
   now means publishing the analyst's own work outside Rook, under the site's
   rules. It does not mean publishing these tables. `docs/runner/desktop.md`
   says so in its first section.
4. **Screen sharing is a display concern.** If small counts must not appear
   during a screen share, the BI report hides them. The data does not change.
5. **A second reader gets a separate release output, never masked copies of
   the analyst's tables.** That output is deferred until a site asks for one
   (see below).

What is enforced by software and what is a promise:

| Claim | How it holds |
|---|---|
| The output folder is not on a share, a sync root or the input path | Enforced: `check` and `load` refuse to run (exit 3) |
| The database is reachable only on this machine | Enforced for the runner's connection (localhost or socket only). Listening on localhost only is an installer setting (ADR 0003) |
| No stale table remains readable | Enforced: tables the runner does not write are dropped on each run |
| The output folder is readable only by the analyst | Mostly enforced: the per-user default inherits the user-only ACL. A custom path is the site's choice |
| No one but the analyst reads the tables | **Promise.** Documented, not enforceable |
| The disk is encrypted | Checked with a warning (ADR 0003), not enforced |

## Deferred: the release output for a second reader

When a site wants these numbers read by anyone other than the analyst, Rook
adds a second output that shares no tables with the analyst's.

- **Two tables only.**
  - `measure_week`: long format, with a numeric `value` column.
  - `run_status`: outcome codes and file counts only, with no file names, row
    counts or dates.
- **One grain per measure.** Each source record counts in exactly one
  released row.
- **Every released number comes from at least 11 records.** Small cells are
  combined into "Other providers". If that row is still under 11, the smallest
  named provider is folded in until it reaches 11. If the whole period is
  under 11, the period is withheld.
- **Nothing that invites subtraction.** No totals, comparison tables, zeros or
  "fewer than 11" text.
- **Settle, then freeze.** A period is released once settled and then frozen,
  so comparing two releases reveals nothing.
- **Verified before every swap.** An independent verifier checks the release
  first. An adversarial test suite must recover the known leaks from the
  masked design before it is trusted on the new one.
- **Locked-down database.** The release has its own database. The read role
  checks what it can reach on every run.

Questions to settle before that work starts:

- Who the second reader is.
- The legal basis for the threshold.
- The release grain for each measure.
- Freezing, and whether restatement is allowed.
- What happens when the site's own published report already carries small
  cells.

## Consequences

- The analyst reconciles in the BI tool or a spreadsheet against exact
  numbers, which is their current job without the copying and pasting.
- The tables are simpler than the masked design, and all of their columns are
  numeric.
- The main remaining risk is a reader going around the controls, by
  publishing or copying the output. Software cannot prevent that. The docs
  name it, and the release output is the supported way to share.
- A site that wants to share the numbers waits for the release output. It
  does not get a configuration switch.
