# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# Definition titles (rook#232 amendment, round 2). In a Definitions subsection a non-bullet
# line at the body margin with deeper text under it is a title, whatever its last character
# (R:1562 prints `Tdap Immunization:`); the id slug drops the colon. A margin line ending in
# `.` with deeper text under it is ambiguous, and the extractor raises.
class DefinitionsTitlesTest < Minitest::Test
  include DefinitionsTestHelpers

  ADULT = "adult-immunizations"

  def adult_definitions = committed_topic(ADULT)["definitions"]

  def code(label, value, through = nil) = { "label" => label, "code" => value, "through" => through }

  def test_a_title_ending_in_a_colon_is_a_definition
    tdap = clause(adult_definitions, "#{ADULT}#definition-tdap-immunization")
    assert_equal "2.3.2.5", tdap["section"]
    assert tdap["text"].start_with?("Tdap Immunization:"), "the title is kept as printed: #{tdap['text'][0, 60].inspect}"
    assert_includes tdap["codes"], code("Immunization (CVX) code", "115")
    assert_includes tdap["codes"], code("CPT", "90715")
    assert_nil D.trace_offense(tdap)
  end

  def test_the_definition_before_it_ends_where_tdap_immunization_begins
    combinations = clause(adult_definitions, "#{ADULT}#definition-age-appropriate-immunization-combinations")
    refute_includes combinations["text"], "Tdap Immunization:"
    values = combinations["codes"].map { |entry| entry["code"] }
    refute_includes values, "115", "CVX 115 belongs to Tdap Immunization"
    refute_includes values, "90715", "CPT 90715 belongs to Tdap Immunization"
  end

  # An independent scan of the rendering: the definition ids of every topic correspond
  # one-to-one, in order, to the margin titles printed in its Definitions subsection.
  def test_definition_ids_match_the_printed_margin_titles_of_every_topic
    D::TOPICS.each do |section, title, _|
      slug = D.slug(title)
      expected = D.printed_definition_titles(section).map { |printed| "#{slug}#definition-#{D.slug(printed)}" }
      refute_empty expected, "#{section}: the scan found no definition titles"
      actual = committed_topic(slug)["definitions"].map { |c| c["id"] }
      assert_equal expected, actual, "#{section} #{title}: definition ids against the printed margin titles"
    end
  end

  def test_the_title_scan_sees_tdap_immunization
    titles = D.printed_definition_titles("2.3.2")
    assert_includes titles, "Tdap Immunization:"
    assert_equal titles.index("Age-appropriate Immunization Combinations") + 1, titles.index("Tdap Immunization:")
  end

  def test_a_margin_line_ending_in_a_full_stop_over_deeper_text_fails_naming_the_subsection
    assert_tampered_extraction_fails(naming: /2\.3\.2\.5/) do |text|
      D.tamper(text, "          Tdap Contraindication\n", "          Tdap Contraindication.\n")
    end
  end
end
