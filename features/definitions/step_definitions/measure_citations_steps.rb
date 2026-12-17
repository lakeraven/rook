# frozen_string_literal: true

# Steps for features/definitions/measure_citations.feature (rook#235, ADR 0004).
# The code under test loads lazily (test/support/measure_citations.rb only requires rook), so a
# missing Rook::MeasureDefinition.implements or Rook::Definitions::CitationLint fails these
# scenarios by name without breaking other features' load. Fixture measure classes live in
# CitationLintFixtures, never in Rook::Crs::Measures.

require_relative "../../../test/support/measure_citations"

module MeasureCitationsWorld
  CITE_CHECK = "citation assertion failed"

  def cite_assert(condition, message)
    raise "#{CITE_CHECK}: #{message}" unless condition
  end

  def cite_require_api!
    problem = MeasureCitationsSpec.api_load_problem
    raise "#{CITE_CHECK}: #{problem}" if problem
  end

  def cite_findings_text = MeasureCitationsSpec.describe(Array(@cite_findings))

  def cite_findings_for(klass) = Array(@cite_findings).select { |f| f.measure_class.equal?(klass) }
end

World(MeasureCitationsWorld)

Given(/\A(\w+) implements "([^"]+)" verified against (\d+\.\d+)\z/) do |name, clause_id, release|
  cite_require_api!
  cite_assert Rook::Crs::Measures.const_defined?(name, false), "Rook::Crs::Measures::#{name} is not defined"
  @cite_class = Rook::Crs::Measures.const_get(name, false)
  declared = @cite_class.citations.map { |c| [ c.clause_id, c.release ] }
  cite_assert declared.include?([ clause_id, release ]),
              "#{@cite_class.name} does not declare #{clause_id} verified against #{release} (declares #{declared.inspect})"
  @cite_clause_id = clause_id
  @cite_lint_options = { program: MeasureCitationsSpec::PROGRAM }
end

Given("a measure class implements {string}") do |clause_id|
  cite_require_api!
  @cite_class = CitationLintFixtures[:MissingClause]
  cite_assert @cite_class.citations.map(&:clause_id) == [ clause_id ],
              "the fixture class does not declare exactly #{clause_id}"
  @cite_clause_id = clause_id
  @cite_lint_options = { program: MeasureCitationsSpec::PROGRAM, pinned: MeasureCitationsSpec::RELEASE }
end

Given("a measure class verified against release A") do
  cite_require_api!
  @cite_class = CitationLintFixtures[:ChangedCodes]
  citation = @cite_class.citations.first
  cite_assert citation && citation.release == MeasureCitationsSpec::RELEASE_A,
              "the fixture class is not verified against release A (#{MeasureCitationsSpec::RELEASE_A})"
  @cite_clause_id = citation.clause_id
end

Given("release B is pinned and that clause's codes differ") do
  spec = MeasureCitationsSpec
  a = spec.clauses(spec.load_release(spec.fixture_release_path(spec::RELEASE_A))).fetch(@cite_clause_id)
  b = spec.clauses(spec.load_release(spec.fixture_release_path(spec::RELEASE_B))).fetch(@cite_clause_id)
  cite_assert a["codes"] != b["codes"], "the fixture clause's codes are the same in A and B"
  @cite_lint_options = { program: spec::FIXTURE_PROGRAM, root: spec::FIXTURE_ROOT, pinned: spec::RELEASE_B }
end

Given("a measure class with no clause declarations") do
  cite_require_api!
  @cite_class = CitationLintFixtures[:Undeclared]
  cite_assert @cite_class.citations.empty?, "the fixture class declares clauses"
  @cite_lint_options = { program: MeasureCitationsSpec::PROGRAM, pinned: MeasureCitationsSpec::RELEASE }
end

When("the citation lint runs") do
  cite_require_api!
  @cite_findings = Rook::Definitions::CitationLint.new(**@cite_lint_options).call([ @cite_class ])
end

Then("it passes") do
  cite_assert @cite_findings.empty?, "the citation lint failed:\n#{cite_findings_text}"
end

Then("it fails naming the class and the missing clause") do
  findings = cite_findings_for(@cite_class)
  cite_assert !findings.empty?, "the citation lint passed a citation to a missing clause"
  cite_assert findings.any? { |f|
    f.clause_id == @cite_clause_id && f.message.include?(@cite_class.name) &&
      f.message.include?(@cite_clause_id) && f.message.include?("does not exist")
  }, "no finding names #{@cite_class.name} and the missing #{@cite_clause_id}:\n#{cite_findings_text}"
end

Then("it fails naming the class, the clause and the changed codes") do
  findings = cite_findings_for(@cite_class)
  cite_assert findings.size == 1, "expected one finding for #{@cite_class.name}, got:\n#{cite_findings_text}"
  message = findings.first.message
  [ @cite_class.name, @cite_clause_id, "codes", "CPT 3046F", "CPT 3047F" ].each do |part|
    cite_assert message.include?(part), "the finding does not name #{part}:\n#{message}"
  end
  cite_assert message.match?(/added[^;]*CPT 3046F/), "the finding does not list CPT 3046F as added:\n#{message}"
  cite_assert message.match?(/removed[^;]*CPT 3047F/), "the finding does not list CPT 3047F as removed:\n#{message}"
end

Then("it fails naming the class") do
  findings = cite_findings_for(@cite_class)
  cite_assert !findings.empty?, "the citation lint passed a measure class with no declarations"
  cite_assert findings.any? { |f| f.clause_id.nil? && f.message.include?(@cite_class.name) },
              "no finding names #{@cite_class.name}:\n#{cite_findings_text}"
end
