# frozen_string_literal: true

require "json"

require "test_helper"
require_relative "../features/readme/support/readme_claims"

# rook#207 fix round 1: the README checker must not accept a match claim made
# outside the canonical "## Matches CRS" bullets. Outside those bullets, a line
# (prose or bullet, in any section) that names a parity table measure
# (case-insensitive) and says "match"/"matches"/"matched"/"matching" together
# with "CRS" is rejected, unless the match phrase is exactly
# "not yet shown to match CRS". A "##" heading other than the canonical three
# that contains "Matches CRS" (case-insensitive) is rejected, and so is a
# provenance-shaped bullet anywhere outside "## Matches CRS".
#
# Every variant is the pre-#255 README with one insertion, checked against the
# pre-#255 parity table, which proves no measure (frozen fixtures, rook#255).
class ReadmeProseClaimsTest < Minitest::Test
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
  GOOD = "Good Glycemic Control"
  PARITY_HEADING = "## Parity"
  ROGUE_HEADING = "## Matches CRS on rpms"

  def readme
    @readme ||= File.read(README_PATH, encoding: "UTF-8")
  end

  def table
    @table ||= JSON.parse(File.read(PARITY_TABLE_JSON, encoding: "UTF-8"))
  end

  def validate(text)
    CLAIMS.validate(text, table, crs_sources: CRS)
  end

  # The committed README with `inserted` as its own paragraph right after the
  # line `anchor` (a heading). Returns the text and the first inserted line number.
  def insert_after(anchor, *inserted)
    lines = readme.lines
    index = lines.index { |line| line.chomp == anchor }
    refute_nil index, "committed README has no line #{anchor.inspect}"
    block = [ "\n", *inserted.map { |line| "#{line}\n" } ]
    [ (lines[0..index] + block + lines[(index + 1)..]).join, index + 3 ]
  end

  # The committed README with `inserted` as its own block right before `anchor`.
  def insert_before(anchor, *inserted)
    lines = readme.lines
    index = lines.index { |line| line.chomp == anchor }
    refute_nil index, "committed README has no line #{anchor.inspect}"
    block = [ *inserted.map { |line| "#{line}\n" }, "\n" ]
    [ (lines[0...index] + block + lines[index..]).join, index + 1 ]
  end

  def provenance_bullet(name)
    golden = table.fetch("golden_master")
    "- #{name} (CRS #{golden.fetch("crs_version")}, BGP build #{golden.fetch("bgp_build")}, " \
      "twin image #{golden.fetch("twin_image")})"
  end

  def assert_rejected(text, lineno, measure:, what:)
    errors = validate(text).matches_errors
    refute_empty errors, "#{what} must be rejected, but the checker accepted it"
    named = errors.any? do |error|
      error.downcase.include?(measure.downcase) || error.match?(/\bline #{lineno}\b/)
    end
    assert named, "an error must name #{measure.inspect} or line #{lineno} for #{what}, got #{errors.inspect}"
  end

  def assert_accepted(text, what:)
    result = validate(text)
    assert_empty result.all_errors, "#{what} must stay accepted"
  end

  # --- guards: what stays accepted ------------------------------------------

  def test_fixture_table_proves_no_measure
    assert_empty CLAIMS.proven_measures(table, crs_sources: CRS)
  end

  def test_fixture_readme_validates_with_no_errors
    assert_accepted readme, what: "the committed README"
  end

  def test_fixture_readme_keeps_bare_built_bullet_and_built_heading
    assert_includes readme.lines.map(&:chomp), "- #{POOR}"
    assert_includes readme.lines.map(&:chomp), CLAIMS::HEADING_BUILT
    assert_accepted readme, what: "the bare Built bullet under the Built heading"
  end

  def test_prose_naming_no_measure_stays_accepted
    text, = insert_after(CLAIMS::HEADING_MATCHES,
                         "No measure is listed because the other platforms still mismatch (see below).")
    assert_accepted text, what: "a match-and-CRS-free prose line naming no measure"
  end

  def test_prose_saying_matches_crs_without_a_measure_stays_accepted
    text, = insert_after(CLAIMS::HEADING_MATCHES, "No measure matches CRS on every platform yet.")
    assert_accepted text, what: "a prose line that names no parity table measure"
  end

  def test_measure_named_with_exact_not_yet_phrase_stays_accepted
    text, = insert_after(CLAIMS::HEADING_BUILT, "#{POOR} is not yet shown to match CRS.")
    assert_accepted text, what: 'a measure line whose match phrase is "not yet shown to match CRS"'
  end

  # --- the seven accepted-today edits that must be rejected -------------------

  def test_rejects_prose_match_claim_under_matches_crs
    text, lineno = insert_after(CLAIMS::HEADING_MATCHES, "#{POOR} matches CRS on every platform.")
    assert_rejected text, lineno, measure: POOR, what: "a prose match claim under ## Matches CRS"
  end

  def test_rejects_prose_match_claim_under_built
    text, lineno = insert_after(CLAIMS::HEADING_BUILT, "#{GOOD} matches CRS.")
    assert_rejected text, lineno, measure: GOOD, what: "a prose match claim under the Built section"
  end

  def test_rejects_prose_match_claim_in_a_section_before_matches_crs
    text, lineno = insert_after(PARITY_HEADING, "#{POOR} matches CRS 26.0 on all six platforms.")
    assert_rejected text, lineno, measure: POOR, what: "a prose match claim in the Parity section"
  end

  def test_rejects_match_claim_bullet_under_designed_not_built
    text, lineno = insert_after(CLAIMS::HEADING_DESIGNED, "- #148 #{POOR} matches CRS on every platform.")
    assert_rejected text, lineno, measure: POOR, what: "a match claim bullet under ## Designed, not built"
  end

  def test_rejects_backtick_led_prose_match_claim
    text, lineno = insert_after(CLAIMS::HEADING_MATCHES, "`#{POOR}` matches CRS.")
    assert_rejected text, lineno, measure: POOR, what: "a backtick-led prose match claim"
  end

  def test_rejects_match_claim_naming_the_measure_in_another_case
    text, lineno = insert_after(CLAIMS::HEADING_BUILT, "#{POOR.downcase} matches CRS.")
    assert_rejected text, lineno, measure: POOR, what: "a match claim naming the measure in lower case"
  end

  def test_rejects_extra_matches_crs_section_with_provenance_bullet
    text, lineno = insert_before(CLAIMS::HEADING_MATCHES, ROGUE_HEADING, "", provenance_bullet(POOR))
    errors = validate(text).matches_errors
    refute_empty errors, "a second Matches CRS section holding a claim bullet must be rejected"
    assert errors.any? { |error| error.include?(ROGUE_HEADING) || error.match?(/\bline #{lineno}\b/) },
           "an error must name heading #{ROGUE_HEADING.inspect} or line #{lineno}, got #{errors.inspect}"
    assert errors.any? { |error| error.include?(POOR) || error.match?(/\bline #{lineno + 2}\b/) },
           "an error must name #{POOR.inspect} or line #{lineno + 2} for the bullet, got #{errors.inspect}"
  end

  # --- the two halves of edit 7, each on its own ------------------------------

  def test_rejects_noncanonical_heading_containing_matches_crs_in_any_case
    [ ROGUE_HEADING, "## Also matches crs", "## Measures (MATCHES CRS)" ].each do |heading|
      text, lineno = insert_before(CLAIMS::HEADING_MATCHES, heading, "", "Nothing is listed here.")
      errors = validate(text).matches_errors
      assert errors.any? { |error| error.include?(heading) || error.match?(/\bline #{lineno}\b/) },
             "heading #{heading.inspect} must be rejected by name or line #{lineno}, got #{errors.inspect}"
    end
  end

  def test_rejects_provenance_bullet_outside_matches_crs
    text, lineno = insert_after(PARITY_HEADING, provenance_bullet(POOR))
    assert_rejected text, lineno, measure: POOR, what: "a provenance-shaped bullet in the Parity section"
  end

  def test_rejects_each_match_word_form_outside_canonical_bullets
    [ "match", "matches", "matched", "matching" ].each do |word|
      text, lineno = insert_after(PARITY_HEADING, "On the twin, #{POOR} is #{word} CRS.")
      assert_rejected text, lineno, measure: POOR, what: "a line with #{word.inspect} and CRS"
    end
  end
end
