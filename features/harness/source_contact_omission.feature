@harness
Feature: Source renderings carry no staff names

  Scenario: The committed v26 rendering has no owner or contact lines
    When the name lint runs over docs/measures/evidence
    Then no line is an Owner or Contact line other than the omission marker

  Scenario: Re-rendering is reproducible
    Given the PDF whose sha256 is recorded in PROVENANCE.md
    When pdftotext and the omission step run
    Then the result's sha256 equals the one recorded

  Scenario: A name line that slips in fails (fail closed)
    Given an extract with an Owner line that names a person
    When the name lint runs
    Then it fails naming the file and line

  Scenario: A name after a page remnant fails (fail closed)
    Given an extract with an Owner name after a blank line and a page remnant
    When the name lint runs
    Then it fails naming the file and line

  Scenario: A second name after a blank line fails (fail closed)
    Given an extract with a second Owner name after a blank line
    When the name lint runs
    Then it fails naming the file and line

  Scenario: A name in the page-title column fails (fail closed)
    Given an extract with an Owner name in the page-title column
    When the name lint runs
    Then it fails naming the file and line

  Scenario: A name introduced by prose fails (fail closed)
    Given an extract with a name introduced by a line of prose
    When the name lint runs
    Then it fails naming the file and line
