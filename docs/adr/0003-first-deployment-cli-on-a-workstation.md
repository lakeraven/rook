# ADR 0003: First site deployment is a CLI on the analyst's workstation

**Status:** Proposed
**Date:** 2026-12-02

## Context

ADR 0002 makes Rook's ingestion source-neutral. It does not say where Rook runs.
A typical first site that does not run RPMS works like this:

- A reporting analyst runs the EHR's reports by hand each week.
- The analyst pulls the files from the host's SFTP drop onto a shared drive.
- The analyst prepares the files by hand: renames them, deletes banner rows,
  pastes them into workbooks and appends pseudonymous patient keys.
- A BI tool such as Power BI Desktop reads the folders. The analyst refreshes
  and publishes from the desktop.

The host does not yet provide Bulk FHIR, scheduled exports or a service
account.

Options considered:

1. Lakeraven-hosted runner per site.
2. Lakeraven runner writing into a site-hosted database.
3. An always-on runner on a site server.
4. A runner on the analyst's own workstation.

Hosted options put patient data in Lakeraven's environment, and a site server
needs IT work before any value is shown. A workstation runner adds no new place
for patient data: the files already sit on that machine and the shared drive.
It needs no new network path, and it is no less available than the analyst's
current process. Changed by ADR 0005: the local inbox is a new place for
patient data, and setup and upgrades reach one image registry, which carries
no patient data.

## Decision

1. **Rook ships a command-line runner** (`rook setup`, `check`, `load`, `ndw`,
   `status`). Each command has documented exit codes, so a scheduler (Windows
   Task Scheduler, cron, systemd) can run it unattended (ADR 0005: only while
   the analyst is signed in). The runner is a batch
   job, not a server: it opens no ports. Changed by ADR 0005: the runner
   still opens none, but its database publishes one port on loopback, and
   the commands also include `backup`, `migrate`, `upgrade` and `uninstall`.
2. **The first deployment at a site runs on the analyst's workstation.** It
   comes as a signed Windows installer with a bundled Ruby runtime and a
   PostgreSQL that listens on localhost only. Superseded by ADR 0005: it
   ships as container images run by a container runtime.
3. **Inputs are the files the analyst already saves to the shared drive**
   (#162, folder source). The shared drive stays the system of record. The
   database can be rebuilt from retained files, except the patient-key
   crosswalk (#163), which Rook backs up to a configured controlled folder
   after every run. Changed by ADR 0005: the runner reads a local inbox
   mounted read-only, the analyst copies the extracts there, and the
   encrypted backup holds the crosswalk.
4. **The BI tool reads PostgreSQL on localhost** through a read-only role
   (#161). Publishing stays the analyst's step. Narrowed by ADR 0004: the
   first slice's tables are for the analyst only. Changed by ADR 0005: the
   PostgreSQL runs in a container.
5. **Operational status is data, not a separate UI.** Run log, rejected files,
   review items and source coverage are written to tables the BI tool shows as
   a "data health" page. Narrowed by ADR 0004: the first slice writes run
   log and rejected files (`file_status`); review items and source coverage
   come later.
6. **No system-level EHR credential lives on a workstation.** Bulk FHIR (#64)
   and service SFTP accounts run only on an always-on server deployment, which
   uses the same CLI and the same database schema.
7. **A desktop console (Electron or similar) may follow** as a front end over
   the same CLI. It must not reimplement loading logic.

## Consequences

- Value can be shown at a site with one installer and no infrastructure
  change. Scheduled runs happen only while the workstation is on, as today.
- Packaging Ruby and PostgreSQL for Windows is real work and needs IT approval
  once per site.
- The disk holding the database must be encrypted. The installer checks and
  warns, and setup documents it.
- Moving to a server is a relocation, not a rewrite: same commands, same
  schema, same mappings. Narrowed by ADR 0005: each hosting model still needs
  its own ADR.
- ADR 0005 replaces the installer with container images. The installer
  consequences above no longer apply: the runtime install needs IT approval
  instead, and disk encryption is a promise documented at setup. Setup and
  upgrades need registry access, or an offline image import; no patient data
  uses that path.
