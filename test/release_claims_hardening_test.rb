# frozen_string_literal: true

require "json"

require "test_helper"
require_relative "../features/readme/support/readme_claims"
require_relative "support/release_changelog"

# rook#207 fix round 2: the release-claims gate must not be passable by
# reshaping a match claim.
#
# README rule. Text is normalized before checking: HTML entities decoded; `*`,
# `_`, backticks, `\` escapes and link syntax `[text](url)` reduced to their
# text; whitespace collapsed. Checks run per logical block: consecutive
# non-blank lines form one block, and a heading (ATX or setext) or a line
# ending in ":" (after normalization) belongs to the block that follows it.
# After removing every case-insensitive "not yet shown to match CRS", a block
# outside the canonical "## Matches CRS" bullets is an error (in
# `matches_errors`) when it has a claim word (match/matches/matched/matching,
# agree/agrees/agreed/agreeing, identical, equal/equals) and the word CRS, and
# either names a parity measure or contains a "- " bullet. The canonical
# Matches CRS section's own heading, prose and bullets keep the existing rules.
# Any non-ASCII or invisible character in README.md is an error.
#
# CHANGELOG rule. Any non-ASCII or \p{Cf} character is a ValidationError.
#
# Every variant is the pre-#255 file with one insertion, checked against the
# pre-#255 parity table, which proves no measure (frozen fixtures, rook#255). This file is pure ASCII:
# the confusable characters are written as \u escapes.
class ReleaseClaimsHardeningTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  # rook#255 makes every platform match CRS, so the committed table proves all
  # five measures and the committed README and CHANGELOG list them. These guard
  # cases keep the pre-#255 README, CHANGELOG and table, which prove no measure,
  # as frozen fixtures under test/fixtures/release_claims/.
  README_PATH = File.join(ROOT, "test/fixtures/release_claims/readme_before_rook255.md").freeze
  CHANGELOG_PATH = File.join(ROOT, "test/fixtures/release_claims/changelog_before_rook255.md").freeze
  PARITY_TABLE_JSON = File.join(ROOT, "test/fixtures/release_claims/parity_table_before_rook255.json").freeze
  COMMITTED_README_PATH = File.join(ROOT, "README.md").freeze
  COMMITTED_CHANGELOG_PATH = File.join(ROOT, "CHANGELOG.md").freeze

  CLAIMS = ReadmeHarness::ReadmeClaims
  CRS = %w[crs].freeze
  POOR = "Poor Glycemic Control"
  PARITY_HEADING = "## Parity"
  LICENSE_HEADING = "## License"
  INSTALL_HEADING = "## Install"
  SECURITY_HEADING = "## Security"

  # The Designed bullet the committed README carries today, and the wording the
  # block rule needs in its place ("matches" beside CRS in a bullet block).
  DESIGNED_OLD = "- #148 CRS golden-master parity on every platform. The twin recording covers all five " \
                 "measures and RPMS matches it. The other platforms still mismatch on the supplemental feed."
  DESIGNED_NEW = "- #148 CRS golden-master parity on every platform. The twin recording covers all five " \
                 "measures and the rpms cells show no mismatch against it. The other platforms still " \
                 "mismatch on the supplemental feed."

  CYRILLIC_SMALL_ES = "\u0441"
  CYRILLIC_CAPITAL_ES = "\u0421"
  FULLWIDTH_CRS = "\uFF23\uFF32\uFF33"
  NBSP = "\u00A0"
  ZWSP = "\u200B"
  SOFT_HYPHEN = "\u00AD"
  I_DIAERESIS = "\u00EF"

  CHANGELOG_RELEASED_ADDED = [ "## [0.1.0] - 2026-12-18", "### Added" ].freeze
  CHANGELOG_UNRELEASED_CHANGED = [ "## [Unreleased]", "### Changed" ].freeze

  # --- README helpers ---------------------------------------------------------

  def committed_readme
    @committed_readme ||= File.read(README_PATH, encoding: "UTF-8")
  end

  # The committed README with the Designed bullet in its reworded form. Every
  # README variant below is built from this text.
  def readme
    @readme ||= begin
      lines = committed_readme.lines.map { |line| line.chomp == DESIGNED_OLD ? "#{DESIGNED_NEW}\n" : line }
      assert_includes lines.map(&:chomp), DESIGNED_NEW, "README must carry the #148 Designed bullet"
      lines.join
    end
  end

  def table
    @table ||= JSON.parse(File.read(PARITY_TABLE_JSON, encoding: "UTF-8"))
  end

  def validate_readme(text)
    CLAIMS.validate(text, table, crs_sources: CRS)
  end

  # `inserted` as its own paragraph right after the heading line `anchor`.
  def insert_after(anchor, *inserted)
    lines = readme.lines
    index = lines.index { |line| line.chomp == anchor }
    refute_nil index, "README has no line #{anchor.inspect}"
    block = [ "\n", *inserted.map { |line| "#{line}\n" } ]
    (lines[0..index] + block + lines[(index + 1)..]).join
  end

  # `inserted` as its own block right before the heading line `anchor`.
  def insert_before(anchor, *inserted)
    lines = readme.lines
    index = lines.index { |line| line.chomp == anchor }
    refute_nil index, "README has no line #{anchor.inspect}"
    block = [ *inserted.map { |line| "#{line}\n" }, "\n" ]
    (lines[0...index] + block + lines[index..]).join
  end

  def assert_readme_rejected(text, what:)
    assert_empty validate_readme(readme).all_errors, "the README these variants are built from must validate"
    errors = validate_readme(text).matches_errors
    refute_empty errors, "#{what} must be rejected in matches_errors, but the checker accepted it"
  end

  def assert_readme_accepted(text, what:)
    assert_empty validate_readme(text).all_errors, "#{what} must stay accepted"
  end

  # --- CHANGELOG helpers ------------------------------------------------------

  def changelog
    @changelog ||= File.read(CHANGELOG_PATH, encoding: "UTF-8")
  end

  def validate_changelog!(text)
    ReleaseChangelog.validate!(
      text,
      proven_measures: CLAIMS.proven_measures(table, crs_sources: CRS),
      parity_measures: table.fetch("measures").map { |row| row.fetch("measure") },
      golden_master: table.fetch("golden_master"),
      current_version: Rook::VERSION
    )
  end

  # The committed CHANGELOG with `bullet` as the first bullet of `subsection`
  # in the entry headed `version_heading`. When that entry has no such
  # subsection, the subsection heading and the bullet go right after the
  # entry heading.
  def changelog_with_bullet(version_heading, subsection, bullet)
    lines = changelog.lines
    entry = lines.index { |line| line.chomp == version_heading }
    refute_nil entry, "committed CHANGELOG has no line #{version_heading.inspect}"
    body = lines[(entry + 1)..]
    entry_end = body.index { |line| line.start_with?("## ") } || body.size
    offset = body[0...entry_end].index { |line| line.chomp == subsection }
    if offset.nil?
      return (lines[0..entry] + [ "\n", "#{subsection}\n", "\n", "#{bullet}\n" ] + body).join
    end

    index = entry + 1 + offset
    (lines[0..index] + [ "\n", "#{bullet}\n" ] + lines[(index + 1)..]).join
  end

  def assert_changelog_rejected(bullet, what:)
    [ CHANGELOG_RELEASED_ADDED, CHANGELOG_UNRELEASED_CHANGED ].each do |version_heading, subsection|
      text = changelog_with_bullet(version_heading, subsection, bullet)
      assert_raises(ReleaseChangelog::ValidationError,
                    "#{what} under #{version_heading} #{subsection} must be rejected") do
        validate_changelog!(text)
      end
    end
  end

  # --- guards: these pass today and must keep passing -------------------------

  def test_guard_fixture_table_proves_no_measure
    assert_empty CLAIMS.proven_measures(table, crs_sources: CRS)
  end

  def test_guard_fixture_readme_validates
    assert_readme_accepted committed_readme, what: "the committed README"
  end

  def test_guard_readme_with_reworded_designed_bullet_validates
    assert_readme_accepted readme, what: "the README with the reworded #148 Designed bullet"
  end

  def test_guard_fixture_changelog_validates
    validate_changelog!(changelog)
  end

  def test_guard_changelog_with_a_plain_bullet_validates
    [ CHANGELOG_RELEASED_ADDED, CHANGELOG_UNRELEASED_CHANGED ].each do |version_heading, subsection|
      validate_changelog!(changelog_with_bullet(version_heading, subsection, "- A plain synthetic change."))
    end
  end

  def test_guard_committed_readme_and_changelog_are_pure_ascii
    assert_predicate committed_readme, :ascii_only?
    assert_predicate changelog, :ascii_only?
    assert_predicate File.read(COMMITTED_README_PATH, encoding: "UTF-8"), :ascii_only?
    assert_predicate File.read(COMMITTED_CHANGELOG_PATH, encoding: "UTF-8"), :ascii_only?
  end

  def test_guard_built_heading_with_bare_bullets_stays_accepted
    chomped = readme.lines.map(&:chomp)
    assert_includes chomped, CLAIMS::HEADING_BUILT
    assert_includes chomped, "- #{POOR}"
    assert_readme_accepted readme, what: "the Built heading with its bare bullets"
  end

  def test_guard_no_measure_listed_prose_stays_accepted
    line = "No measure is listed because the other platforms still mismatch (see below)."
    assert_includes committed_readme, line
    [ PARITY_HEADING, CLAIMS::HEADING_MATCHES, CLAIMS::HEADING_BUILT ].each do |anchor|
      assert_readme_accepted insert_after(anchor, line), what: "#{line.inspect} under #{anchor}"
    end
  end

  def test_guard_mismatch_prose_naming_a_measure_stays_accepted
    line = "#{POOR} mismatches on epic."
    [ PARITY_HEADING, CLAIMS::HEADING_BUILT ].each do |anchor|
      assert_readme_accepted insert_after(anchor, line), what: "#{line.inspect} under #{anchor}"
    end
  end

  # --- the committed README must drop the wording the block rule rejects ------

  def test_fixture_readme_designed_bullet_no_longer_says_rpms_matches_the_crs_recording
    chomped = committed_readme.lines.map(&:chomp)
    refute chomped.include?(DESIGNED_OLD),
           "the #148 Designed bullet says \"matches\" beside CRS inside a bullet block; reword it"
    assert chomped.include?(DESIGNED_NEW), "the committed README must carry the reworded #148 Designed bullet"
    assert_readme_accepted committed_readme, what: "the committed README"
  end

  # --- 1. soft wrap: the claim spans two lines of one paragraph ---------------

  def test_rejects_soft_wrapped_match_claim_in_parity_section
    text = insert_after(PARITY_HEADING, "#{POOR}, on every platform,", "matches CRS.")
    assert_readme_rejected text, what: "a match claim soft-wrapped over two lines under ## Parity"
  end

  def test_rejects_soft_wrapped_match_claim_in_built_prose
    text = insert_after(CLAIMS::HEADING_BUILT, "#{POOR}, on every platform,", "matches CRS.")
    assert_readme_rejected text, what: "a match claim soft-wrapped over two lines in the Built prose"
  end

  # --- 2. the measure name itself is split by the wrap ------------------------

  def test_rejects_match_claim_whose_measure_name_is_split_by_a_soft_wrap
    text = insert_after(PARITY_HEADING, "Poor Glycemic", "Control matches CRS.")
    assert_readme_rejected text, what: "a match claim whose measure name wraps across two lines"
  end

  # --- 3. a label line, then a list of bare measure names ---------------------

  def test_rejects_match_label_followed_directly_by_a_measure_list
    text = insert_after(PARITY_HEADING, "**Proven to match CRS on all platforms:**", "- #{POOR}")
    assert_readme_rejected text, what: "a match label directly followed by a measure bullet"
  end

  def test_rejects_match_label_followed_by_a_measure_list_after_a_blank_line
    text = insert_after(PARITY_HEADING, "**Proven to match CRS on all platforms:**", "", "- #{POOR}")
    assert_readme_rejected text, what: "a match label ending in a colon, a blank line, then a measure bullet"
  end

  def test_rejects_new_section_whose_label_says_the_listed_measures_match_crs
    text = insert_before(LICENSE_HEADING,
                         "## Verified against CRS", "", "These match CRS on every platform:", "", "- #{POOR}")
    assert_readme_rejected text, what: "a new section after Designed whose label line claims its list matches CRS"
  end

  def test_rejects_new_section_whose_label_is_directly_above_the_measure_list
    text = insert_before(LICENSE_HEADING,
                         "## Verified against CRS", "These match CRS on every platform:", "- #{POOR}")
    assert_readme_rejected text, what: "a new section whose match label sits directly above its measure list"
  end

  # --- 4. the claim is in a heading, the measure in the list under it ---------

  def test_rejects_atx_heading_claiming_its_list_matches_crs
    text = insert_before(LICENSE_HEADING, "## Measures that match CRS", "", "- #{POOR}")
    assert_readme_rejected text, what: "an ATX heading \"Measures that match CRS\" above a measure bullet"
  end

  def test_rejects_setext_heading_claiming_its_list_matches_crs
    # Placed after the License section: a setext heading does not end the Designed section.
    text = insert_before(SECURITY_HEADING, "Matches CRS on every platform", "---", "", "- #{POOR}")
    assert_readme_rejected text, what: "a setext heading \"Matches CRS on every platform\" above a measure bullet"
  end

  # --- 5. markup inside the measure name or the claim words -------------------

  {
    "emphasis_inside_the_measure_name" => "Poor *Glycemic* Control matches CRS.",
    "strong_emphasis_splitting_the_word_crs" => "Poor Glycemic Control matches **C**RS.",
    "code_span_inside_the_measure_name" => "Poor Glycemic `Control` matches CRS.",
    "link_inside_the_measure_name" => "[Poor Glycemic](x) Control matches CRS.",
    "entity_space_inside_the_measure_name" => "Poor&#32;Glycemic Control matches CRS.",
    "entity_letter_inside_the_match_word" => "Poor Glycemic Control &#109;atches CRS.",
    "two_spaces_inside_the_measure_name" => "Poor  Glycemic Control matches CRS.",
    "backslash_escape_inside_the_measure_name" => "Poor Glycemic Contro\\l matches CRS."
  }.each do |label, line|
    define_method(:"test_rejects_match_claim_with_#{label}") do
      text = insert_after(PARITY_HEADING, line)
      assert_readme_rejected text, what: "the line #{line.inspect} under ## Parity"
    end
  end

  # --- 6. non-ASCII or invisible characters anywhere in the README ------------

  def test_rejects_cyrillic_letter_inside_the_match_word
    text = insert_after(PARITY_HEADING, "#{POOR} mat#{CYRILLIC_SMALL_ES}hes CRS.")
    assert_readme_rejected text, what: "a match claim spelled with a Cyrillic letter in \"matches\""
  end

  def test_rejects_no_break_space_inside_the_measure_name
    text = insert_after(PARITY_HEADING, "Poor#{NBSP}Glycemic Control matches CRS.")
    assert_readme_rejected text, what: "a match claim with a no-break space inside the measure name"
  end

  def test_rejects_zero_width_space_inside_the_measure_name
    text = insert_after(PARITY_HEADING, "Poor Glyce#{ZWSP}mic Control matches CRS.")
    assert_readme_rejected text, what: "a match claim with a zero-width space inside the measure name"
  end

  def test_rejects_non_ascii_character_in_readme_text_that_makes_no_claim
    text = insert_after(INSTALL_HEADING, "The gem installs without a na#{I_DIAERESIS}ve vendoring step.")
    assert_readme_rejected text, what: "a non-ASCII character in a README line that makes no claim"
  end

  def test_rejects_invisible_character_in_readme_text_that_makes_no_claim
    text = insert_after(INSTALL_HEADING, "The gem installs with#{ZWSP}out a vendoring step.")
    assert_readme_rejected text, what: "a zero-width space in a README line that makes no claim"
  end

  # --- 7. synonyms for "matches", with a named measure ------------------------

  {
    "agrees_with_crs" => "#{POOR} agrees with CRS on every platform.",
    "is_identical_to_crs_output" => "#{POOR} is identical to CRS output.",
    "equals_crs" => "#{POOR} equals CRS."
  }.each do |label, line|
    define_method(:"test_rejects_claim_that_a_measure_#{label}") do
      text = insert_after(PARITY_HEADING, line)
      assert_readme_rejected text, what: "the line #{line.inspect} under ## Parity"
    end
  end

  # --- 8. a claim smuggled in beside the allowed phrase -----------------------

  # Passes today (the one-line form is already rejected) and must keep passing.
  def test_guard_one_line_match_claim_beside_the_not_yet_phrase_stays_rejected
    line = "#{POOR} was not yet shown to match CRS; it now does match CRS on every platform."
    [ PARITY_HEADING, CLAIMS::HEADING_BUILT ].each do |anchor|
      assert_readme_rejected insert_after(anchor, line), what: "#{line.inspect} under #{anchor}"
    end
  end

  def test_rejects_soft_wrapped_match_claim_smuggled_past_the_not_yet_phrase
    lines = [ "#{POOR} was not yet shown to match CRS;", "it now does match CRS on every platform." ]
    [ PARITY_HEADING, CLAIMS::HEADING_BUILT ].each do |anchor|
      assert_readme_rejected insert_after(anchor, *lines), what: "#{lines.join(" / ").inspect} under #{anchor}"
    end
  end

  def test_rejects_synonym_claim_smuggled_past_the_not_yet_phrase
    line = "#{POOR} was not yet shown to match CRS; it now agrees with CRS on every platform."
    [ PARITY_HEADING, CLAIMS::HEADING_BUILT ].each do |anchor|
      assert_readme_rejected insert_after(anchor, line), what: "#{line.inspect} under #{anchor}"
    end
  end

  # --- 9. CHANGELOG: non-ASCII and invisible characters -----------------------

  def test_changelog_rejects_cyrillic_letter_in_crs
    assert_changelog_rejected "- Every implemented measure matches #{CYRILLIC_CAPITAL_ES}RS on every platform.",
                              what: "a bullet spelling CRS with a Cyrillic capital"
  end

  def test_changelog_rejects_fullwidth_crs
    assert_changelog_rejected "- Every implemented measure matches #{FULLWIDTH_CRS} on every platform.",
                              what: "a bullet spelling CRS in fullwidth letters"
  end

  def test_changelog_rejects_zero_width_space_inside_a_measure_name
    assert_changelog_rejected "- Poor Glyce#{ZWSP}mic Control is proven on every platform.",
                              what: "a bullet with a zero-width space inside a measure name"
  end

  def test_changelog_rejects_soft_hyphen_inside_a_measure_name
    assert_changelog_rejected "- Poor Glyce#{SOFT_HYPHEN}mic Control is proven on every platform.",
                              what: "a bullet with a soft hyphen inside a measure name"
  end

  def test_changelog_rejects_confusable_crs_beside_a_measure_name_broken_by_an_invisible_character
    assert_changelog_rejected "- Poor Glyce#{ZWSP}mic Control matches #{CYRILLIC_CAPITAL_ES}RS on every platform.",
                              what: "a match claim hidden by a Cyrillic letter and a zero-width space"
    assert_changelog_rejected "- Poor Glyce#{SOFT_HYPHEN}mic Control matches #{FULLWIDTH_CRS} on every platform.",
                              what: "a match claim hidden by fullwidth letters and a soft hyphen"
  end
end
