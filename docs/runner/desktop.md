# Running Rook on an analyst's workstation

This is the first slice of the workstation runner in ADR 0003. It replaces the
weekly hand preparation of report extracts with one command, and publishes the
weekly provider table a BI tool reads.

What it does today:

- Reads every CSV file in each configured folder through a declared layout.
  It only reads the folders; it never moves, renames or deletes a file.
- Checks each file whole before using it. A renamed or missing column, a bad
  date or number, a repeated row key, a row cut short, or text that is neither
  UTF-8 nor Windows-1252 rejects that file and names the column and row. The
  message never repeats the cell's contents.
- Computes completed visits, no-shows and work RVUs per provider per week
  (Monday to Sunday).
- Compares them with the numbers the site already published, when those are
  configured, and marks each Match or Differs.
- Publishes the tables to one of two pluggable outputs, chosen in the site
  config: CSV files in a folder, or a PostgreSQL schema. Either way the whole
  set is replaced at once, and a failed run leaves the previous tables.
- Writes a data-health table (`file_status.csv`) and appends a run log.

What it does not do yet: keep a
pseudonymous patient key (#163), read Excel files or an SFTP drop (#162, #194),
compare against targets (#168), or install from a signed Windows installer
(#165). Nothing in this slice reads FHIR or connects to an EHR.

## Layouts shipped

| layout | file | used for |
|---|---|---|
| `epic_encounter_core` | Epic Reporting Workbench Encounter Core export | completed visits |
| `epic_appointment_detail` | Epic Reporting Workbench Appointment Detail export | no-shows, work RVUs |
| `published_provider_week` | the site's published weekly numbers, saved as CSV | comparison |
| `published_clinic_week` | the site's published weekly clinic totals, saved as CSV | comparison |

The Epic layouts allow the banner line "This report does not show real-time
data." above the header, so the files load as pulled. Columns not declared
in a layout may be present and are ignored. The layout files are in
`lib/rook/runner/layouts/`.

## Site config

The config lives on the workstation, outside the repo. Folders are relative to
the config file.

```yaml
site: Example Clinic
sources:
  encounters: { folder: extracts/encounter-core, layout: epic_encounter_core }
  appointments: { folder: extracts/appointment-detail, layout: epic_appointment_detail }
  published_provider_week: { folder: published/by-provider, layout: published_provider_week }   # optional
  published_clinic_week: { folder: published/clinic-totals, layout: published_clinic_week }      # optional
publish:                          # or the shorthand  publish_folder: powerbi
  kind: csv
  folder: powerbi
rules:
  completed_status: Completed     # Appt Status that counts as a completed visit
  no_show_status: No Show         # Appt Status that counts as a no-show
  match_providers_by: id          # id or name, when comparing with published numbers
  small_count: 11                 # counts above 0 and below this show as "fewer than 11"
  rvu_tolerance: 0.01
```

To publish into PostgreSQL instead:

```yaml
publish:
  kind: postgres
  host: localhost          # default
  port: 5432               # optional
  dbname: rook_site
  user: rook_runner        # owns the schema
  schema: rook_reporting   # default
  read_role: rook_bi       # optional: gets USAGE on the schema and SELECT on each table
```

The config never holds a password, and a `password` setting is refused.
libpq finds it the usual way: the `PGPASSWORD` variable or the user's pgpass
file (`%APPDATA%\postgresql\pgpass.conf` on Windows). Each run drops,
recreates and fills every table in one transaction; the `run_log` table is
appended to. The BI tool should connect as the read role, which cannot change
or create anything. The pg gem is needed only for this output (`Gemfile`
group `runner`).

When two files in a folder carry the same row key (for example overlapping
weekly pulls), the most recently modified file wins and the replaced rows are
counted in `file_status.csv`.

## Commands

```
bin/rook check  site.yml   # validate every file; publish nothing
bin/rook load   site.yml   # validate, compute and publish
bin/rook status site.yml   # show the last run
```

| exit | meaning |
|---|---|
| 0 | every file loaded |
| 1 | some files rejected, the rest loaded |
| 2 | nothing loaded for encounters or appointments, or the run could not finish; previous tables kept |
| 3 | configuration error |

A scheduler (Windows Task Scheduler, cron) can run `load` unattended and tell
success from partial from failure by the exit code.

## Tables published

The same tables, with the same columns, go to either output: files in
`<folder>/current/`, or tables in the schema.

- `provider_week.csv`: week, provider, department, completed visits, no-shows,
  work RVUs.
- `clinic_week.csv`: completed visits per week for the whole extract.
- `provider_week_check.csv` and `clinic_week_check.csv` (when published numbers
  are configured): the site's number, ours, and Match or Differs. The display
  columns apply the small-count rule; the `exact_` columns do not and are for
  the analyst only.
- `file_status.csv`: each file, loaded or rejected, why, row counts and date
  range.

The run log gets one line per run: `<folder>/run_log.csv`, or the `run_log`
table. It is written after the tables; if it cannot be written (the file is
open in another program), the run warns and keeps its exit code, and the
tables stand as reported.

The published tables are counts per provider and week. They hold no patient
identifiers. The extracts they come from do, so the folders must sit on an
encrypted disk under the site's existing safeguards.

## Power BI Desktop

CSV: Get Data, Folder, choose `<folder>/current`, then pick each file.
PostgreSQL: Get Data, PostgreSQL database, server `localhost`, database
`rook_site`, signed in as the read role, then the `rook_reporting` tables.
Refresh after each `rook load`. Switching outputs keeps table names and
columns, so a report's model carries over.

The live PostgreSQL tests run when `ROOK_RUNNER_TEST_DB` names a database
(CI starts one); without it they skip.
