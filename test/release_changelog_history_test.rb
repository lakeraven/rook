# frozen_string_literal: true

require "json"

require "test_helper"
require_relative "support/release_changelog"
require_relative "../features/readme/support/readme_claims"
require_relative "../features/parity/support/parity_table"

# rook#255 gate round 1: a released CHANGELOG entry is history. 0.1.0 did not
# read supplemental facts, so its "### Matches CRS" must keep saying no measure
# is shown to match CRS. The measures rook#255 proves are claimed in the
# [Unreleased] entry, and the validator reads the current claims from
# [Unreleased] when it comes first, else from the current-version entry.
class ReleaseChangelogHistoryTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  CHANGELOG_PATH = File.join(ROOT, "CHANGELOG.md").freeze
  PARITY_TABLE_JSON = File.join(ROOT, "features/parity/report/parity_table.json").freeze
  RECORDING_PATH = File.join(ROOT, "features/parity/golden/crs-v26-2025-01-01_2025-12-31.json").freeze

  CLAIMS = ReadmeHarness::ReadmeClaims
  TABLE = ParityHarness::ParityTable
  CRS = %w[crs].freeze
  VERSION = "0.1.0"
  NO_MATCH = "No measure is yet shown to match CRS."
  GLYCEMIC = "Poor Glycemic Control"

  # The [0.1.0] section exactly as released (origin/main), up to end of file.
  RELEASED_0_1_0 = <<~MD
    ## [0.1.0] - 2026-12-07

    ### Matches CRS

    No measure is yet shown to match CRS.

    ### Added

    - Rails-free compute library that boots on plain Ruby (Ruby 4.0 or newer). A host application supplies persistence and HTTP.
    - Rook::Crs measures (built, not yet shown to match CRS): Poor Glycemic Control, Good Glycemic Control, Controlling High Blood Pressure, Depression Screening 12-17, Depression Screening 18+.
    - NDJSON ingest through `Rook::Ingest::NdjsonFeed`, merged by `Rook::Ingest.load`, and CSV report extracts through `Rook::Ingest::TabularFeed`.
    - National GPRA report (`Rook::Crs::NationalGpraReport`) with text and HTML rendering (`Rook::Crs::ReportRenderer`), and summary FHIR MeasureReport output (`Rook::MeasureResult`).
    - Parity table (`features/parity/report/parity_table.md`) comparing a synthetic population across platforms against a hand-written fixture golden master; measures are not yet shown to match CRS.
    - `Rook::Demo`, a UDS-shaped preview over synthetic FHIR, separate from Rook::Crs.
    - The test suite builds the gem, installs it into a temporary gem home, and boots it with plain Ruby.
  MD

  def changelog_text
    File.read(CHANGELOG_PATH, encoding: "UTF-8")
  end

  def committed_table
    JSON.parse(File.read(PARITY_TABLE_JSON, encoding: "UTF-8"))
  end

  def recording
    @recording ||= JSON.parse(File.read(RECORDING_PATH, encoding: "UTF-8"))
  end

  def metadata
    {
      "crs_version" => TABLE::CRS_VERSION,
      "bgp_build" => recording.fetch("bgp_build"),
      "twin_image" => recording.fetch("twin_image")
    }
  end

  def claim(name)
    "- #{name} (CRS #{metadata.fetch("crs_version")}, BGP build #{metadata.fetch("bgp_build")}, " \
      "twin image #{metadata.fetch("twin_image")})"
  end

  def section(text, heading)
    lines = text.each_line.to_a
    start = lines.index { |line| line.chomp.start_with?(heading) }
    return nil unless start

    rest = lines[(start + 1)..].take_while { |line| !line.match?(/\A(?:# |## )/) }
    ([ lines[start] ] + rest).join
  end

  def matches_crs_body(section_text)
    lines = section_text.each_line.map(&:chomp)
    start = lines.index(ReleaseChangelog::MATCHES_CRS_LINE)
    return [] unless start

    lines[(start + 1)..].take_while { |line| !line.match?(/\A#{Regexp.escape("###")} /) }
                        .reject { |line| line.strip.empty? }
  end

  # --- committed CHANGELOG ----------------------------------------------------

  def test_released_0_1_0_section_is_unchanged_from_the_release
    assert_equal RELEASED_0_1_0, section(changelog_text, "## [0.1.0]"),
                 "the released [0.1.0] entry is history and must stay exactly as released"
  end

  def test_released_0_1_0_still_says_no_measure_matches_crs
    assert_equal [ NO_MATCH ], matches_crs_body(section(changelog_text, "## [0.1.0]"))
  end

  def test_unreleased_entry_comes_first_and_lists_the_proven_measures
    entries = ReleaseChangelog.parse(changelog_text)
    assert_equal "Unreleased", entries.first.fetch(:version)

    table = committed_table
    proven = CLAIMS.proven_measures(table, crs_sources: CRS)
    assert_equal TABLE::MEASURES, proven
    assert_equal proven.map { |name| claim(name) }, matches_crs_body(section(changelog_text, "## [Unreleased]"))
  end

  def test_claims_entry_is_unreleased_when_first
    entry = ReleaseChangelog.new(changelog_text).claims_entry(current_version: Rook::VERSION)
    assert_equal "Unreleased", entry.fetch(:version)
  end

  # --- validator: where the current claims are read --------------------------

  def doc(unreleased_matches:, released_matches:)
    unreleased = if unreleased_matches
      <<~MD
        ## [Unreleased]

        ### Added

        - Synthetic change.

        ### Matches CRS

        #{unreleased_matches}

      MD
    end
    <<~MD
      # Changelog

      #{unreleased}## [#{VERSION}] - 2026-12-07

      ### Matches CRS

      #{released_matches}

      ### Added

      - Initial release.
    MD
  end

  def validate!(text, proven:)
    ReleaseChangelog.validate!(
      text,
      proven_measures: proven,
      parity_measures: TABLE::MEASURES,
      golden_master: metadata,
      current_version: VERSION
    )
  end

  def test_accepts_proven_claims_in_unreleased_with_released_entry_saying_no_match
    validate!(doc(unreleased_matches: claim(GLYCEMIC), released_matches: NO_MATCH), proven: [ GLYCEMIC ])
  end

  def test_rejects_unreleased_no_match_when_measures_are_proven
    error = assert_raises(ReleaseChangelog::ValidationError) do
      validate!(doc(unreleased_matches: NO_MATCH, released_matches: claim(GLYCEMIC)), proven: [ GLYCEMIC ])
    end
    assert_match(/#{Regexp.escape(GLYCEMIC)}/, error.message)
  end

  def test_rejects_unreleased_claim_without_provenance
    assert_raises(ReleaseChangelog::ValidationError) do
      validate!(doc(unreleased_matches: "- #{GLYCEMIC}", released_matches: NO_MATCH), proven: [ GLYCEMIC ])
    end
  end

  def test_rejects_unreleased_list_that_differs_from_proven
    other = "Good Glycemic Control"
    assert_raises(ReleaseChangelog::ValidationError) do
      validate!(doc(unreleased_matches: claim(GLYCEMIC), released_matches: NO_MATCH), proven: [ GLYCEMIC, other ])
    end
  end

  def test_released_entry_may_not_claim_an_unproven_measure
    assert_raises(ReleaseChangelog::ValidationError) do
      validate!(doc(unreleased_matches: NO_MATCH, released_matches: claim(GLYCEMIC)), proven: [])
    end
  end

  def test_without_unreleased_the_current_version_entry_carries_the_claims
    validate!(doc(unreleased_matches: nil, released_matches: claim(GLYCEMIC)), proven: [ GLYCEMIC ])
    assert_raises(ReleaseChangelog::ValidationError) do
      validate!(doc(unreleased_matches: nil, released_matches: NO_MATCH), proven: [ GLYCEMIC ])
    end
  end
end
