# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# Fail closed on a malformed rendering (rook#232 amendment, round 2). Each fixture is the
# committed rendering with one change, pinned by a re-hashed PROVENANCE.md copy, so the hash
# check passes and the structure check must raise, naming where, and write nothing.
class DefinitionsFailClosedTest < Minitest::Test
  include DefinitionsTestHelpers

  # A message names a page when it holds its folio or its pdf_page as a whole number.
  def page_pattern(line_pattern)
    folio, pdf_page = D.line_location(line_pattern)
    /(?<![\d.])(?:#{folio}|#{pdf_page})(?![\d.])/
  end

  # Footnotes: a block is accepted only after the page's last body line, running to the
  # footer, numbered on from the document's sequence, each number referenced in the body
  # text before it directly after a word.
  def test_a_footnote_number_inside_the_body_fails_naming_the_page
    assert_tampered_extraction_fails(naming: [ /footnote/i, page_pattern(/\A {10}Td Contraindication\z/) ]) do |text|
      D.tamper(text, "          Td Contraindication\n", "3\n          Td Contraindication\n")
    end
  end

  def test_an_unreferenced_out_of_sequence_footnote_fails_naming_the_page
    line = "            have a result, the last test done on the visit will be used.\n"
    location = page_pattern(/\A {12}have a result, the last test done on the visit will be used\.\z/)
    assert_tampered_extraction_fails(naming: [ /footnote/i, location ]) do |text|
      D.tamper(text, line, "#{line} 12\n")
    end
  end

  # The same footnote with text: it is out of sequence (the document's first footnote is 1)
  # and nothing on the page or before it references 12, so it is refused, not kept as a note.
  def test_an_unreferenced_out_of_sequence_footnote_with_text_fails_naming_the_page
    line = "            have a result, the last test done on the visit will be used.\n"
    location = page_pattern(/\A {12}have a result, the last test done on the visit will be used\.\z/)
    assert_tampered_extraction_fails(naming: [ /footnote/i, location ]) do |text|
      D.tamper(text, line, "#{line} 12\n    Ibid.\n")
    end
  end

  # --- Amendment, round 3: a footnote is referenced on its own page ------------
  #
  # Footnote N must be referenced on the page where it is printed, by a bare token N that
  # directly follows a word or `)` (or, inside a labelled code run, a code, where the run's
  # footnote-numeral rule skips it), not after a comparison or range word or sign. A number
  # on an earlier page (the table of contents alone prints most numbers) is not a reference.
  REFERENCE_EXCLUDED_BEFORE = %w[than (<) (>) (≥) (≤) to through age ages].freeze

  def footnote_pattern(number) = /footnote.*(?<![\d.])#{number}(?![\d.])|(?<![\d.])#{number}(?![\d.]).*footnote/im

  # Tokens of the page body (footnote block removed) that reference footnote `number`.
  def footnote_references(pdf_page, number)
    tokens = D.normalized_bodies.fetch(pdf_page - 1).split(" ")
    tokens.each_index.select do |i|
      i.positive? && tokens[i] == number && tokens[i - 1].match?(/[[:alnum:])]\z/) &&
        !REFERENCE_EXCLUDED_BEFORE.include?(tokens[i - 1].downcase)
    end
  end

  def test_every_footnote_in_the_committed_rendering_is_referenced_on_its_own_page
    printed = (1..D.pages.size).flat_map { |n| D.footnotes(n).map { |text| [ n, text[/\A\d+/] ] } }
    assert_equal (1..8).map(&:to_s), printed.map(&:last), "the rendering prints footnotes 1 to 8"
    printed.each do |pdf_page, number|
      refute_empty footnote_references(pdf_page, number), "footnote #{number} is referenced on pdf page #{pdf_page}"
    end
    notes = committed_topic("diabetic-retinopathy")["notes"].select { |c| D.footnote_note?(c) }
    assert_equal 8, notes.size, "the committed rendering still extracts all 8 footnotes"
  end

  # R:1183: footnotes 7 and 8 lose their references; earlier pages still print 7 and 8.
  def test_footnotes_whose_references_are_removed_fail_naming_the_footnote
    assert_tampered_extraction_fails(naming: [ /footnote/i, footnote_pattern(7) ]) do |text|
      D.tamper(text, "Clinic codes 17 7 or 18 8 with", "Clinic codes 17 or 18 with")
    end
  end

  # R:1158: footnote 6 loses its only reference on its page.
  def test_a_footnote_without_a_reference_on_its_page_fails_naming_the_footnote
    assert_tampered_extraction_fails(naming: [ /footnote/i, footnote_pattern(6) ]) do |text|
      D.tamper(text, "Clinic code A2 (Diabetic Retinopathy) 6\n", "Clinic code A2 (Diabetic Retinopathy)\n")
    end
  end

  # Numbering: an item number out of sequence fails at any indent; lettered sub-items stay allowed.
  def test_an_out_of_sequence_numbered_line_at_a_deeper_indent_fails_naming_the_section
    assert_tampered_extraction_fails(naming: /2\.3\.2\.4/) do |text|
      item = "          12. GPRA: Patients who have received all age-appropriate immunization\n"
      D.tamper(text, item, "              7. Stray item\n#{item}")
    end
  end

  def test_lettered_sub_items_are_still_allowed
    numerator = clause(committed_topic("statin-therapy-to-reduce-cardiovascular-disease-risk-in-patients-with-diabetes")["numerators"],
                       "statin-therapy-to-reduce-cardiovascular-disease-risk-in-patients-with-diabetes#numerator-2")
    assert_includes numerator["text"], "A. Patients with statin-associated muscle symptoms"
  end

  # Populations: every numbered heading under section 1.2 is checked.
  def test_a_stray_population_heading_fails_naming_it
    assert_tampered_extraction_fails(naming: /(?<![\d.])1\.3(?![\d.])/) do |text|
      heading = "1.2.4     Active Clinical Plus Behavioral Health (BH) Population\n"
      D.tamper(text, heading, "1.3       Extra Section\n          •   Extra criterion.\n\n#{heading}")
    end
  end

  def test_every_population_section_is_under_one_two
    sections = committed_populations["sections"]
    refute_empty sections
    sections.each { |entry| assert entry["section"].start_with?("1.2"), "#{entry['section']} is not under 1.2" }
  end

  # The table of contents: a body heading whose title differs from its contents entry fails.
  def test_a_body_heading_that_differs_from_the_table_of_contents_fails
    assert_tampered_extraction_fails(naming: [ /2\.1\.6/, /table of contents/i ]) do |text|
      D.tamper(text, "\n2.1.6     Diabetic Retinopathy\n", "\n2.1.6     Diabetic Retinopathies\n")
    end
  end
end
