# frozen_string_literal: true

require "json"

require "test_helper"
require_relative "support/release_changelog"
require_relative "../features/readme/support/readme_claims"
require_relative "../features/parity/support/parity_table"

# rook#207: README and CHANGELOG may name a measure as matching CRS only when
# the parity table proves it. Proven means: golden_master.source is an accepted
# CRS source, the row's crs_parity is "matches CRS", every #151 condition holds
# on all six platforms, and golden_master carries crs_version, bgp_build and
# twin_image. A claim is the bullet
#   - <Measure> (CRS <crs_version>, BGP build <bgp_build>, twin image <twin_image>)
# with values equal to the table's golden_master.
class ReleaseClaimsParityTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  README_PATH = File.join(ROOT, "README.md").freeze
  CHANGELOG_PATH = File.join(ROOT, "CHANGELOG.md").freeze
  PARITY_TABLE_JSON = File.join(ROOT, "features/parity/report/parity_table.json").freeze
  # rook#255: the committed table now proves every measure. The synthetic
  # cases start from the pre-#255 table, which proves none (frozen fixture).
  FIXTURE_TABLE_JSON = File.join(ROOT, "test/fixtures/release_claims/parity_table_before_rook255.json").freeze
  RECORDING_PATH = File.join(ROOT, "features/parity/golden/crs-v26-2025-01-01_2025-12-31.json").freeze

  CLAIMS = ReadmeHarness::ReadmeClaims
  TABLE = ParityHarness::ParityTable
  PLATFORMS = CLAIMS::PLATFORMS
  CRS = %w[crs].freeze
  GLYCEMIC = "Poor Glycemic Control"
  DEPRESSION = "Depression Screening 12-17"
  METADATA_KEYS = %w[crs_version bgp_build twin_image].freeze
  VERSION = "0.1.0"
  NOT_A_MEASURE = "is not a parity table measure"
  NO_MATCH = "No measure is yet shown to match CRS."

  # --- table builders -------------------------------------------------------

  def committed_table
    JSON.parse(File.read(PARITY_TABLE_JSON, encoding: "UTF-8"))
  end

  def fixture_table
    JSON.parse(File.read(FIXTURE_TABLE_JSON, encoding: "UTF-8"))
  end

  def recording
    @recording ||= JSON.parse(File.read(RECORDING_PATH, encoding: "UTF-8"))
  end

  def recording_metadata
    {
      "crs_version" => TABLE::CRS_VERSION,
      "bgp_build" => recording.fetch("bgp_build"),
      "twin_image" => recording.fetch("twin_image")
    }
  end

  # The pre-#255 table with the recording's metadata on golden_master, so the
  # synthetic cases do not depend on the committed JSON being regenerated.
  def base_table
    table = fixture_table
    table["golden_master"] = table.fetch("golden_master").merge(recording_metadata)
    table
  end

  def row(table, name)
    table.fetch("measures").find { |entry| entry.fetch("measure") == name }
  end

  # Every platform determined, no mismatch, counts equal to golden.
  def match_all_platforms!(table, name)
    entry = row(table, name)
    golden = entry.fetch("golden")
    entry["cells"] = PLATFORMS.to_h do |platform|
      [ platform, {
        "status" => "determined",
        "numerator" => golden.fetch("numerator"),
        "denominator" => golden.fetch("denominator"),
        "exclusion" => golden["exclusion"],
        "mismatch_count" => 0,
        "mismatches" => []
      } ]
    end
    table
  end

  def proven_table(*names)
    table = base_table
    names.each do |name|
      match_all_platforms!(table, name)
      row(table, name)["crs_parity"] = TABLE::MATCHES_CRS
    end
    table
  end

  # Scenario 2: all platforms agree but the suite does not report a CRS match.
  def unproven_depression_table
    table = base_table
    match_all_platforms!(table, DEPRESSION)
    row(table, DEPRESSION)["crs_parity"] = TABLE::NOT_YET_CRS
    table
  end

  def proven(table, crs_sources: CRS)
    CLAIMS.proven_measures(table, crs_sources: crs_sources)
  end

  def measure_names(table)
    table.fetch("measures").map { |entry| entry.fetch("measure") }
  end

  def claim_bullet(name, metadata)
    "- #{name} (CRS #{metadata.fetch("crs_version")}, BGP build #{metadata.fetch("bgp_build")}, " \
      "twin image #{metadata.fetch("twin_image")})"
  end

  # --- README ---------------------------------------------------------------

  def readme_doc(table, matches_lines:, matched: [])
    built = (measure_names(table) - matched).map { |name| "- #{name}" }
    <<~MD
      # Rook

      ## Matches CRS

      The population is synthetic. See features/parity/report/parity_table.md.

      #{matches_lines.join("\n")}

      ## Built, not yet shown to match CRS

      #{built.join("\n")}

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
  end

  def readme_errors(table, matches_lines:, matched: [])
    CLAIMS.validate(readme_doc(table, matches_lines: matches_lines, matched: matched), table, crs_sources: CRS)
          .matches_errors
  end

  def assert_claim_parsed(errors)
    assert errors.none? { |line| line.include?(NOT_A_MEASURE) },
           "a claim bullet must be read as measure plus provenance, got:\n#{errors.join("\n")}"
  end

  # --- CHANGELOG ------------------------------------------------------------

  def changelog_doc(matches_body)
    <<~MD
      # Changelog

      ## [#{VERSION}] - 2026-12-07

      ### Matches CRS

      #{matches_body}

      ### Added

      - Initial release.
    MD
  end

  def validate_changelog!(matches_body, table, golden_master: table["golden_master"], proven_measures: proven(table))
    ReleaseChangelog.validate!(
      changelog_doc(matches_body),
      proven_measures: proven_measures,
      parity_measures: measure_names(table),
      golden_master: golden_master,
      current_version: VERSION
    )
  end

  def reject_changelog!(matches_body, table, **options)
    assert_raises(ReleaseChangelog::ValidationError) { validate_changelog!(matches_body, table, **options) }
  end

  # --- accepted CRS source --------------------------------------------------

  def test_recorded_crs_is_the_accepted_source_and_fixture_never_is
    assert_equal CRS, CLAIMS::CRS_SOURCES
    assert_includes CLAIMS::NEVER_CRS_SOURCES, "fixture"
    refute_includes CLAIMS::CRS_SOURCES, "fixture"
  end

  # --- B. proven_measures: single source of truth ---------------------------

  # rook#255: every platform matches CRS, so the committed table proves each
  # measure whose row reads matches CRS. Dental Sealants and Topical Fluoride
  # have empty CRS numerators and stay unproven. The pre-#255 fixture still
  # proves none.
  def test_proven_measures_is_every_measure_the_committed_table_reads_as_matching_crs
    table = committed_table
    matching = table.fetch("measures").select { |entry| entry.fetch("crs_parity") == TABLE::MATCHES_CRS }
                    .map { |entry| entry.fetch("measure") }
    refute_empty matching
    refute_includes matching, "Dental Sealants"
    refute_includes matching, "Topical Fluoride"
    assert_equal matching, proven(table)
    assert_equal [], proven(fixture_table)
    assert_equal [], proven(base_table)
  end

  def test_proven_measures_lists_measure_matching_on_every_platform_with_crs_parity_and_metadata
    assert_equal [ GLYCEMIC ], proven(proven_table(GLYCEMIC))
  end

  def test_proven_measures_keeps_table_order
    table = proven_table(DEPRESSION, GLYCEMIC)
    assert_equal [ GLYCEMIC, DEPRESSION ], proven(table)
  end

  def test_proven_measures_excludes_row_not_yet_shown_to_match_crs
    assert_equal [], proven(unproven_depression_table)

    table = proven_table(GLYCEMIC, DEPRESSION)
    row(table, DEPRESSION)["crs_parity"] = TABLE::NOT_YET_CRS
    assert_equal [ GLYCEMIC ], proven(table)
  end

  def test_proven_measures_excludes_row_that_does_not_match_crs
    table = proven_table(GLYCEMIC)
    row(table, GLYCEMIC)["crs_parity"] = TABLE::DOES_NOT_MATCH_CRS
    assert_equal [], proven(table)
  end

  def test_proven_measures_excludes_row_without_crs_parity
    table = proven_table(GLYCEMIC)
    row(table, GLYCEMIC).delete("crs_parity")
    assert_equal [], proven(table)
  end

  def test_proven_measures_excludes_fixture_source_even_when_allowlisted
    table = proven_table(GLYCEMIC)
    table["golden_master"]["source"] = "fixture"
    assert_equal [], proven(table)
    assert_equal [], proven(table, crs_sources: %w[fixture crs])
  end

  def test_proven_measures_excludes_source_that_is_not_accepted
    table = proven_table(GLYCEMIC)
    assert_equal [], proven(table, crs_sources: [])

    table["golden_master"].delete("source")
    assert_equal [], proven(table)
  end

  def test_proven_measures_excludes_missing_or_empty_golden_master_metadata
    METADATA_KEYS.each do |key|
      missing = proven_table(GLYCEMIC)
      missing["golden_master"].delete(key)
      assert_equal [], proven(missing), "golden_master without #{key} must prove nothing"

      [ nil, "", "  " ].each do |blank|
        empty = proven_table(GLYCEMIC)
        empty["golden_master"][key] = blank
        assert_equal [], proven(empty), "golden_master #{key} #{blank.inspect} must prove nothing"
      end
    end
  end

  def test_proven_measures_excludes_measure_with_one_platform_mismatch
    PLATFORMS.each do |platform|
      table = proven_table(GLYCEMIC)
      cell = row(table, GLYCEMIC).fetch("cells").fetch(platform)
      cell["mismatch_count"] = 1
      cell["mismatches"] = [ { "parity_id" => "RP001", "population" => "numerator", "rook" => false,
                               "golden" => true, "cause" => "supplemental-fact", "note" => "Synthetic." } ]
      assert_equal [], proven(table), "a #{platform} mismatch must leave the measure unproven"
    end
  end

  def test_proven_measures_excludes_measure_with_undetermined_platform_or_incomplete_table
    undetermined = proven_table(GLYCEMIC)
    row(undetermined, GLYCEMIC).fetch("cells").fetch("cerner")["status"] = "not determined"
    assert_equal [], proven(undetermined)

    incomplete = proven_table(GLYCEMIC)
    incomplete["complete"] = false
    incomplete["incomplete_reasons"] = [ "Synthetic reason." ]
    assert_equal [], proven(incomplete)
  end

  # --- C. README entries ----------------------------------------------------

  def test_readme_accepts_proven_measure_with_crs_version_bgp_build_and_twin_image
    table = proven_table(GLYCEMIC)
    errors = readme_errors(table, matches_lines: [ claim_bullet(GLYCEMIC, table.fetch("golden_master")) ],
                                  matched: [ GLYCEMIC ])
    assert_empty errors, errors.join("\n")
  end

  def test_readme_rejects_proven_measure_left_out_of_matches_crs
    table = proven_table(GLYCEMIC)
    errors = readme_errors(table, matches_lines: [])
    assert errors.any? { |line| line.include?(GLYCEMIC) },
           "a proven measure must be listed under Matches CRS, got:\n#{errors.join("\n")}"
  end

  def test_readme_rejects_bare_bullet_without_provenance
    table = proven_table(GLYCEMIC)
    errors = readme_errors(table, matches_lines: [ "- #{GLYCEMIC}" ], matched: [ GLYCEMIC ])
    assert errors.any? { |line| line.include?(GLYCEMIC) },
           "a claim without CRS version, BGP build and twin image must fail, got:\n#{errors.join("\n")}"
  end

  def test_readme_rejects_claim_whose_provenance_differs_from_the_table
    table = proven_table(GLYCEMIC)
    metadata = table.fetch("golden_master")
    {
      "crs_version" => "25.0",
      "bgp_build" => "SYNTHETIC REPORTING 26.0",
      "twin_image" => "registry.invalid/synthetic-twin:other"
    }.each do |key, wrong|
      errors = readme_errors(table, matches_lines: [ claim_bullet(GLYCEMIC, metadata.merge(key => wrong)) ],
                                    matched: [ GLYCEMIC ])
      assert_claim_parsed(errors)
      assert errors.any? { |line| line.include?(GLYCEMIC) && line.include?(metadata.fetch(key)) },
             "a wrong #{key} must fail naming the measure and the table's value, got:\n#{errors.join("\n")}"
    end
  end

  def test_readme_rejects_claim_for_measure_the_suite_does_not_show_as_matching
    table = unproven_depression_table
    bare = readme_errors(table, matches_lines: [ "- #{DEPRESSION}" ], matched: [ DEPRESSION ])
    assert bare.any? { |line| line.include?(DEPRESSION) }, "expected a failure naming #{DEPRESSION}"

    claimed = readme_errors(table, matches_lines: [ claim_bullet(DEPRESSION, table.fetch("golden_master")) ],
                                   matched: [ DEPRESSION ])
    assert_claim_parsed(claimed)
    assert claimed.any? { |line| line.include?(DEPRESSION) && line.include?(TABLE::NOT_YET_CRS) },
           "the failure must name the measure and its crs_parity, got:\n#{claimed.join("\n")}"
  end

  def test_readme_rejects_claim_when_table_metadata_is_missing
    METADATA_KEYS.each do |key|
      table = proven_table(GLYCEMIC)
      bullet = claim_bullet(GLYCEMIC, table.fetch("golden_master"))
      table["golden_master"].delete(key)
      errors = readme_errors(table, matches_lines: [ bullet ], matched: [ GLYCEMIC ])
      assert_claim_parsed(errors)
      assert errors.any? { |line| line.include?(GLYCEMIC) && line.include?(key) },
             "a claim against a table without golden_master.#{key} must fail naming it, got:\n#{errors.join("\n")}"
    end
  end

  # --- C. CHANGELOG entries -------------------------------------------------

  def test_changelog_accepts_proven_measure_with_bgp_build_and_twin_image
    table = proven_table(GLYCEMIC)
    validate_changelog!(claim_bullet(GLYCEMIC, table.fetch("golden_master")), table)
  end

  def test_changelog_rejects_current_version_without_proven_measure
    error = reject_changelog!(NO_MATCH, proven_table(GLYCEMIC))
    assert_match(/#{Regexp.escape(GLYCEMIC)}/, error.message)
  end

  def test_changelog_rejects_bare_bullet_without_provenance
    error = reject_changelog!("- #{GLYCEMIC}", proven_table(GLYCEMIC))
    assert_match(/#{Regexp.escape(GLYCEMIC)}/, error.message)
  end

  def test_changelog_rejects_claim_whose_provenance_differs_from_the_table
    table = proven_table(GLYCEMIC)
    metadata = table.fetch("golden_master")
    {
      "crs_version" => "25.0",
      "bgp_build" => "SYNTHETIC REPORTING 26.0",
      "twin_image" => "registry.invalid/synthetic-twin:other"
    }.each do |key, wrong|
      error = reject_changelog!(claim_bullet(GLYCEMIC, metadata.merge(key => wrong)), table)
      assert_includes error.message, GLYCEMIC
      assert_includes error.message, metadata.fetch(key), "a wrong #{key} must fail naming the table's value"
    end
  end

  def test_changelog_rejects_claim_for_measure_the_suite_does_not_show_as_matching
    table = unproven_depression_table
    [ "- #{DEPRESSION}", claim_bullet(DEPRESSION, table.fetch("golden_master")) ].each do |bullet|
      error = reject_changelog!(bullet, table)
      assert_match(/#{Regexp.escape(DEPRESSION)}/, error.message)
      assert_match(/not in the proven measure set/, error.message)
    end
  end

  def test_changelog_rejects_claim_without_golden_master_metadata
    table = proven_table(GLYCEMIC)
    bullet = claim_bullet(GLYCEMIC, table.fetch("golden_master"))
    reject_changelog!(bullet, table, golden_master: nil, proven_measures: [ GLYCEMIC ])

    METADATA_KEYS.each do |key|
      [ :delete, nil, "" ].each do |blank|
        metadata = table.fetch("golden_master").dup
        blank == :delete ? metadata.delete(key) : metadata[key] = blank
        reject_changelog!(bullet, table, golden_master: metadata, proven_measures: [ GLYCEMIC ])
      end
    end
  end

  def test_changelog_rejects_prose_beside_a_provenance_bullet
    table = proven_table(GLYCEMIC)
    body = "#{claim_bullet(GLYCEMIC, table.fetch("golden_master"))}\n\nShown on the synthetic population."
    error = reject_changelog!(body, table)
    assert_match(/must not contain prose/, error.message)
  end

  def test_changelog_accepts_no_match_statement_when_table_proves_nothing
    validate_changelog!(NO_MATCH, base_table)
    validate_changelog!(NO_MATCH, fixture_table)
  end

  # --- committed files ------------------------------------------------------

  def section_bullets(text, heading, ends_at)
    lines = text.each_line.map(&:chomp)
    start = lines.index(heading)
    return [] unless start

    lines[(start + 1)..].take_while { |line| !line.match?(ends_at) }.grep(/\A- /)
  end

  def committed_readme_claims
    section_bullets(File.read(README_PATH, encoding: "UTF-8"), CLAIMS::HEADING_MATCHES, /\A(?:# |## )/)
  end

  # rook#255: the current claims live in the [Unreleased] entry when it comes
  # first (a released entry is history), else in the current-version entry.
  def committed_changelog_claims
    lines = File.read(CHANGELOG_PATH, encoding: "UTF-8").each_line.map(&:chomp)
    first_version = lines.find { |line| line.start_with?("## ") }
    heading = first_version&.start_with?("## [Unreleased]") ? "## [Unreleased]" : "## [#{Rook::VERSION}]"
    start = lines.index { |line| line.start_with?(heading) }
    return [] unless start

    entry = lines[(start + 1)..].take_while { |line| !line.match?(/\A(?:# |## )/) }
    section_bullets(entry.join("\n"), ReleaseChangelog::MATCHES_CRS_LINE, /\A### /)
  end

  def test_committed_readme_and_changelog_list_exactly_the_proven_measures
    table = committed_table
    expected = proven(table).map { |name| claim_bullet(name, table.fetch("golden_master")) }

    assert_equal expected, committed_readme_claims, "README Matches CRS must list the proven measures"
    assert_equal expected, committed_changelog_claims,
                 "CHANGELOG [Unreleased] (or #{Rook::VERSION}) Matches CRS must list the proven measures"
    assert_equal committed_readme_claims, committed_changelog_claims
  end

  def test_committed_changelog_validates_against_parity_table_metadata
    table = committed_table
    ReleaseChangelog.validate_file!(
      CHANGELOG_PATH,
      proven_measures: proven(table),
      parity_measures: measure_names(table),
      golden_master: table["golden_master"],
      current_version: Rook::VERSION
    )
  end
end
