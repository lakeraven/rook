# frozen_string_literal: true

require "json"

require "test_helper"
require_relative "../features/readme/support/readme_claims"

# rook#207 fix round 3: a README match claim is judged per section, not per
# paragraph, and nothing a reader sees is dropped before the check.
#
# Normalization. Any HTML entity anywhere in README.md is an error. Markup
# characters (`*`, backticks, `\`, brackets, parentheses, quotes) become
# spaces, never nothing, and `_` splits words. Link and image destinations and
# titles are kept as text, with `%20` and `-` read as spaces.
#
# Claim words are prefixes at a word start: match\w*, agree\w*, identical\w*,
# equal\w* ("mismatch" is not one).
#
# Section rule. A section runs from a "## " heading to the next "# " or "## "
# heading; the text before the first "## " is one section. For every section
# other than the canonical "## Matches CRS": after normalization and after
# removing every case-insensitive "not yet shown to match CRS", the section is
# an error (in `matches_errors`) when it has a claim word and the word CRS
# anywhere, and either names a parity measure anywhere (case-insensitive) or
# contains a list item of any marker ("- ", "* ", "+ ", "1. "). In
# "## Matches CRS", any line that is not a canonical bullet and names a parity
# measure is an error. An error names the section heading and the measure.
#
# Every variant is the committed README with one insertion, checked against
# the committed parity table, which proves no measure.
class ReleaseClaimsSectionRuleTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  # rook#255 makes every platform match CRS, so the committed table proves all
  # five measures and the committed README and CHANGELOG list them. These guard
  # cases keep the pre-#255 README, CHANGELOG and table, which prove no measure,
  # as frozen fixtures under test/fixtures/release_claims/.
  README_PATH = File.join(ROOT, "test/fixtures/release_claims/readme_before_rook255.md").freeze
  PARITY_TABLE_JSON = File.join(ROOT, "test/fixtures/release_claims/parity_table_before_rook255.json").freeze

  CLAIMS = ReadmeHarness::ReadmeClaims
  CRS = %w[crs].freeze
  POOR = "Poor Glycemic Control"
  PRESSURE = "Controlling High Blood Pressure"

  INSTALL = "Install"
  MEASURE_AREAS = "Measure areas"
  PARITY = "Parity"
  LICENSE = "License"
  MATCHES = "Matches CRS"
  BUILT = "Built, not yet shown to match CRS"
  # A section that names every measure already, and one that names none.
  CLAIM_SECTIONS = [ PARITY, LICENSE ].freeze

  # --- helpers ----------------------------------------------------------------

  def readme
    @readme ||= File.read(README_PATH, encoding: "UTF-8")
  end

  def table
    @table ||= JSON.parse(File.read(PARITY_TABLE_JSON, encoding: "UTF-8"))
  end

  def validate_readme(text)
    CLAIMS.validate(text, table, crs_sources: CRS)
  end

  def index_of_line!(lines, wanted)
    index = lines.index { |line| line.chomp == wanted }
    refute_nil index, "README has no line #{wanted.inspect}"
    index
  end

  # `inserted` as its own paragraph(s) right after the heading "## <title>".
  # An empty string in `inserted` is a blank line.
  def under(title, *inserted)
    lines = readme.lines
    index = index_of_line!(lines, "## #{title}")
    (lines[0..index] + [ "\n", *inserted.map { |line| "#{line}\n" } ] + lines[(index + 1)..]).join
  end

  # `inserted`, then a blank line, right before the README line `anchor`.
  def before_line(anchor, *inserted)
    lines = readme.lines
    index = index_of_line!(lines, anchor)
    (lines[0...index] + [ *inserted.map { |line| "#{line}\n" }, "\n" ] + lines[index..]).join
  end

  def rejected_errors(text, what)
    assert_empty validate_readme(readme).all_errors, "the committed README these variants are built from must validate"
    errors = validate_readme(text).matches_errors
    refute_empty errors, "#{what} must be rejected in matches_errors, but the checker accepted it"
    errors
  end

  # Rejected, with one error naming both the section heading and the measure.
  def assert_claim_rejected(text, section:, measure:, what:)
    errors = rejected_errors(text, what)
    assert errors.any? { |error| error.include?(section) && error.include?(measure) },
           "#{what}: an error must name the section #{section.inspect} and the measure #{measure.inspect}, " \
           "got #{errors.inspect}"
  end

  def assert_section_claims_rejected(*inserted, measure: POOR, sections: CLAIM_SECTIONS)
    sections.each do |section|
      assert_claim_rejected under(section, *inserted), section: section, measure: measure,
                                                       what: "#{inserted.inspect} under ## #{section}"
    end
  end

  def assert_entity_rejected(text, what:)
    errors = rejected_errors(text, what)
    assert errors.any? { |error| error.match?(/entit/i) },
           "#{what}: an error must say README.md carries an HTML entity, got #{errors.inspect}"
  end

  def assert_readme_accepted(text, what:)
    assert_empty validate_readme(text).all_errors, "#{what} must stay accepted"
  end

  # --- guards: these pass today and must keep passing -------------------------

  def test_guard_fixture_table_proves_no_measure
    assert_empty CLAIMS.proven_measures(table, crs_sources: CRS)
  end

  def test_guard_fixture_readme_validates
    assert_readme_accepted readme, what: "the committed README"
  end

  def test_guard_fixture_readme_has_no_html_entity
    refute_match(/&(?:#\d+|#x\h+|[a-zA-Z][a-zA-Z0-9]*);/, readme)
  end

  def test_guard_mismatch_prose_naming_a_measure_in_parity_stays_accepted
    line = "#{POOR} mismatches on epic."
    assert_readme_accepted under(PARITY, line), what: "#{line.inspect} under ## Parity"
  end

  def test_guard_built_heading_with_bare_bullets_stays_accepted
    chomped = readme.lines.map(&:chomp)
    assert_includes chomped, CLAIMS::HEADING_BUILT
    table.fetch("measures").each { |row| assert_includes chomped, "- #{row.fetch("measure")}" }
    assert_readme_accepted readme, what: "the Built heading with its bare bullets"
  end

  def test_guard_no_measure_listed_prose_under_matches_crs_stays_accepted
    line = "No measure is listed because the other platforms still mismatch (see below)."
    assert_includes readme, line
    assert_readme_accepted under(MATCHES, line), what: "#{line.inspect} under ## Matches CRS"
  end

  # --- 1. HTML entities -------------------------------------------------------

  def test_soft_hyphen_entity_inside_the_claim_word_is_rejected
    assert_entity_rejected under(PARITY, "#{POOR} m&shy;atches CRS."), what: "m&shy;atches"
  end

  def test_soft_hyphen_entity_inside_the_measure_name_is_rejected
    assert_entity_rejected under(PARITY, "Poor Gly&shy;cemic Control matches CRS."), what: "Gly&shy;cemic"
  end

  def test_space_entity_inside_the_measure_name_is_rejected
    assert_entity_rejected under(PARITY, "Poor&ensp;Glycemic Control matches CRS."), what: "Poor&ensp;Glycemic"
  end

  def test_numeric_lookalike_entity_inside_the_claim_word_is_rejected
    assert_entity_rejected under(PARITY, "#{POOR} m&#1072;tches CRS."), what: "m&#1072;tches"
  end

  def test_numeric_lookalike_entity_inside_crs_is_rejected
    assert_entity_rejected under(PARITY, "#{PRESSURE} matches &#1057;RS."), what: "&#1057;RS"
  end

  def test_entity_that_makes_no_claim_is_rejected
    assert_entity_rejected under(INSTALL, "Install with care &amp; patience."), what: "&amp; under ## Install"
  end

  # --- 2. claim and measure in separate paragraphs of one section -------------

  def test_claim_sentence_then_measure_list_is_rejected
    assert_section_claims_rejected "These measures match CRS.", "", "- #{PRESSURE}", measure: PRESSURE
  end

  def test_bold_claim_then_measure_list_is_rejected
    assert_section_claims_rejected "**These match CRS**", "", "- #{PRESSURE}", measure: PRESSURE
  end

  def test_claim_paragraph_before_the_built_bullets_is_rejected
    text = before_line("- #{POOR}", "Of these, the ones below match CRS.")
    assert_claim_rejected text, section: BUILT, measure: POOR, what: "a claim paragraph above the Built bullets"
  end

  def test_loose_dash_list_item_carrying_the_claim_is_rejected
    assert_section_claims_rejected "- #{POOR}", "", "  Matches CRS on the synthetic population."
  end

  def test_loose_numbered_list_item_carrying_the_claim_is_rejected
    assert_section_claims_rejected "1. #{POOR}", "", "   Matches CRS on the synthetic population."
  end

  def test_loose_star_list_item_carrying_the_claim_is_rejected
    assert_section_claims_rejected "* #{POOR}", "", "  Matches CRS on the synthetic population."
  end

  def test_bold_measure_label_then_claim_paragraph_is_rejected
    assert_section_claims_rejected "**#{POOR}**", "", "Matches CRS."
  end

  def test_footnote_carrying_the_claim_is_rejected
    assert_section_claims_rejected "#{POOR}[^1]", "", "[^1]: matches CRS"
  end

  # A claim with no measure name beside a list of any marker.
  def test_claim_beside_a_list_of_any_marker_is_rejected
    [ "* first", "+ first", "1. first" ].each do |item|
      text = under(LICENSE, "These match CRS.", "", item)
      errors = rejected_errors(text, "a claim beside the list item #{item.inspect} under ## License")
      assert errors.any? { |error| error.include?(LICENSE) }, "an error must name the section, got #{errors.inspect}"
    end
  end

  # The renderer's status text, quoted in a section that carries a list.
  def test_quoted_status_text_in_the_measure_areas_section_is_rejected
    text = under(MEASURE_AREAS, "A row can read `matches CRS on the synthetic parity population`.")
    errors = rejected_errors(text, "quoted match status under ## Measure areas")
    assert errors.any? { |error| error.include?(MEASURE_AREAS) }, "an error must name the section, got #{errors.inspect}"
  end

  # --- 3. link destinations and titles are text -------------------------------

  def test_claim_in_a_pseudo_link_destination_is_rejected
    assert_section_claims_rejected "[Note](see #{POOR} matches CRS)"
  end

  def test_claim_in_a_link_title_is_rejected
    assert_section_claims_rejected %([table](x.md "#{POOR} matches CRS"))
  end

  def test_claim_in_an_image_badge_url_is_rejected
    assert_section_claims_rejected "![x](https://img.shields.io/badge/Poor%20Glycemic%20Control-matches%20CRS-green)"
  end

  # --- 4. word forms ----------------------------------------------------------

  def test_underscore_joining_the_claim_word_and_crs_is_rejected
    assert_section_claims_rejected "#{POOR} matches_CRS."
  end

  def test_bold_claim_word_abutting_crs_is_rejected
    assert_section_claims_rejected "#{POOR} **matches**CRS."
  end

  def test_identically_is_a_claim_word
    assert_section_claims_rejected "#{POOR} is identically CRS."
  end

  def test_agreement_is_a_claim_word
    assert_section_claims_rejected "#{POOR} is in agreement with CRS."
  end

  # --- Matches CRS prose must not name a measure ------------------------------

  # The last paragraph of the Matches CRS section, away from its heading.
  def at_end_of_matches_section(line)
    before_line(CLAIMS::HEADING_BUILT, line)
  end

  def test_matches_crs_prose_naming_a_measure_is_rejected
    line = "#{POOR} is covered by the recording."
    assert_claim_rejected at_end_of_matches_section(line), section: MATCHES, measure: POOR,
                                                           what: "#{line.inspect} in the Matches CRS section"
  end

  def test_matches_crs_prose_naming_a_measure_in_other_case_and_markup_is_rejected
    line = "The recording covers poor *glycemic* control."
    assert_claim_rejected at_end_of_matches_section(line), section: MATCHES, measure: POOR,
                                                           what: "#{line.inspect} in the Matches CRS section"
  end
end
