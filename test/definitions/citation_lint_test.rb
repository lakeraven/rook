# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "json"
require "minitest/mock"
require "tmpdir"
require_relative "../support/measure_citations"

# rook#235 (ADR 0004): a measure class declares the CRS definition clause ids it implements and
# the release it was verified against; Rook::Definitions::CitationLint checks each declaration
# against the definitions as data and reports every problem it finds. The fixture definition
# sets (test/fixtures/definitions/citation_lint/fixture-crs/{1.0,2.0}.json) are synthetic.
class CitationLintTest < Minitest::Test
  S = MeasureCitationsSpec
  X = CitationLintFixtures
  FM = "fixture-measure"

  def setup
    problem = S.api_load_problem
    flunk problem if problem
  end

  def lint(...) = S.lint(...)

  def run_lint(name, pinned:, **options)
    lint(pinned: pinned, **options).call([ X[name] ])
  end

  def assert_one_finding(findings, klass, clause_id)
    assert_equal 1, findings.size, "expected one finding, got:\n#{S.describe(findings)}"
    finding = findings.first
    assert_same klass, finding.measure_class
    assert_equal clause_id, finding.clause_id
    assert_includes finding.message, klass.name
    assert_includes finding.message, clause_id
    finding
  end

  def assert_no_findings(findings)
    assert_equal [], findings.map(&:message), "expected no findings, got:\n#{S.describe(findings)}"
  end

  # --- implements / citations --------------------------------------------------

  def test_implements_records_citations_in_declaration_order
    klass = Class.new(Rook::MeasureDefinition) do
      implements "synthetic-topic#numerator-2", release: "26.0"
      implements "synthetic-topic#denominator-1", release: "25.0"
    end
    citations = klass.citations
    assert_kind_of Array, citations
    assert_predicate citations, :frozen?
    assert(citations.all?(Rook::MeasureDefinition::Citation))
    assert_equal %w[synthetic-topic#numerator-2 synthetic-topic#denominator-1], citations.map(&:clause_id)
    assert_equal %w[26.0 25.0], citations.map(&:release)
    citations.each do |citation|
      assert_kind_of String, citation.clause_id
      assert_kind_of String, citation.release
    end
  end

  def test_citations_are_values
    one = Class.new(Rook::MeasureDefinition) { implements "synthetic-topic#numerator-1", release: "26.0" }
    two = Class.new(Rook::MeasureDefinition) { implements "synthetic-topic#numerator-1", release: "26.0" }
    other = Class.new(Rook::MeasureDefinition) { implements "synthetic-topic#numerator-1", release: "27.0" }
    assert_equal one.citations.first, two.citations.first
    assert_equal 1, (one.citations + two.citations).uniq.size
    refute_equal one.citations.first, other.citations.first
  end

  def test_declarations_belong_to_the_declaring_class
    parent = Class.new(Rook::MeasureDefinition) { implements "synthetic-topic#numerator-1", release: "26.0" }
    child = Class.new(parent)
    assert_equal [], child.citations
    assert_equal 1, parent.citations.size
    child.implements "synthetic-topic#numerator-2", release: "26.0"
    assert_equal %w[synthetic-topic#numerator-1], parent.citations.map(&:clause_id)
    assert_equal %w[synthetic-topic#numerator-2], child.citations.map(&:clause_id)
    assert_equal [], Rook::MeasureDefinition.citations
  end

  def test_a_clause_id_not_shaped_slug_hash_part_is_refused
    [
      "diabetes-glycemic-control", "Diabetes#numerator-2", "synthetic#", "#numerator-2", "a#b#c",
      "synthetic--topic#numerator-1", "synthetic-topic#numerator-", "synthetic topic#numerator-1",
      "synthetic-topic#numerator_1", " synthetic-topic#numerator-1", "synthetic-topic#numerator-1\n", ""
    ].each do |bad|
      klass = Class.new(Rook::MeasureDefinition)
      assert_raises(ArgumentError, "#{bad.inspect} must be refused") { klass.implements(bad, release: "26.0") }
    end
  end

  def test_a_release_not_shaped_major_minor_is_refused
    [ "26", "26.0.1", "v26.0", " 26.0", "26.0\n", "26.x", "" ].each do |bad|
      klass = Class.new(Rook::MeasureDefinition)
      assert_raises(ArgumentError, "release #{bad.inspect} must be refused") do
        klass.implements("synthetic-topic#numerator-1", release: bad)
      end
    end
  end

  def test_a_non_string_is_refused
    klass = Class.new(Rook::MeasureDefinition)
    assert_raises(ArgumentError) { klass.implements(:"synthetic-topic#numerator-1", release: "26.0") }
    assert_raises(ArgumentError) { klass.implements(nil, release: "26.0") }
    assert_raises(ArgumentError) { klass.implements("synthetic-topic#numerator-1", release: 26.0) }
    assert_raises(ArgumentError) { klass.implements("synthetic-topic#numerator-1", release: nil) }
  end

  def test_the_same_clause_id_twice_on_one_class_is_refused
    klass = Class.new(Rook::MeasureDefinition) { implements "synthetic-topic#numerator-1", release: "26.0" }
    assert_raises(ArgumentError) { klass.implements("synthetic-topic#numerator-1", release: "26.0") }
    assert_raises(ArgumentError) { klass.implements("synthetic-topic#numerator-1", release: "25.0") }
    assert_equal 1, klass.citations.size
  end

  # --- (a) no declarations -------------------------------------------------------

  def test_a_class_with_no_declarations_fails_naming_the_class
    klass = X[:Undeclared]
    findings = lint(pinned: S::RELEASE_A).call([ klass ])
    assert_equal 1, findings.size, S.describe(findings)
    finding = findings.first
    assert_same klass, finding.measure_class
    assert_nil finding.clause_id
    assert_kind_of String, finding.message
    assert_includes finding.message, "CitationLintFixtures::Undeclared"
    assert_includes finding.message, "no clause declarations"
    assert_equal finding.message, finding.to_s
  end

  # --- (b) declared release missing or unreadable -------------------------------

  def test_a_declared_release_with_no_file_fails_closed
    finding = assert_one_finding(run_lint(:MissingRelease, pinned: S::RELEASE_B), X[:MissingRelease], "#{FM}#numerator-1")
    assert_includes finding.message, "1.5"
  end

  def test_an_unreadable_declared_release_fails_closed
    Dir.mktmpdir("rook-citation-lint-") do |root|
      FileUtils.mkdir_p(File.join(root, S::FIXTURE_PROGRAM))
      File.write(File.join(root, S::FIXTURE_PROGRAM, "#{S::RELEASE_A}.json"), "{ not json")
      findings = run_lint(:ChangedCodes, pinned: S::RELEASE_A, root: root)
      finding = assert_one_finding(findings, X[:ChangedCodes], "#{FM}#numerator-1")
      assert_includes finding.message, S::RELEASE_A
    end
  end

  # --- (c) declared release newer than pinned -----------------------------------

  def test_a_declared_release_newer_than_the_pinned_release_fails
    findings = run_lint(:NewerThanPinned, pinned: S::RELEASE_A)
    finding = assert_one_finding(findings, X[:NewerThanPinned], "#{FM}#numerator-1")
    assert_includes finding.message, S::RELEASE_B
    assert_includes finding.message, S::RELEASE_A
  end

  # --- (d) clause absent from the declared release ------------------------------

  def test_a_clause_absent_from_the_declared_release_fails
    findings = run_lint(:FixtureMissingClause, pinned: S::RELEASE_A)
    finding = assert_one_finding(findings, X[:FixtureMissingClause], "#{FM}#numerator-9")
    assert_includes finding.message, S::RELEASE_A
    assert_includes finding.message, "does not exist"
  end

  def test_a_clause_absent_from_the_real_26_0_release_fails
    findings = lint(program: S::PROGRAM, root: S::DEFINITIONS_ROOT, pinned: "26.0").call([ X[:MissingClause] ])
    finding = assert_one_finding(findings, X[:MissingClause], "diabetes-glycemic-control#numerator-9")
    assert_includes finding.message, "26.0"
    assert_includes finding.message, "does not exist"
  end

  # --- (e) declared release older than pinned -----------------------------------

  def test_a_clause_removed_in_the_pinned_release_fails
    findings = run_lint(:RemovedInPinned, pinned: S::RELEASE_B)
    finding = assert_one_finding(findings, X[:RemovedInPinned], "#{FM}#definition-removed")
    assert_includes finding.message, S::RELEASE_B
    assert_includes finding.message, "does not exist in pinned release"
  end

  def test_changed_codes_fail_listing_the_codes_added_and_removed
    findings = run_lint(:ChangedCodes, pinned: S::RELEASE_B)
    message = assert_one_finding(findings, X[:ChangedCodes], "#{FM}#numerator-1").message
    assert_includes message, S::RELEASE_A
    assert_includes message, S::RELEASE_B
    assert_match(/\bcodes\b/, message)
    assert_match(/added[^;]*CPT 3046F/, message)
    assert_match(/added[^;]*CPT 9000F through 9003F/, message)
    assert_match(/removed[^;]*CPT 3047F/, message)
    assert_match(/removed[^;]*CPT 9000F through 9002F/, message)
    refute_match(/added[^;]*CPT 3047F/, message)
    refute_match(/\b(text|marker|taxonomies)\b/, message)
  end

  def test_changed_text_fails_with_the_old_and_new_text
    findings = run_lint(:ChangedText, pinned: S::RELEASE_B)
    message = assert_one_finding(findings, X[:ChangedText], "#{FM}#numerator-2").message
    assert_includes message, S::RELEASE_A
    assert_includes message, S::RELEASE_B
    assert_match(/\btext\b/, message)
    assert_includes message, "Patients with a fixture value below 5.".inspect
    assert_includes message, "Patients with a fixture value below 6.".inspect
    refute_match(/\b(codes|marker|taxonomies)\b/, message)
  end

  def test_a_changed_marker_fails_with_the_old_and_new_marker
    findings = run_lint(:ChangedMarker, pinned: S::RELEASE_B)
    message = assert_one_finding(findings, X[:ChangedMarker], "#{FM}#numerator-3").message
    assert_match(/\bmarker\b/, message)
    assert_includes message, nil.inspect
    assert_includes message, "GPRA".inspect
    refute_match(/\b(codes|text|taxonomies)\b/, message)
  end

  def test_changed_taxonomies_fail_listing_the_names_added_and_removed
    findings = run_lint(:ChangedTaxonomies, pinned: S::RELEASE_B)
    message = assert_one_finding(findings, X[:ChangedTaxonomies], "#{FM}#definition-taxonomy").message
    assert_match(/\btaxonomies\b/, message)
    assert_match(/added[^;]*FIXTURE TAX THREE/, message)
    assert_match(/removed[^;]*FIXTURE TAX TWO/, message)
    refute_match(/(added|removed)[^;]*FIXTURE TAX ONE/, message)
    refute_match(/\b(codes|text|marker)\b/, message)
  end

  def test_several_changed_fields_of_one_clause_are_one_finding_naming_each_field
    findings = run_lint(:ChangedSeveral, pinned: S::RELEASE_B)
    message = assert_one_finding(findings, X[:ChangedSeveral], "#{FM}#definition-multi").message
    assert_match(/\btext\b/, message)
    assert_match(/\bcodes\b/, message)
    assert_match(/added[^;]*LOINC 22222-2/, message)
    assert_includes message, "Fixture screening with a fixture tool.".inspect
    assert_includes message, "Fixture screening with a revised fixture tool.".inspect
  end

  def test_a_change_of_section_page_or_pdf_page_alone_is_not_a_finding
    assert_no_findings run_lint(:MovedOnly, pinned: S::RELEASE_B)
  end

  def test_an_identical_clause_in_the_pinned_release_is_not_a_finding
    assert_no_findings run_lint(:Unchanged, pinned: S::RELEASE_B)
  end

  # --- (f) declared release equal to pinned -------------------------------------

  def test_a_present_clause_in_the_pinned_release_passes
    assert_no_findings run_lint(:ChangedCodes, pinned: S::RELEASE_A)
    assert_no_findings run_lint(:NewerThanPinned, pinned: S::RELEASE_B)
  end

  def test_clauses_are_found_in_every_part_of_a_topic_and_in_the_population_criteria
    assert_no_findings run_lint(:EveryLocation, pinned: S::RELEASE_A)
    assert_no_findings run_lint(:EveryLocation, pinned: S::RELEASE_B)
  end

  # --- every problem is reported ------------------------------------------------

  def test_every_problem_is_reported_together
    classes = [ X[:Tangled], X[:Undeclared], X[:Unchanged] ]
    findings = lint(pinned: S::RELEASE_B).call(classes)
    pairs = findings.map { |f| [ f.measure_class, f.clause_id ] }
    expected = [
      [ X[:Tangled], "#{FM}#numerator-1" ],
      [ X[:Tangled], "#{FM}#numerator-9" ],
      [ X[:Tangled], "#{FM}#definition-removed" ],
      [ X[:Undeclared], nil ]
    ]
    expected.each do |pair|
      assert_includes pairs, pair, "missing a finding for #{pair.inspect}:\n#{S.describe(findings)}"
    end
    assert_equal pairs.uniq, pairs, "one finding per problem:\n#{S.describe(findings)}"
    refute(pairs.any? { |klass, _| klass == X[:Unchanged] }, S.describe(findings))
  end

  # --- the pinned release -------------------------------------------------------

  def test_the_default_pinned_release_is_the_highest_committed_release_of_the_program
    lint = S.lint(program: S::PROGRAM, root: S::DEFINITIONS_ROOT)
    assert_no_findings lint.call([ X[:RealCited] ])
  end

  def test_the_default_pinned_release_compares_releases_as_versions
    Dir.mktmpdir("rook-citation-lint-") do |root|
      dir = File.join(root, S::FIXTURE_PROGRAM)
      FileUtils.mkdir_p(dir)
      FileUtils.cp(S.fixture_release_path(S::RELEASE_B), File.join(dir, "2.0.json"))
      ten = S.load_release(S.fixture_release_path(S::RELEASE_B)).merge("release" => "10.0")
      File.write(File.join(dir, "10.0.json"), JSON.pretty_generate(ten))
      committed = [ [ S::FIXTURE_PROGRAM, "10.0" ], [ S::FIXTURE_PROGRAM, "2.0" ], [ "another-program", "99.0" ] ]
      Rook::Definitions::Extract.stub(:committed, committed) do
        assert_no_findings S.lint(root: root).call([ X[:TenRelease] ])
      end
    end
  end

  def test_with_no_committed_release_of_the_program_the_lint_raises
    [ [], [ [ "another-program", "1.0" ] ] ].each do |committed|
      Rook::Definitions::Extract.stub(:committed, committed) do
        lint = S.lint
        assert_raises(Rook::Definitions::ExtractionError) { lint.call([ X[:ChangedCodes] ]) }
      end
    end
  end

  def test_an_explicit_pinned_release_is_used_as_given
    Rook::Definitions::Extract.stub(:committed, []) do
      assert_no_findings S.lint(pinned: S::RELEASE_A).call([ X[:ChangedCodes] ])
    end
  end
end
