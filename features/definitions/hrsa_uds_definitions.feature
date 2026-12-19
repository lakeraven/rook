@definitions
Feature: HRSA UDS program record and fail-closed 2025 extraction

  ADR 0004 (rook#241, first slice). HRSA UDS is the second program after IHS CRS, recorded
  in the same program-neutral schema. The 2025 UDS Manual is recorded as text in
  docs/measures/evidence/hrsa-uds-2025/source/PROVENANCE.md; its page count and PDF sha256
  are pending because the factory cannot fetch the PDF, and the text rendering is not
  committed, so extraction of hrsa-uds 2025 must fail closed. Extraction runs into a
  scratch directory here.

  Scenario: The schema stays program-neutral
    When the schema test runs over ihs-crs and hrsa-uds
    Then both validate against the same schema version
    And the schema names neither HRSA nor UDS

  Scenario: The HRSA UDS program record
    When the hrsa-uds program record is read
    Then it records the HRSA issuer, US federal jurisdiction, annual manual cadence and public-domain terms
    And definitions/hrsa-uds holds no 2025 release yet

  Scenario: The 2025 UDS Manual source record is pending
    When the UDS 2025 provenance note is read
    Then it names the 2025 Uniform Data System manual at its HRSA URL
    And its UDS page count and PDF sha256 are recorded as pending
    And it records no sha256 for the UDS text rendering
    And no PDF is committed anywhere in the repository

  Scenario: UDS 2025 extraction without its rendering fails closed
    When the extractor runs for hrsa-uds 2025 without its rendering
    Then the UDS extraction exits non-zero naming "2025-uds-manual.txt"
    And the UDS extraction writes nothing

  Scenario: A UDS rendering against the pending provenance note is refused
    Given a synthetic UDS rendering and the committed UDS provenance note
    When the extractor runs for hrsa-uds 2025
    Then the UDS extraction exits non-zero saying the note records no sha256
    And the UDS extraction writes nothing

  Scenario: A UDS rendering with the wrong hash is refused
    Given a UDS rendering whose sha256 differs from its provenance record
    When the extractor runs for hrsa-uds 2025
    Then the UDS extraction exits non-zero naming the expected and actual sha256
    And the UDS extraction writes nothing

  Scenario: A pinned rendering that is not a recognised UDS manual is refused
    Given a synthetic UDS rendering pinned by its provenance record
    When the extractor runs for hrsa-uds 2025
    Then the UDS extraction exits non-zero naming the program or release
    And the UDS extraction writes nothing

  Scenario: The shared lock pins the hrsa-uds program record while 2025 stays unlocked
    Given a scratch copy of definitions locked by the tool
    Then its shared lock pins "hrsa-uds/program.yaml"
    And a hand edit to "hrsa-uds/program.yaml" in the copy is named by the lock check
    And a file at "hrsa-uds/2025/source.yaml" in the copy is named as not listed in any lock
