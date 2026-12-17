# ADR 0005: The workstation runner ships as container images

**Status:** Proposed
**Date:** 2026-12-16
**Supersedes:** ADR 0003, item 2 (the signed Windows installer)
**Completes:** ADR 0004, decision 2 (where the analyst's tables live)

## Context

ADR 0003 ships the runner as a signed Windows installer bundling a Ruby
runtime and PostgreSQL. That installer is not built, and it is real work:
Ruby and PostgreSQL would be packaged per operating system, and PostgreSQL's
settings would be left to each site's setup.

ADR 0004 makes the analyst's tables exact and analyst-only, and moves their
protection to where they live. This ADR says where that is.

The BI tool at the first site, Power BI Desktop, runs only on Windows. The
runner has no such need: it is a Ruby batch job that reads files and writes
tables.

## Decision

1. **Rook ships two container images and one compose file.**
   - The runner image holds Ruby, the gem and the `rook` command.
   - The database image is PostgreSQL at a pinned major version, with Rook's
     own start-up script for roles, grants and `pg_hba.conf`.
   - Both images are published for amd64 and arm64.
   - Every image, base images included, is referenced by digest. Images are
     built in CI and published to one registry that only that build can
     push to. They are signed, the wrapper verifies the signature before
     running, and each release keeps its software bill of materials.
   - A PostgreSQL security fix is released within 30 days of upstream.
   - A site updates by changing the digest, never by pulling `latest`.
   - Each image pins `TZ=UTC`, a UTF-8 locale and the encoding. Run times are
     recorded in UTC. Week boundaries come from the dates in the extracts.
2. **A site needs a supported container runtime.**
   - Rook publishes a support matrix of runtime, version, Windows backend and
     networking mode. Each combination on it passes the conformance tests in
     decision 8. A combination not on the matrix is refused by the wrapper.
   - Docker Desktop is free only for small businesses (fewer than 250
     employees and under $10 million annual revenue), personal use, education
     and non-commercial open source. Docker's licence page lists government
     entities among those that need a paid subscription. A small subsidiary of
     a larger organisation is not covered.
   - Podman Desktop and Rancher Desktop are open source, licensed Apache 2.0.
     Each site confirms its own licence position at setup, which names it.
3. **The output is a PostgreSQL database in a container.**
   - There is no CSV output and no output folder.
   - The data lives in a named volume. The runner's own password lives in a
     separate secrets volume, mounted read-only into the runner container
     only, so the runner never mounts the database's files.
   - The compose file publishes the database port on `127.0.0.1` and `[::1]`
     only. The BI tool connects to the literal address `127.0.0.1`, not
     `localhost`.
   - The runner reaches the database by service name on a private compose
     network.
   - The default host port is 55432, to avoid an existing PostgreSQL on 5432.
     Setup refuses a port already in use.
4. **Superuser access is bounded, not removed.**
   - The `postgres` superuser exists, as PostgreSQL requires. Its password is
     generated at setup, held only in the secrets volume, and used only by
     setup, upgrades and recovery.
   - The runner's role owns the schema and is not a superuser (ADR 0004).
   - Anyone who can drive the container runtime as the analyst can open a
     shell in the database container, read the secrets volume or copy the
     data volume. Runtime access is equivalent to superuser access, and is a
     promise.
5. **Inputs come from a local inbox, mounted read-only.**
   - The analyst names one inbox folder on the PC. The compose file mounts it
     read-only into the runner container. That stops the runner writing to
     it; it does not stop other processes on the PC changing it.
   - `load` copies the files it selects into the container and records each
     file's hash before reading it, so a file changed mid-run cannot mix two
     versions.
   - Rook's compose file mounts no network path. Anyone who can drive the
     runtime could mount one, which is a promise.
   - The inbox is a new patient-level copy. It must be local, unsynced and
     private, and files leave it on the site's retention schedule. Both are
     promises, named in setup.
6. **One thin wrapper per platform starts everything.**
   - `rook.cmd` on Windows, `rook` elsewhere. It is the only per-platform
     code.
   - The wrapper runs `rook setup`, `check`, `load` and `status` in the runner
     image and passes exit codes through unchanged (ADR 0003, #164).
   - Before each run it:
     - waits a bounded time for the runtime to answer, then exits 2 with
       "container runtime is not running";
     - checks the runtime is on the support matrix;
     - starts the database with `compose up --wait`;
     - lists the host's listening sockets for the database port and refuses
       on any address other than `127.0.0.1` or `::1`.
   - It cannot see host forwarding added after it checks: a port proxy, a VPN
     or firewall rule, or a runtime change. The database stays up between
     runs.
   - Config is read from one host folder, mounted read-only, at a fixed path
     in the runner container. Paths in the config refer to the inbox mount,
     never to host paths.
7. **Scheduling.** Windows Task Scheduler, cron or launchd runs the wrapper.
   Runs happen only while the analyst is signed in. Docker states that Docker
   Desktop without a signed-in user is unsupported, and the other runtimes
   start per user too.
8. **Conformance tests in CI, per supported combination.**
   - The same extracts give the same tables: the image runs on a synthetic
     practice data set and is compared with a checked-in answer key.
   - The published port refuses connections from a non-loopback address.
   - A write to the inbox from the runner container fails.
   - The wrapper refuses an unlisted runtime, a stopped runtime and a
     non-loopback listener.
9. **Setup, secrets, upgrades and removal.**
   - `rook setup` creates the volumes and generates every password. It shows
     the read role's password once, for the analyst to store in the BI tool's
     own credential store. `rook setup --rotate-read-password` replaces it.
   - The database accepts a TLS connection with a certificate generated at
     setup. The setup docs show how the BI tool trusts it. They do not tell
     anyone to turn encryption off.
   - An image upgrade runs any schema migration in the runner. A PostgreSQL
     major-version upgrade is a documented dump and restore, never automatic.
     Both refuse to start without a fresh backup.
   - `rook backup` writes an encrypted dump of the database to a folder the
     analyst names, under the same local, unsynced and private promise as the
     inbox.
   - `compose down -v` deletes the data. The wrapper never runs it. The
     setup docs warn about it and say how uninstall removes both volumes.
   - The patient-key crosswalk (ADR 0003, item 3; #163) is backed up by
     `rook backup`, not by a separate folder.

What is enforced by software and what is a promise, for storage (ADR 0004 has
the rows that hold whatever the storage):

| Claim | How it holds |
|---|---|
| The image is the signed one CI built | **Enforced** by the wrapper on each run |
| The database port listens only on loopback | **Enforced** when the wrapper checks, on each run. Forwarding added later by the host is a **promise** |
| Other users and processes on the PC cannot read the tables | **Promise**: loopback is shared by every local user; only the database password stands in the way |
| Only the analyst can reach the volumes | **Promise**: anyone who can drive the runtime, and administrators, can read them |
| Volumes stay local, unsynced and not backed up off the PC | **Promise**: where they live depends on the runtime and backend; setup prints it |
| The inbox and backups are local, unsynced and private | **Promise**, named at setup |
| The runner cannot write to the inbox | **Enforced** by the read-only mount, and tested |
| No network path is mounted | **Enforced** in Rook's compose file. A mount added by hand is a **promise** |
| The disk is encrypted | **Promise** |

## Consequences

- There is one image set to build instead of an installer per operating
  system, tested across a published runtime matrix.
- The database settings are Rook's, versioned in the image, not each site's.
- Each PC needs admin rights to install the runtime and its updates, plus
  WSL 2 or Hyper-V with virtualisation enabled. Virtual desktops without
  nested virtualisation cannot run it and are not supported.
- The analyst gains a step: the extracts go into a local inbox, not straight
  from the shared drive. ADR 0003's "no new place for patient data" no
  longer holds; the inbox is one.
- The images hold nothing workstation-specific by intent, but they are
  untested anywhere else. Loopback publishing, volume secrets, the single
  read role and the inbox are all workstation assumptions. Each hosting
  model needs its own ADR covering inputs, network exposure, readers
  (ADR 0004) and the agreements it needs: a business associate agreement
  and, for tribal sites, tribal authorization. Any hosted control plane holds
  no patient data.

## Open questions

- Which runtime the first site will use, and whether its licence covers it.
  That includes whether a tribal government or tribal health programme is a
  "government entity" under Docker's Subscription Service Agreement, which
  defines the term.
- Whether the first site's PCs allow virtualisation, or are virtual desktops.
- Whether the runner should copy extracts from the shared drive itself, which
  needs a network path that decision 5 keeps out.
- Whether the site's Power BI Desktop connects to PostgreSQL over TLS with the
  setup certificate, without an extra driver install.
