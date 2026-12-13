@harness
Feature: Source renderings carry no staff names

  Owner and contact lines are omitted by a reviewed allow-list
  (docs/measures/evidence/contact_omissions.json): each omitted line is named by
  its number and the sha256 of its raw text, so nothing else can be replaced.

  Scenario: The committed v26 rendering has no owner or contact lines
    When the name lint runs over docs/measures/evidence
    Then no line is an Owner or Contact line other than the omission marker

  Scenario: Re-rendering is reproducible
    Given the PDF whose sha256 is recorded in PROVENANCE.md
    When pdftotext and the omission step run
    Then the result's sha256 equals the one recorded

  Scenario: A name line that slips in fails (fail closed)
    Given an extract whose listed Owner line names a person
    When the name lint runs
    Then it fails naming the file and line

  Scenario: A hash mismatch refuses
    Given a rendering whose listed Owner line is not the reviewed one
    When the omission step runs
    Then it refuses naming the line and returns nothing

  Scenario: A mis-anchored list refuses rather than wipe measure text
    Given a rendering whose list lands one line too low, on the closing heading
    When the omission step runs
    Then it refuses naming the line and returns nothing
    And no measure text is replaced
