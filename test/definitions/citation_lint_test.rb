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

  # A deep copy of a fixture release's data, to change and write under a tmpdir.
  def fixture_data(release) = S.load_release(S.fixture_release_path(release))

  def fixture_topic(data) = data.fetch("topics").first

  # Writes <root>/fixture-crs/<release>.json: a Hash or Array as JSON, a String as is.
  def write_release(root, release, content)
    dir = File.join(root, S::FIXTURE_PROGRAM)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "#{release}.json"), content.is_a?(String) ? content : JSON.pretty_generate(content))
  end

  # Runs the lint over `name` with release A (and B, when given) written under a tmpdir.
  def lint_with_releases(name, pinned:, a:, b: nil)
    Dir.mktmpdir("rook-citation-lint-") do |root|
      write_release(root, S::RELEASE_A, a)
      write_release(root, S::RELEASE_B, b) if b
      run_lint(name, pinned: pinned, root: root)
    end
  end

  # One finding naming the class, the clause and the release, for a release file that cannot be
  # used (fail closed), whatever else the file holds.
  def assert_unusable(findings, name, clause_id, release, word = nil)
    finding = assert_one_finding(findings, X[name], clause_id)
    assert_includes finding.message, release
    assert_includes finding.message, word if word
    finding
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

  def test_a_clause_id_whose_part_has_single_dots_is_accepted
    [
      "populations#criterion-1.2.3.1-1", "populations#criterion-1.2.1-2", "synthetic-topic#criterion-1.2-3",
      "a#b.c", "a#b.c-d.e"
    ].each do |good|
      klass = Class.new(Rook::MeasureDefinition)
      klass.implements(good, release: "26.0")
      assert_equal [ good ], klass.citations.map(&:clause_id), "#{good.inspect} must be accepted"
    end
  end

  def test_a_clause_id_with_a_misplaced_dot_is_refused
    [ "a#b..c", "a#b.", "a#.b", "a#b.-c", "a#b-.c", "a.b#c", "a#b.c.", "populations#criterion-1.2.3.1-" ].each do |bad|
      klass = Class.new(Rook::MeasureDefinition)
      assert_raises(ArgumentError, "#{bad.inspect} must be refused") { klass.implements(bad, release: "26.0") }
    end
  end

  def test_every_clause_id_of_the_committed_26_0_release_can_be_declared
    ids = S.clause_ids(S::RELEASE_JSON)
    refute_empty ids
    ids.each do |id|
      assert_match S::CLAUSE_ID, id
      klass = Class.new(Rook::MeasureDefinition)
      klass.implements(id, release: S::RELEASE)
      assert_equal [ id ], klass.citations.map(&:clause_id)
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

  # --- (b') a release file that cannot be used (fail closed) ---------------------

  def test_a_duplicated_cited_clause_id_in_the_declared_release_fails_closed
    a = fixture_data(S::RELEASE_A)
    numerators = fixture_topic(a)["numerators"]
    numerators << numerators.first.dup
    findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_A, a: a)
    assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_A, "duplicate")
  end

  def test_any_duplicated_clause_id_in_the_declared_release_fails_closed
    a = fixture_data(S::RELEASE_A)
    topic = fixture_topic(a)
    topic["notes"] << topic["denominators"].first.dup
    findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_A, a: a)
    assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_A, "duplicate")
  end

  def test_a_duplicated_population_criterion_id_fails_closed
    a = fixture_data(S::RELEASE_A)
    criteria = a.dig("populations", "criteria")
    criteria << criteria.first.dup
    findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_A, a: a)
    assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_A, "duplicate")
  end

  def test_a_changed_first_copy_of_a_duplicated_clause_in_the_pinned_release_fails_closed
    a = fixture_data(S::RELEASE_A)
    b = fixture_data(S::RELEASE_A).merge("release" => S::RELEASE_B)
    numerators = fixture_topic(b)["numerators"]
    changed = numerators.first.merge("codes" => [ { "label" => "CPT", "code" => "3046F", "through" => nil } ])
    numerators.unshift(changed)
    findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_B, a: a, b: b)
    assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_B, "duplicate")
  end

  def test_a_duplicate_in_the_pinned_release_fails_every_declaration_that_reads_it
    b = fixture_data(S::RELEASE_B)
    fixture_topic(b)["patient_lists"] << fixture_topic(b)["target"].dup
    findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_B, a: fixture_data(S::RELEASE_A), b: b)
    assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_B, "duplicate")
  end

  def test_each_declaration_reading_a_file_with_a_duplicate_gets_one_finding
    a = fixture_data(S::RELEASE_A)
    fixture_topic(a)["numerators"] << fixture_topic(a)["numerators"].last.dup
    findings = lint_with_releases(:EveryLocation, pinned: S::RELEASE_A, a: a)
    klass = X[:EveryLocation]
    expected = klass.citations.map(&:clause_id)
    assert_equal expected, findings.map(&:clause_id), S.describe(findings)
    findings.each do |finding|
      assert_same klass, finding.measure_class
      [ klass.name, finding.clause_id, S::RELEASE_A, "duplicate" ].each { |part| assert_includes finding.message, part }
    end
  end

  def test_a_release_file_whose_release_does_not_match_its_path_fails_closed
    a = fixture_data(S::RELEASE_A).merge("release" => S::RELEASE_B)
    findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_A, a: a)
    assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_A, "mismatch")
  end

  def test_a_release_file_whose_program_does_not_match_its_path_fails_closed
    a = fixture_data(S::RELEASE_A).merge("program" => "another-fixture-crs")
    findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_A, a: a)
    assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_A, "mismatch")
  end

  def test_a_pinned_release_file_whose_release_does_not_match_its_path_fails_closed
    b = fixture_data(S::RELEASE_A)
    findings = lint_with_releases(:Unchanged, pinned: S::RELEASE_B, a: fixture_data(S::RELEASE_A), b: b)
    assert_unusable(findings, :Unchanged, "#{FM}#denominator-1", S::RELEASE_B, "mismatch")
  end

  def test_a_release_file_whose_kind_is_not_release_fails_closed
    [ "topic", nil ].each do |kind|
      a = fixture_data(S::RELEASE_A).merge("kind" => kind)
      findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_A, a: a)
      assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_A)
    end
  end

  # Changes the first topic of a release's data in place and returns the data.
  def self.topic_change = ->(change) { ->(data) { data.tap { change.call(data["topics"].first) } } }

  MALFORMED = {
    "top-level array" => ->(_data) { [] },
    "top-level null" => ->(_data) { "null" },
    "topics an object" => ->(data) { data.merge("topics" => { "fixture-measure" => data["topics"].first }) },
    "a topic not an object" => ->(data) { data.merge("topics" => data["topics"] + [ "not a topic" ]) },
    "a clause list an object" => topic_change.call(->(topic) { topic["notes"] = topic["notes"].first }),
    "a clause list a string" => topic_change.call(->(topic) { topic["patient_lists"] = "not a list" }),
    "population criteria an object" => ->(data) { data.merge("populations" => { "criteria" => {} }) },
    "a clause not an object" => topic_change.call(->(topic) { topic["notes"] << "not a clause" }),
    "a single clause not an object" => topic_change.call(->(topic) { topic["target"] = "not a clause" }),
    "a clause without an id" => topic_change.call(->(topic) { topic["notes"] << { "text" => "no id" } }),
    "a clause with a non-String id" => topic_change.call(->(topic) { topic["notes"] << { "id" => 7 } })
  }.freeze

  def test_a_malformed_declared_release_fails_closed_with_one_finding
    MALFORMED.each do |shape, malform|
      findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_A, a: malform.call(fixture_data(S::RELEASE_A)))
      finding = assert_unusable(findings, :ChangedCodes, "#{FM}#numerator-1", S::RELEASE_A)
      refute_empty finding.message, shape
    rescue StandardError => e
      flunk "#{shape}: the lint raised #{e.class}: #{e.message}"
    end
  end

  def test_a_malformed_pinned_release_fails_closed_with_one_finding
    MALFORMED.each do |shape, malform|
      b = malform.call(fixture_data(S::RELEASE_B))
      findings = lint_with_releases(:Unchanged, pinned: S::RELEASE_B, a: fixture_data(S::RELEASE_A), b: b)
      finding = assert_unusable(findings, :Unchanged, "#{FM}#denominator-1", S::RELEASE_B)
      refute_empty finding.message, shape
    rescue StandardError => e
      flunk "#{shape}: the lint raised #{e.class}: #{e.message}"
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

  def test_a_removal_only_codes_change_names_no_empty_added_list
    a = fixture_data(S::RELEASE_A)
    b = fixture_data(S::RELEASE_A).merge("release" => S::RELEASE_B)
    numerator = fixture_topic(b)["numerators"].first
    numerator["codes"] = numerator["codes"].first(1)
    findings = lint_with_releases(:ChangedCodes, pinned: S::RELEASE_B, a: a, b: b)
    message = assert_one_finding(findings, X[:ChangedCodes], "#{FM}#numerator-1").message
    assert_match(/\bcodes\b/, message)
    assert_match(/removed[^;]*CPT 9000F through 9002F/, message)
    assert_includes message, "removed"
    refute_includes message, "added"
  end

  def test_an_addition_only_taxonomies_change_names_no_empty_removed_list
    a = fixture_data(S::RELEASE_A)
    b = fixture_data(S::RELEASE_A).merge("release" => S::RELEASE_B)
    fixture_topic(b)["definitions"].first["taxonomies"] << "FIXTURE TAX THREE"
    findings = lint_with_releases(:ChangedTaxonomies, pinned: S::RELEASE_B, a: a, b: b)
    message = assert_one_finding(findings, X[:ChangedTaxonomies], "#{FM}#definition-taxonomy").message
    assert_match(/\btaxonomies\b/, message)
    assert_match(/added[^;]*FIXTURE TAX THREE/, message)
    refute_includes message, "removed"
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
