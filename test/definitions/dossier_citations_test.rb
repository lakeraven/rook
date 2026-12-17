# frozen_string_literal: true

require "test_helper"
require_relative "../support/measure_citations"

# rook#235 (ADR 0004): the dossiers in docs/measures/ (top level, not evidence/) cite clause ids,
# backticked (`slug#part`), alongside section numbers. Every clause id a measure class declares
# is cited in at least one dossier, and every cited clause id resolves in the committed CRS 26.0
# definitions.
class DossierCitationsTest < Minitest::Test
  S = MeasureCitationsSpec

  def cited_ids
    S.dossiers.to_h { |path| [ path, S.backticked_clause_ids(path) ] }
  end

  def uncited(clause_ids)
    all = cited_ids.values.flatten
    clause_ids.uniq.reject { |id| all.include?(id) }
  end

  def test_the_dossiers_are_the_top_level_markdown_files
    refute_empty S.dossiers
    S.dossiers.each { |path| assert_equal S::DOSSIER_DIR, File.dirname(path) }
  end

  def test_every_expected_clause_id_is_cited_in_a_dossier
    missing = uncited(S::REAL_CITATIONS.values.flatten)
    assert_empty missing, "clause ids cited in no docs/measures/*.md dossier (as `slug#part`):\n  #{missing.join("\n  ")}"
  end

  def test_every_declared_clause_id_is_cited_in_a_dossier
    problem = S.api_load_problem
    flunk problem if problem
    declared = Rook::Crs::Measures.measure_classes.flat_map { |klass| klass.citations.map(&:clause_id) }
    refute_empty declared, "no measure class declares a clause id"
    missing = uncited(declared)
    assert_empty missing, "declared clause ids cited in no docs/measures/*.md dossier:\n  #{missing.join("\n  ")}"
  end

  def test_every_clause_id_cited_in_a_dossier_resolves_in_26_0
    known = S.clause_ids(S::RELEASE_JSON)
    cited = cited_ids
    refute_empty cited.values.flatten, "no docs/measures/*.md dossier cites a clause id"
    unresolved = cited.flat_map do |path, ids|
      ids.reject { |id| known.include?(id) }.map { |id| "#{File.basename(path)}: #{id}" }
    end
    assert_empty unresolved, "dossier clause ids that do not resolve in #{S::RELEASE}:\n  #{unresolved.join("\n  ")}"
  end
end
