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

1. **Rook ships two container images, one compose file and a wrapper.**
   - The runner image holds Ruby, the gem and the `rook` command.
   - The database image is PostgreSQL at a pinned major version, with Rook's
     own start-up script for roles, grants and `pg_hba.conf`.
   - Both images are published for amd64 and arm64.
   - Each image pins `TZ=UTC`, a UTF-8 locale and the encoding. Run times are
     recorded in UTC. Week boundaries come from the dates in the extracts.
2. **Images are pinned and signed.**
   - The compose file names every image, base images included, by digest.
     The runtime refuses an image whose content does not match its digest.
   - Images are built in CI and pushed to one registry that only that build
     can write to. CI signs each image with Rook's signing key and keeps a
     software bill of materials for each release.
   - The wrapper carries Rook's public keys. At setup and at every upgrade it
     verifies each image's signature and registry identity, and exits 2 on
     any failure. A new signing key is accepted only if an existing key signs
     it. CI tests an altered image, a wrong registry and an unknown key.
   - The wrapper and compose file arrive in a release archive with a
     published checksum. Checking it at download is a promise.
   - A site needs access to the registry at setup and upgrade, or imports the
     images offline from the release archive.
3. **A site needs a supported container runtime.**
   - Rook publishes a support matrix with each release, signed like the
     images. For each runtime it gives a version range, the Windows backend
     (WSL 2 or Hyper-V) and the networking mode (WSL's NAT or mirrored), and
     the runtime API calls the wrapper uses to identify them.
   - The wrapper identifies the runtime through that API. A combination
     outside the matrix, or one it cannot identify, exits 2.
   - Docker Desktop is free only for small businesses (fewer than 250
     employees and under $10 million annual revenue), personal use, education
     and non-commercial open source. Docker's licence page lists government
     entities among those that need a paid subscription. A small subsidiary of
     a larger organisation is not covered.
   - Podman Desktop and Rancher Desktop are open source, licensed Apache 2.0.
     Each site confirms its own licence position at setup, which names it.
4. **The output is a PostgreSQL database in a container.**
   - There is no CSV output and no output folder.
   - The data lives in a named volume.
   - The compose file publishes the database port on `127.0.0.1` only. The BI
     tool connects to that literal address, not `localhost`.
   - The default host port is 55432, to avoid an existing PostgreSQL on 5432.
     Setup refuses a port already in use.
   - The runner reaches the database by service name on a private compose
     network.
   - The database accepts only TLS connections from the host (`hostssl`).
     Setup generates a local certificate authority and a server certificate
     whose subject alternative name is the IP address `127.0.0.1`. It
     installs the authority in the analyst's own Trusted Root store, which
     needs no admin rights.
5. **Secrets live in two volumes, and superuser access is bounded.**
   - The admin volume holds the `postgres` password and the TLS keys. Only
     the database container and a one-shot setup container mount it.
   - The runner volume holds the runner role's password and the backup
     public key. The runner mounts it read-only.
   - `rook setup` runs the one-shot setup container. That container generates
     every password and key and writes both volumes.
   - The `postgres` superuser exists, as PostgreSQL requires. It is used only
     by setup, upgrades and recovery. The runner's role is not a superuser
     (ADR 0004).
   - Anyone who can drive the container runtime as the analyst can open a
     shell in either container or copy either volume. Runtime access is
     equivalent to superuser access, and is a promise.
6. **Inputs come from a local inbox, mounted read-only.**
   - The analyst names one inbox folder on the PC. The wrapper refuses a
     network path or a mapped drive. The compose file mounts the folder
     read-only into the runner container. That stops the runner writing to
     it; it does not stop other processes on the PC changing it.
   - For each file it selects, `load` records the size, modification time
     and hash, copies it to memory-backed scratch space in the container, and
     checks all three again. A mismatch rejects the file. The scratch copy is
     discarded when the run ends.
   - The inbox is a new patient-level copy. It must be local, unsynced and
     private, and files leave it on the site's retention schedule. Those are
     promises, named in setup.
7. **The wrapper is the only per-platform code.**
   - It is `rook.cmd` on Windows and `rook` elsewhere.
   - It runs `rook setup`, `check`, `load`, `status`, `backup` and `ndw` in
     the runner image. It passes exit codes through unchanged (ADR 0003,
     #164).
   - Before each run it:
     - waits a bounded time for the runtime to answer, then exits 2 with
       "container runtime is not running";
     - identifies the runtime against the support matrix;
     - starts the database with `compose up --wait`;
     - confirms through the runtime API that the database's only published
       binding is `127.0.0.1` on the configured port. Where the operating
       system can list listening sockets, it also confirms the host listens
       on loopback only for that port.
   - If any check fails, it stops the database and exits 2.
   - It cannot see host forwarding added after it checks, such as a port
     proxy, a VPN or firewall rule, or a runtime change. The database stays up
     between runs.
   - Config is read from one host folder, mounted read-only at a fixed path
     in the runner container. Paths in the config refer to the inbox mount,
     never to host paths.
8. **Scheduling.**
   - Windows Task Scheduler, cron or launchd runs the wrapper.
   - Runs happen only while the analyst is signed in to Windows. Docker
     Desktop does not start without a signed-in Windows user, and the other
     runtimes also start per user.
9. **Backups.**
   - Setup generates a backup key pair. The public key stays in the runner
     volume. The private key is shown once, for the analyst to keep off the
     PC.
   - `load` ends by running `backup`, which writes a dump encrypted to the
     public key into a folder the analyst names. A failed backup exits 2.
   - The dump includes the patient-key crosswalk (ADR 0003, item 3; #163).
   - Restore needs the private key. Before an upgrade, setup restores the
     latest backup into a scratch database to prove it works.
   - A backup counts as fresh if `backup` took it after the last successful
     `load`.
10. **Upgrades and removal.**
    - An image upgrade runs any schema migration in the runner, and refuses to
      start without a fresh backup.
    - A PostgreSQL major-version upgrade is a documented dump and restore,
      never automatic.
    - `compose down -v` deletes the data. The wrapper never runs it. The
      setup docs warn about it and say how uninstall removes both volumes and
      the trusted certificate.
11. **Conformance tests in CI, for each supported combination.**
    - The same extracts give the same tables: the image runs on a synthetic
      practice data set and is compared with a checked-in answer key.
    - The published port refuses a connection from another host on the same
      network.
    - A write to the inbox from the runner container fails.
    - The wrapper refuses a runtime outside the matrix, a stopped runtime, a
      non-loopback binding and an image that fails verification.
12. **Security fixes.** Lakeraven publishes a release within 30 days of an
    upstream security fix to PostgreSQL, Ruby or a base image, and announces
    it in the release notes. Applying it is the site's step.

What is enforced by software and what is a promise, for storage (ADR 0004 has
the rows that hold whatever the storage):

| Claim | How it holds |
|---|---|
| Images match their pinned digests | **Enforced** by the runtime |
| The digests are the ones Rook's CI signed | **Enforced** by the wrapper at setup and upgrade |
| The wrapper and compose file are Rook's | **Promise**: checksum checked at download |
| The runtime is on the support matrix | **Enforced** by the wrapper on each run |
| The database is published only on loopback | **Enforced** when the wrapper checks, on each run. Host forwarding added later is a **promise** |
| Connections from the host are encrypted | **Enforced**: the database accepts only TLS |
| The BI tool trusts the setup certificate | **Promise**: setup installs it; the first site's go-live test proves it |
| Other users and processes on the PC cannot read the tables | **Promise**: loopback is shared by every local user; only the database password stands in the way |
| Only the analyst can reach the volumes | **Promise**: anyone who can drive the runtime, and administrators, can read them |
| Volumes stay local, unsynced and not backed up off the PC | **Promise**: where they live depends on the runtime and backend; setup prints it |
| The inbox is not a network path or mapped drive | **Enforced** by the wrapper |
| The inbox and backup folder are local, unsynced and private | **Promise**, named at setup |
| The runner cannot write to the inbox | **Enforced** by the read-only mount, and tested |
| A file changed during a run is rejected | **Enforced** by `load` |
| The backup private key is kept off the PC | **Promise** |
| A security fix is released within 30 days | **Promise** by Lakeraven. Applying it is a **promise** by the site |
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
- The analyst holds two things Rook cannot recover: the read password, which
  `rook setup --rotate-read-password` replaces, and the backup private key,
  which nothing replaces.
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
  needs a network path that decision 6 keeps out.

Go-live at the first site also needs a passing test. Their version of Power BI
Desktop must connect to `127.0.0.1` over TLS and validate the setup
certificate. Microsoft documents that Power BI Desktop includes the PostgreSQL
driver, and that the server's certificate may need to be a trusted root. A
failure blocks go-live.
