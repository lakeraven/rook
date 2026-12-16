# frozen_string_literal: true

require "json"

require "test_helper"
require_relative "../features/readme/support/readme_claims"

# rook#207 round 5: a measure name is found however markup or a line wrap
# splits it. Before matching, a measure name and the text it is looked for in
# are both reduced to lowercase letters and digits only, so emphasis, code
# spans, links or a line break inside the name do not hide it. Inside
# "## Matches CRS", all prose that is not a canonical bullet is judged as one
# text, so a name wrapped across two lines is found.
class ReleaseClaimsRound5Test < Minitest::Test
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
  DEPRESSION = "Depression Screening 12-17"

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

  # `inserted` as its own paragraph(s) right after the README line starting with `anchor`.
  def after(anchor, *inserted)
    lines = readme.lines
    index = lines.index { |line| line.start_with?(anchor) }
    refute_nil index, "README has no line starting #{anchor.inspect}"
    (lines[0..index] + [ "\n", *inserted.map { |line| "#{line}\n" } ] + lines[(index + 1)..]).join
  end

  MATCHES_FIRST = "No measure is listed yet."

  def assert_rejected_naming(text, measure, what)
    assert_empty CLAIMS.validate(readme, table, crs_sources: CRS).all_errors,
                 "the committed README these variants are built from must validate"
    errors = CLAIMS.validate(text, table, crs_sources: CRS).matches_errors
    assert errors.any? { |error| error.include?(measure) },
           "#{what} must be rejected with an error naming #{measure.inspect}, got #{errors.inspect}"
  end

  # --- finding 1: markup inside a word ------------------------------------------

  def test_emphasis_inside_a_word_of_the_measure_name_is_rejected
    assert_rejected_naming under("License", "Controlling High Blood Pres*sure*.", "", "This measure matches CRS."),
                           PRESSURE, "emphasis inside 'Pressure' under ## License"
  end

  def test_strong_emphasis_inside_a_word_of_the_measure_name_is_rejected
    assert_rejected_naming under("License", "Controlling High **Bl**ood Pressure.", "", "This measure matches CRS."),
                           PRESSURE, "strong emphasis inside 'Blood' under ## License"
  end

  def test_link_around_part_of_the_measure_name_is_rejected
    assert_rejected_naming under("Install", "Controlling High [Blood Pres](#x)sure matches CRS."),
                           PRESSURE, "a link around part of the name under ## Install"
  end

  def test_code_span_inside_a_word_of_the_measure_name_is_rejected
    assert_rejected_naming under("License", "Depression Scr`eening` 12-17 matches CRS."),
                           DEPRESSION, "a code span inside 'Screening' under ## License"
  end

  def test_markup_inside_a_word_of_the_measure_name_in_one_block_is_rejected
    assert_rejected_naming under("Install", "Controlling Hi_gh_ Blood Pressure matches CRS."),
                           PRESSURE, "underscore emphasis inside 'High' under ## Install"
  end

  # --- finding 2: a name wrapped across lines under ## Matches CRS -------------

  def test_measure_name_wrapped_across_lines_under_matches_crs_is_rejected
    assert_rejected_naming after(MATCHES_FIRST, "Controlling High Blood", "Pressure is shown to match."),
                           PRESSURE, "a name wrapped across two prose lines under ## Matches CRS"
  end

  def test_measure_name_wrapped_mid_word_across_lines_under_matches_crs_is_rejected
    assert_rejected_naming after(MATCHES_FIRST, "Depression Scree", "ning 12-17 agrees."),
                           DEPRESSION, "a name wrapped mid-word under ## Matches CRS"
  end

  def test_markup_inside_a_word_under_matches_crs_is_rejected
    assert_rejected_naming after(MATCHES_FIRST, "Controlling High Blood Pres*sure*."),
                           PRESSURE, "emphasis inside 'Pressure' under ## Matches CRS"
  end

  # --- guards -------------------------------------------------------------------

  def test_guard_fixture_readme_validates
    assert_empty CLAIMS.validate(readme, table, crs_sources: CRS).all_errors
  end

  def test_guard_mismatch_prose_with_markup_in_the_name_stays_accepted
    text = under("License", "Controlling High Blood Pres*sure* mismatches on epic.")
    assert_empty CLAIMS.validate(text, table, crs_sources: CRS).all_errors
  end
end
