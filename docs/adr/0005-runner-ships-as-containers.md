# ADR 0005: The workstation runner ships as container images

**Status:** Proposed
**Date:** 2026-12-16
**Supersedes:** ADR 0003, item 2 (the signed Windows installer)
**Changes:** ADR 0004, decision 2 (where the output lives)

## Context

ADR 0003 ships the runner as a signed Windows installer bundling a Ruby
runtime and PostgreSQL. That installer is not built, and it is real work:
Ruby and PostgreSQL would have to be packaged per operating system, and
PostgreSQL's settings would be left to each site's setup.

ADR 0004 then had to protect the analyst's output on whatever disk it landed
on. That meant a per-platform probe to confirm a folder is local, unsynced and
private, and several "promise until the installer ships" rows.

The BI tool at the first site, Power BI Desktop, runs only on Windows. The
runner has no such need: it is a Ruby batch job that reads files and writes
tables.

## Decision

1. **Rook ships two container images and one compose file.**
   - The runner image holds Ruby, the gem and the `rook` command.
   - The database image is PostgreSQL at a pinned major version. Rook's own
     start-up script creates the roles, grants and `pg_hba.conf`.
   - Images are published to a registry and referenced by digest. A site
     updates by changing the digest, never by pulling `latest`.
   - The same images run on Windows, macOS, Linux and in CI.
2. **A site needs a container runtime that runs compose files.**
   - Docker Desktop is free only for organisations with fewer than 250
     employees and less than $10 million annual revenue. Government entities
     need a paid subscription.
   - A site uses Docker Desktop where its licence covers it, and Podman Desktop
     or Rancher Desktop otherwise. Rook's docs and scripts work with all three
     and never assume Docker Desktop is free.
3. **The output is the database inside the container, and only that.**
   - The CSV output is removed, and so is ADR 0004's per-platform folder
     probe.
   - The data lives in a named volume, not in a folder on the host.
   - The compose file publishes the database port on `127.0.0.1` only. The
     runner reaches the database by service name on a private compose
     network.
   - The BI tool connects to `localhost` as the read role.
   - The runner's role owns the schema but is not a superuser. On each run it
     checks privileges in SQL, as ADR 0004 requires.
4. **Inputs are mounted read-only from a local folder.**
   - The analyst names one inbox folder on the PC. The compose file mounts it
     read-only.
   - Network drives are not mounted. Container runtimes on Windows mount them
     unreliably, and a network mount would put the input path outside what
     the runner can check.
   - The analyst saves the extracts to the inbox, or copies them there from
     the shared drive.
5. **One thin wrapper per platform starts the runner.**
   - `rook.cmd` on Windows, `rook` elsewhere.
   - The wrapper runs the runner image with `check`, `load` or `status`, and
     passes the exit code through unchanged (ADR 0003, #164).
   - It also confirms, from the host, that the database port is published on
     loopback only. If it is not, it refuses to run.
   - The wrapper is the only per-platform code.
6. **Scheduling.**
   - Windows Task Scheduler, cron or launchd runs the wrapper.
   - If the container runtime is not running, the wrapper exits 2 with
     "container runtime is not running". Container runtimes start at sign-in,
     so this matches ADR 0003's "only while the workstation is on".
7. **Secrets.**
   - `rook setup` generates the database passwords and stores them in a file
     inside the volume, not in the compose file or the site config.
   - It shows the read role's password once, for the analyst to enter in the
     BI tool.

## What this changes in ADR 0004

| ADR 0004 row | Now |
|---|---|
| Output folder local, unsynced, separate, private | Gone: there is no output folder. The volume lives in the runtime's own disk image in the user's profile; that it stays off sync and profile shares is a **promise** |
| Database listens only on loopback | **Enforced**: our compose file, checked by the wrapper on every run |
| Only the runner's role and the read role have privileges | **Enforced** in SQL on every run. Superusers exist only in our image's start-up, and the runner is not one |
| Inputs separate from output | **Enforced**: inputs are a read-only mount, output is a volume |
| The BI report file stays off shares and sync folders | **Promise**, unchanged |
| The disk is encrypted | **Promise**, unchanged |

## Consequences

- There is one target to build and test instead of three operating systems,
  and no Windows installer.
- The database's settings are Rook's, versioned in the image, not each site's.
- Each PC needs admin rights once, to install the runtime, plus WSL 2 or
  Hyper-V with virtualisation enabled in its firmware. Virtual desktops
  without nested virtualisation cannot run it. Those sites are not supported
  by this ADR.
- The analyst gains a step: the extracts go into a local inbox, not straight
  from the shared drive.
- A site's licence for its container runtime is the site's to check, and
  setup names it.
- The images are built to run unchanged on a site server or as one tenant's
  worker in a hosted service. That makes hosting a deployment choice, not a
  rebuild. It does not make hosting ready: each hosting model needs its own
  ADR covering where the inputs come from, network exposure, who the readers
  are (ADR 0004), and the agreements it needs (a business associate agreement
  and, for tribal sites, tribal authorization).
- The same extracts give the same tables wherever the image runs. CI checks
  this by running the image on a synthetic practice data set against a
  checked-in answer key.

## Open questions

- Which runtime the first site will use, and whether its licence covers it.
- Whether the first site's PCs allow virtualisation, or are virtual desktops.
- Whether the runner should copy extracts from the shared drive itself.
  That needs a network path, which decision 4 keeps out.
- That the site's Power BI Desktop connects to PostgreSQL without an extra
  driver install. Confirm before go-live.
