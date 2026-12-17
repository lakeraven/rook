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

1. **Rook ships a runner image, a PostgreSQL image, a compose file and a
   small wrapper.** The same images run on Windows, macOS, Linux and in CI.
   They pin their time zone (UTC) and locale.
2. **Images are pinned by digest and signed.** CI builds and signs them. The
   wrapper verifies signatures at setup and upgrade and refuses anything it
   cannot verify.
3. **A site needs a container runtime on Rook's published support list.**
   - The wrapper refuses a runtime that is not on the list or that it cannot
     identify.
   - Docker Desktop is free only for small businesses (fewer than 250
     employees and under $10 million annual revenue), personal use, education
     and non-commercial open source. Docker's licence page lists government
     entities among those that need a paid subscription.
   - Podman Desktop and Rancher Desktop are open source, under Apache 2.0.
   - Each site confirms its licence position at setup.
4. **The output is a PostgreSQL database inside the container, and only
   that.**
   - There is no CSV output and no output folder.
   - The database port is published on `127.0.0.1` only, and accepts only TLS
     connections.
   - The runner reaches the database on a private container network.
5. **Secrets are split, and superuser access is bounded.**
   - The superuser's credentials are visible only to the database and to
     setup.
   - The runner's credentials are visible only to the runner, read-only.
   - The runner is never a superuser (ADR 0004).
6. **Inputs come from a local inbox folder, mounted read-only.**
   - Network paths and mapped drives are refused.
   - A file that changes during a run is rejected.
7. **The wrapper is the only per-platform code, and it fails closed.**
   - Before each run it checks that the runtime is supported and running, and
     that the database is published on loopback only.
   - If any check fails, it stops the database and exits 2.
   - It passes the runner's exit codes through unchanged (ADR 0003, #164).
8. **Runs happen only while the analyst is signed in.** A scheduler starts
   the wrapper.
9. **Every successful load ends with an encrypted backup.** The backup
   includes the patient-key crosswalk (#163). Only the analyst holds the key
   that can restore it.
10. **Upgrades need a fresh backup.** A PostgreSQL major-version upgrade is
    never automatic.
11. **Lakeraven releases security fixes for PostgreSQL, Ruby and base images
    within 30 days** of the upstream fix. Applying them is the site's step.

How each decision is carried out is specified as executable features, not in
this ADR:
- `features/runner/` covers the runner;
- the container conformance suite covers the images, wrapper and runtimes.

That covers file layouts, the checks the wrapper runs, key handling and the
support list format. A change to any of these is a change to a feature, not
to this ADR.

What is enforced by software and what is a promise, for storage (ADR 0004 has
the rows that hold whatever the storage):

| Claim | How it holds |
|---|---|
| Images are the ones Rook's CI built and signed | **Enforced**: digests by the runtime, signatures by the wrapper at setup and upgrade |
| The wrapper and compose file are Rook's | **Promise**: checksum checked at download |
| The runtime is on the support list | **Enforced** by the wrapper on each run |
| The database is published only on loopback | **Enforced** when the wrapper checks, on each run. Host forwarding added later is a **promise** |
| Connections from the host are encrypted | **Enforced**: the database accepts only TLS |
| The BI tool trusts the setup certificate | **Promise**: the first site's go-live test proves it |
| Other users and processes on the PC cannot read the tables | **Promise**: only the database password stands in the way |
| Only the analyst can reach the volumes | **Promise**: anyone who can drive the runtime, and administrators, can read them |
| Volumes stay local, unsynced and not backed up off the PC | **Promise**: setup prints where they live |
| The inbox is not a network path or mapped drive | **Enforced** by the wrapper |
| The inbox and backup folder are local, unsynced and private | **Promise**, named at setup |
| The runner cannot write to the inbox | **Enforced** by the read-only mount |
| A file changed during a run is rejected | **Enforced** by `load` |
| The backup key is kept off the PC | **Promise** |
| Security fixes are released, and applied | **Promise** by Lakeraven, and by the site |
| The disk is encrypted | **Promise** |

## Consequences

- There is one image set to build instead of an installer per operating
  system.
- The database settings are Rook's, versioned in the image, not each site's.
- Each PC needs admin rights to install the runtime and its updates, plus
  virtualisation enabled. Virtual desktops without nested virtualisation are
  not supported.
- The analyst gains a step: the extracts go into a local inbox, not straight
  from the shared drive. The inbox is a new place for patient data, so
  ADR 0003's "no new place for patient data" no longer holds.
- The analyst holds two things Rook cannot recover: the read password, which
  setup can rotate, and the backup key, which nothing replaces.
- The images are untested anywhere but a workstation. Each hosting model
  needs its own ADR covering:
  - where the inputs come from;
  - network exposure;
  - who the readers are (ADR 0004);
  - the agreements it needs: a business associate agreement and, for tribal
    sites, tribal authorization.

  Any hosted control plane holds no patient data.

## Open questions

- Which runtime the first site will use, and whether its licence covers it.
  That includes whether a tribal government or tribal health programme counts
  as a "government entity" under Docker's terms.
- Whether the first site's PCs allow virtualisation, or are virtual desktops.
- Whether the runner should copy extracts from the shared drive itself, which
  decision 6 keeps out.

Go-live at the first site needs one passing test. Their Power BI Desktop must
connect to `127.0.0.1` over TLS and trust the setup certificate. A failure
blocks go-live.
