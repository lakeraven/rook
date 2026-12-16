# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# Taxonomies in the CRS v26.0 definitions (rook#232 amendment): only taxonomy
# names. Bracket content splits on ", " and " and "; a part is a name when it is
# capitalised and has two or more words; a hyphen that ended a printed line is
# rejoined. Acronyms, health-factor ids and "[Problem List only]" are not names.
class DefinitionsTaxonomiesTest < Minitest::Test
  include DefinitionsTestHelpers

  NOT_TAXONOMIES = [ "ER", "ETDRS", "NQF", "PCC", "Problem List only", "F003", "C004" ].freeze

  def all_clauses = committed_topics.flat_map { |topic| D.topic_clauses(topic) }

  def test_every_taxonomy_is_a_taxonomy_name
    all_clauses.each do |c|
      c["taxonomies"].each do |name|
        refute_includes NOT_TAXONOMIES, name, "#{c['id']}: #{name.inspect} is not a taxonomy name"
        assert_match D::TAXONOMY_NAME, name, "#{c['id']}: #{name.inspect}"
        assert_operator name.split(" ").size, :>=, 2, "#{c['id']}: #{name.inspect} has one word"
        [ ", ", " and ", "- " ].each do |joint|
          refute_includes name, joint, "#{c['id']}: #{name.inspect} holds #{joint.inspect}: split it or rejoin the hyphen"
        end
      end
    end
  end

  def test_a_bracket_listing_three_taxonomies_gives_three_entries
    clause = all_clauses.find { |c| c["text"].include?("[BGP BP MEASURED CPT, BGP") }
    assert clause, "no clause prints [BGP BP MEASURED CPT, BGP SYSTOLIC BP CPTS, BGP DIASTOLIC BP CPTS]"
    names = [ "BGP BP MEASURED CPT", "BGP SYSTOLIC BP CPTS", "BGP DIASTOLIC BP CPTS" ]
    names.each { |name| assert_includes clause["taxonomies"], name, clause["id"] }
    assert_equal names, clause["taxonomies"] & names, "#{clause['id']}: in printed order"
  end

  def test_a_bracket_joined_by_and_across_a_line_break_gives_two_entries
    clauses = all_clauses.select { |c| c["text"].include?("995.3 and BGP HX DRUG ALLERGY NEC]") }
    refute_empty clauses, "no clause prints [BGP ASA ALLERGY 995.0-\\n995.3 and BGP HX DRUG ALLERGY NEC]"
    clauses.each do |c|
      assert_includes c["taxonomies"], "BGP ASA ALLERGY 995.0-995.3", "#{c['id']}: the line-end hyphen is rejoined"
      assert_includes c["taxonomies"], "BGP HX DRUG ALLERGY NEC", c["id"]
    end
  end

  def test_the_expected_taxonomy_reading_rule
    assert_equal [ "BGP BP MEASURED CPT", "BGP SYSTOLIC BP CPTS", "BGP DIASTOLIC BP CPTS" ],
                 D.expected_taxonomies("[BGP BP MEASURED CPT, BGP SYSTOLIC BP CPTS, BGP DIASTOLIC BP CPTS]")
    assert_equal [ "BGP ASA ALLERGY 995.0-995.3", "BGP HX DRUG ALLERGY NEC" ],
                 D.expected_taxonomies("[BGP ASA ALLERGY 995.0- 995.3 and BGP HX DRUG ALLERGY NEC]")
    assert_empty D.expected_taxonomies("Emergency Room [ER], [ETDRS], [Problem List only], [F003], [C004], [>] 9")
  end
end
