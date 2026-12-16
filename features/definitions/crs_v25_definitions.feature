@definitions
Feature: CRS v25 source record and fail-closed extraction

  ADR 0004 (rook#233, first slice). The CRS v25.0 PDF is recorded as text in
  docs/measures/evidence/crs-v25/source/PROVENANCE.md, pinned by the sha256 that
  docs/measures/evidence/crs-v25/evidence.lock.json already records. Its URL and page
  count are not known in the repository, so they are recorded as pending. No PDF is
  committed, and the v25 text rendering is not committed yet, so extraction of release
  25.0 must fail closed. Extraction runs into a scratch directory here.

  Scenario: The v25 source record matches the existing evidence lock
    When the v25 source record is read
    Then its PDF sha256 equals the spec_source hash in the v25 evidence lock
    And no PDF is committed anywhere in the repository
    And its URL and page count are recorded as pending

  Scenario: v25 extraction without its rendering fails closed
    When the extractor runs for release 25.0 without its rendering
    Then the v25 extraction exits non-zero naming "GPRAMeasuresV250.txt"
    And the v25 extraction writes nothing

  Scenario: A v25 rendering with the wrong hash is refused (fail closed)
    Given a v25 rendering whose sha256 differs from its provenance record
    When the extractor runs for release 25.0
    Then the v25 extraction exits non-zero naming the expected and actual sha256
    And the v25 extraction writes nothing
