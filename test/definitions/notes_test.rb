# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# Notes in the CRS v26.0 definitions (rook#232 amendment). A page footnote is not
# clause text: each footnote becomes a topic note, verbatim with its number, on the
# page and in the subsection where it is printed. A note printed under a topic
# heading, before the first subsection, belongs to the topic's own section; no
# section number is invented.
class DefinitionsNotesTest < Minitest::Test
  include DefinitionsTestHelpers

  RETINOPATHY = "diabetic-retinopathy"
  FOOTNOTE_TEXT = [ "Ibid.", "Validation study properly powered" ].freeze

  def retinopathy = committed_topic(RETINOPATHY)

  def all_clauses = committed_topics.flat_map { |topic| D.topic_clauses(topic) }

  def test_no_clause_but_a_note_holds_footnote_text
    offenders = all_clauses.reject { |c| c["id"].include?("#note-") }
                           .select { |c| FOOTNOTE_TEXT.any? { |words| c["text"].include?(words) } }
    assert_empty offenders.map { |c| c["id"] }, "page footnotes interrupt these clauses"
  end

  def test_the_enucleation_definition_ends_before_footnote_seven
    enucleation = clause(retinopathy["definitions"], "#{RETINOPATHY}#definition-bilateral-eye-enucleation")
    refute_includes enucleation["text"], "cannot be used"
    assert enucleation["text"].end_with?("on either the same or different dates of service"),
           "the definition ends with its last printed line: #{enucleation['text'][-80..].inspect}"
  end

  def test_each_retinopathy_footnote_is_a_note_in_order
    printed = (1..D.pages.size).flat_map { |n| D.footnotes(n).map { |text| [ n, text ] } }
    assert_equal 8, printed.size, "the rendering prints 8 footnotes"
    notes = retinopathy["notes"].select { |c| D.footnote_note?(c) }
    assert_equal 8, notes.size, "one note per footnote (have #{notes.map { |c| c['text'][0, 30] }.inspect})"
    assert_equal (1..8).map { |n| "#{n} " }, notes.map { |c| c["text"][/\A\d+ /] }
    printed.zip(notes).each do |(pdf_page, text), note|
      assert_equal text, note["text"], "#{note['id']} is the footnote verbatim with its number"
      assert_equal pdf_page, note["pdf_page"], "#{note['id']} pdf_page"
      assert_equal Integer(D.folio(pdf_page)), note["page"], "#{note['id']} page"
      assert_equal "2.1.6.5", note["section"], "#{note['id']}: printed while 2.1.6.5 Definitions is open"
      assert_nil note["marker"], "#{note['id']} marker"
      assert_equal [], note["taxonomies"], "#{note['id']} taxonomies"
      assert_equal [], note["codes"], "#{note['id']}: parenthesised (17, 18) is not read as codes"
    end
    assert_equal [ 27, 28, 28, 28, 28, 28, 29, 29 ], notes.map { |c| c["pdf_page"] }
    assert_equal [ 24, 25, 25, 25, 25, 25, 26, 26 ], notes.map { |c| c["page"] }
    ids = retinopathy["notes"].map { |c| c["id"] }
    assert_equal (1..ids.size).map { |n| "#{RETINOPATHY}#note-#{n}" }, ids
  end

  def test_definitions_interrupted_by_footnotes_still_trace_verbatim
    definitions = retinopathy["definitions"]
    %w[qualified-retinal-evaluation other-eye-exam].each do |title|
      found = clause(definitions, "#{RETINOPATHY}#definition-#{title}")
      assert_nil D.trace_offense(found), "#{found['id']} is a contiguous run of the body with footnotes removed"
    end
    other = clause(definitions, "#{RETINOPATHY}#definition-other-eye-exam")
    assert_includes other["text"], "Clinic code A2 (Diabetic Retinopathy) 6 – Clinic codes 17 7 or 18 8 with Provider code"
  end

  def test_the_trace_helper_keeps_footnotes_out_of_the_body
    D.footnotes(28).each do |footnote|
      refute_includes D.normalized_bodies[27], footnote, "the traced body of pdf_page 28 must not hold its footnotes"
    end
    refute_nil D.trace_offense({ "id" => "x#definition-y", "page" => 25, "pdf_page" => 28, "marker" => nil,
                                 "text" => "– Clinic code A2 (Diabetic Retinopathy) 6 2 Ibid." }),
               "text running into a footnote must not trace"
  end

  def test_a_note_under_a_topic_heading_has_the_topic_section
    { "colorectal-cancer-screening" => [ "2.4.3", "Note: Numerator does not include Double Contrast Barium Enema (DCBE)." ],
      "breastfeeding-rates" => [ "2.8.1", "Note: This measure is used in conjunction with the Childhood Weight Control " \
                                          "GPRA long-term measure to support the reduction of the incidence of childhood obesity." ] }
      .each do |slug, (section, text)|
        note = clause(committed_topic(slug)["notes"], "#{slug}#note-1")
        assert_equal [ section, text ], note.values_at("section", "text"), "#{slug}#note-1"
      end
  end

  def test_no_clause_section_is_invented
    sections = all_clauses.map { |c| [ c["id"], c["section"] ] } +
               Array(committed_populations["criteria"]).map { |c| [ c["id"], c["section"] ] }
    invented = sections.select { |_, section| section.to_s.end_with?(".0") }
    assert_empty invented, "sections ending in .0 are not printed: #{invented.first(10).inspect}"
  end
end
