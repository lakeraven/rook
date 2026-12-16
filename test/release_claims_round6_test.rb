# frozen_string_literal: true

require "json"

require "test_helper"
require_relative "../features/readme/support/readme_claims"

# rook#207 round 6: markup inside the claim word or inside "CRS" must not hide
# a claim from the per-section check. The claim word and CRS are looked for in
# text with the markup deleted (not turned into spaces), so "ma*tch*" reads as
# "match" and "C*RS*" as "CRS". The claim word is still matched as a word, so
# "mismatch" is never read as a claim of "match".
class ReleaseClaimsRound6Test < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  # rook#255 makes every platform match CRS, so the committed table proves all
  # five measures and the committed README and CHANGELOG list them. These guard
  # cases keep the pre-#255 README, CHANGELOG and table, which prove no measure,
  # as frozen fixtures under test/fixtures/release_claims/.
  README_PATH = File.join(ROOT, "test/fixtures/release_claims/readme_before_rook255.md").freeze
  PARITY_TABLE_JSON = File.join(ROOT, "test/fixtures/release_claims/parity_table_before_rook255.json").freeze

  CLAIMS = ReadmeHarness::ReadmeClaims
  CRS = %w[crs].freeze
  PRESSURE = "Controlling High Blood Pressure"
  BUILT = "Built, not yet shown to match CRS"

  def readme
    @readme ||= File.read(README_PATH, encoding: "UTF-8")
  end

  def table
    @table ||= JSON.parse(File.read(PARITY_TABLE_JSON, encoding: "UTF-8"))
  end

  def under(title, *inserted)
    lines = readme.lines
    index = lines.index { |line| line.chomp == "## #{title}" }
    refute_nil index, "README has no heading ## #{title}"
    (lines[0..index] + [ "\n", *inserted.map { |line| "#{line}\n" } ] + lines[(index + 1)..]).join
  end

  # `inserted` as its own paragraph right before the first line starting with `anchor`.
  def before(anchor, *inserted)
    lines = readme.lines
    index = lines.index { |line| line.start_with?(anchor) }
    refute_nil index, "README has no line starting #{anchor.inspect}"
    (lines[0...index] + [ *inserted.map { |line| "#{line}\n" }, "\n" ] + lines[index..]).join
  end

  def assert_committed_readme_validates
    assert_empty CLAIMS.validate(readme, table, crs_sources: CRS).all_errors,
                 "the committed README these variants are built from must validate"
  end

  def assert_rejected(text, needle, what)
    assert_committed_readme_validates
    errors = CLAIMS.validate(text, table, crs_sources: CRS).matches_errors
    assert errors.any? { |error| error.include?(needle) },
           "#{what} must be rejected with an error naming #{needle.inspect}, got #{errors.inspect}"
  end

  def assert_accepted(text, what)
    assert_committed_readme_validates
    errors = CLAIMS.validate(text, table, crs_sources: CRS).all_errors
    assert_empty errors, "#{what} must be accepted, got #{errors.inspect}"
  end

  # --- the open high: markup inside the claim word or CRS ---------------------

  def test_emphasis_inside_the_claim_word_in_another_paragraph_is_rejected
    assert_rejected under("License", PRESSURE, "", "This mat*ch*es CRS."),
                    PRESSURE, "emphasis inside 'matches' a paragraph after the name under ## License"
  end

  def test_emphasis_inside_crs_in_another_paragraph_is_rejected
    assert_rejected under("License", PRESSURE, "", "This matches C*RS*."),
                    PRESSURE, "emphasis inside 'CRS' a paragraph after the name under ## License"
  end

  def test_code_span_inside_the_claim_word_in_another_paragraph_is_rejected
    assert_rejected under("License", PRESSURE, "", "This ag`ree`s with CRS."),
                    PRESSURE, "a code span inside 'agrees' a paragraph after the name under ## License"
  end

  def test_emphasis_inside_the_claim_word_above_the_built_bullets_is_rejected
    assert_rejected before("- Poor Glycemic Control", "All of these now ma*tch* CRS."),
                    BUILT, "emphasis inside 'match' above the Built bullets"
  end

  def test_strong_emphasis_inside_crs_in_another_paragraph_is_rejected
    assert_rejected under("License", PRESSURE, "", "This now matches **C**RS."),
                    PRESSURE, "strong emphasis inside 'CRS' a paragraph after the name under ## License"
  end

  # --- "mismatch" is not a claim of "match" -----------------------------------

  def test_mismatch_is_not_read_as_a_claim_of_match
    assert_accepted under("License", PRESSURE, "", "This mismatches CRS on epic."),
                    "'mismatches CRS' a paragraph after the name"
  end

  def test_mismatch_with_markup_inside_is_not_read_as_a_claim_of_match
    assert_accepted under("License", PRESSURE, "", "This mis*match*es CRS on epic."),
                    "'mis*match*es CRS' a paragraph after the name"
  end

  def test_mismatch_above_the_built_bullets_is_not_read_as_a_claim_of_match
    assert_accepted before("- Poor Glycemic Control", "All of these still mis*match* CRS."),
                    "'mis*match* CRS' above the Built bullets"
  end

  # --- gate regression: "_" inside an identifier is not emphasis ---------------
  # CommonMark does not treat an intraword "_" as emphasis, so "crs_match" keeps
  # "match" as a word of its own, as the round-5 checker read it.

  def test_claim_word_after_an_underscore_in_a_code_span_is_rejected
    assert_rejected under("License", "#{PRESSURE} has `crs_match: true` in the table."),
                    PRESSURE, "'crs_match' in a code span with the name under ## License"
  end

  def test_claim_word_after_an_underscore_in_plain_text_is_rejected
    assert_rejected under("License", "#{PRESSURE} is an exact_match against CRS."),
                    PRESSURE, "'exact_match' against CRS with the name under ## License"
  end

  def test_mismatch_count_identifier_is_not_read_as_a_claim_of_match
    assert_accepted under("License", "#{PRESSURE} has a nonzero `mismatch_count` against CRS."),
                    "'mismatch_count' against CRS with the name"
  end
end
