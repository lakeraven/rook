# frozen_string_literal: true

require "test_helper"
require_relative "../support/measure_citations"

# rook#235 (ADR 0004): every CRS measure class declares the clause ids of the committed CRS 26.0
# definitions it implements, verified against release 26.0, and the citation lint over the real
# classes, against the committed definitions/ and the default pinned release, is clean.
class MeasureCitationsTest < Minitest::Test
  S = MeasureCitationsSpec

  def require_api!
    problem = S.api_load_problem
    flunk problem if problem
  end

  def measure_class(name) = Rook::Crs::Measures.const_get(name, false)

  def test_measure_classes_are_the_measure_definition_subclasses_sorted_by_name
    require_api!
    classes = Rook::Crs::Measures.measure_classes
    expected = S::MEASURE_CLASS_NAMES.map { |name| measure_class(name) }.sort_by(&:name)
    assert_equal expected, classes
    assert(classes.all? { |klass| klass.is_a?(Class) && klass < Rook::MeasureDefinition })
    refute_includes classes, Rook::Crs::Measures::UserPopDiabetic
    refute_includes classes, Rook::Crs::Measures::DentalGapReason
  end

  def test_test_only_measure_classes_do_not_leak_into_the_measures
    require_api!
    fixtures = CitationLintFixtures.all
    classes = Rook::Crs::Measures.measure_classes
    fixtures.each { |klass| refute_includes classes, klass }
    assert_equal S::MEASURE_CLASS_NAMES.sort, classes.map { |klass| klass.name.split("::").last }.sort
  end

  def test_every_measure_class_declares_its_clause_ids_against_26_0
    require_api!
    S::REAL_CITATIONS.each do |name, clause_ids|
      citations = measure_class(name).citations
      declared = citations.map { |c| [ c.clause_id, c.release ] }
      clause_ids.each do |clause_id|
        assert_includes declared, [ clause_id, S::RELEASE ],
                        "#{name} must declare #{clause_id} verified against #{S::RELEASE}"
      end
    end
  end

  def test_every_measure_class_is_covered_by_the_expected_citations
    require_api!
    assert_equal S::MEASURE_CLASS_NAMES.sort, S::REAL_CITATIONS.keys.sort
    Rook::Crs::Measures.measure_classes.each do |klass|
      refute_empty klass.citations, "#{klass.name} declares no clauses"
    end
  end

  def test_every_expected_clause_id_exists_in_the_committed_26_0_release
    ids = S.clause_ids(S::RELEASE_JSON)
    S::REAL_CITATIONS.each do |name, clause_ids|
      clause_ids.each { |id| assert_includes ids, id, "#{name}: #{id} is not a clause of #{S::RELEASE}" }
    end
  end

  def test_the_citation_lint_over_the_measure_classes_is_clean
    require_api!
    lint = Rook::Definitions::CitationLint.new(program: S::PROGRAM)
    findings = lint.call(Rook::Crs::Measures.measure_classes)
    assert_empty findings, "citation lint findings:\n#{S.describe(findings)}"
  end
end
