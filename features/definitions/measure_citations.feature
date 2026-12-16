@definitions
Feature: Measure code cites definition clauses

  ADR 0004 (rook#235). Each Rook::Crs::Measures class declares the CRS definition clause
  ids it implements and the release it was verified against. A citation lint checks each
  declaration against the definitions as data, so a clause that changes in a new release
  cannot silently keep claiming parity. The "newer release" scenario uses synthetic fixture
  definition sets (test/fixtures/definitions/citation_lint/), not a real release.

  Scenario: A valid citation passes
    Given PoorGlycemicControl implements "diabetes-glycemic-control#numerator-2" verified against 26.0
    When the citation lint runs
    Then it passes

  Scenario: A population criterion citation passes
    Given DepressionScreening implements "populations#criterion-1.2.3.1-1" verified against 26.0
    When the citation lint runs
    Then it passes

  Scenario: A citation to a missing clause fails (fail closed)
    Given a measure class implements "diabetes-glycemic-control#numerator-9"
    When the citation lint runs
    Then it fails naming the class and the missing clause

  Scenario: A clause that changed in a newer release forces re-verification
    Given a measure class verified against release A
    And release B is pinned and that clause's codes differ
    When the citation lint runs
    Then it fails naming the class, the clause and the changed codes

  Scenario: An undeclared measure fails
    Given a measure class with no clause declarations
    When the citation lint runs
    Then it fails naming the class
