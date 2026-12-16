@definitions
Feature: CRS v26 definitions as data

  ADR 0004 (rook#232). The CRS v26.0 definitions are extracted from the committed
  text rendering (docs/measures/evidence/crs-v26/source/GPRAMeasuresV260.txt, pinned
  by PROVENANCE.md) into one reviewable file per measure topic under definitions/,
  every clause traceable to its page. Extraction runs into a scratch directory here;
  the committed definitions/ tree is only read.

  Scenario: Every topic is extracted
    When the extractor runs on the pinned v26 rendering
    Then there is one definition file per measure topic in section 2, 26 in all
    And each file validates against the schema
    And the index lists each topic with its section, title and GPRA markers

  Scenario: A clause traces to its page
    Given the v26 definition for "Diabetes: Glycemic Control"
    Then numerator 2 has marker "GPRAMA", section "2.1.2.4", page 10
    And its text is the verbatim numerator text from that page

  Scenario: Taxonomy names are recorded
    Given the v26 definition for "Diabetes: Glycemic Control"
    Then its definitions mention the taxonomies "SURVEILLANCE DIABETES", "BGP HGBA1C CPTS" and "BGP HGBA1C LOINC CODES"

  Scenario: A file that breaks the schema fails CI (fail closed)
    Given a definition file whose numerator has no page
    When the schema test runs
    Then it fails naming the file and the missing field

  Scenario: The JSON export matches the YAML
    When the extractor runs for release 26.0
    Then definitions/ihs-crs/26.0.json holds the same topics and clauses as the YAML files
    And it validates against the schema

  Scenario: The definitions folder stands alone
    When the self-containment test runs
    Then no file under definitions/ refers to a path outside definitions/
    And definitions/ has a README and a LICENSE

  Scenario: No binary is committed
    When the definitions lock test runs
    Then no file under definitions is a PDF or other binary

  Scenario: The extractor is deterministic
    When the extractor runs twice
    Then both runs write identical files

  Scenario: A different rendering is refused (fail closed)
    Given a text rendering whose sha256 does not match PROVENANCE.md
    When the extractor runs
    Then it exits non-zero naming the expected and actual hashes
    And it writes no definition files

  Scenario: A topic missing a required subsection fails loudly
    Given extracted text where a topic has no Numerators subsection
    When the extractor runs
    Then it exits non-zero naming the topic and the missing subsection
    And it writes no partial file

  Scenario: A hand edit fails CI
    Given a definition file changed by hand
    When the definitions lock test runs
    Then it fails naming the file
