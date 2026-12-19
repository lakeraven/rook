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
    ## [0.1.0] - 2026-12-18

    ### Matches CRS

    No measure is yet shown to match CRS.

    ### Added

    - The four 26.0 influenza patient lists (section 2.3.1.7; rook#275) are read through `NationalGpraReport#patient_list` and `on_patient_list?` (`INFLUENZA_PATIENT_LISTS`), built from the same measure objects as the rates: "with" is the numerator, "without" is the denominator less the numerator and the patients Rook cannot determine, who are listed with the measure's gap reason by `influenza_undetermined_list`. An unknown-status influenza record with no readable date is undetermined, and the lists are frozen. Held-out and DEMO patients are on no list. The lists stay out of `results`, `memberships`, the renderers and the golden master. Evidence: `docs/measures/influenza.md`.

    - HRSA UDS is recorded as the second program under `definitions/` (rook#241, first slice): `definitions/hrsa-uds/program.yaml`, a provenance note for the Uniform Data System (UDS) 2025 Manual (its page count and sha256 pending, nothing invented) and a pending, fail-closed `hrsa-uds` 2025 layout registered with the extractor. The extractor refuses it until a person with the PDF commits its text rendering and a parser exists; the shared lock now pins `hrsa-uds/program.yaml`.

    - Measure classes in `Rook::Crs::Measures` declare the definition clause ids they implement and the release they were verified against (`implements "diabetes-glycemic-control#numerator-2", release: "26.0"`), and `Rook::Definitions::CitationLint` (run by the test suite) fails when a declared clause is missing from its release, when a newer pinned release changes the clause's text, marker, codes or taxonomies, or when a measure class declares nothing. The dossiers in `docs/measures/` cite the clause ids beside their section numbers (rook#235).

    - The 26.0 influenza GPRA measures (Influenza 6 months-17 and Influenza 18+; section 2.3.1) are computed by `Rook::Crs::NationalGpraReport` (`INFLUENZA_MEASURES`, `influenza_results`, `undetermined_influenza_records`, `unclassified_immunizations`) and are not yet twin-verified; they stay out of `results`, `memberships`, the renderers and the golden master. Influenza records with no parseable date are counted and never satisfy a numerator. Evidence: `docs/measures/influenza.md`. Conflicting codings fail closed on every arm (CVX, CPT, POV, contraindication reason), a flu CPT or POV needs `subject.type` Patient when present, and only an active, confirmed contraindication counts (stricter than `FLCONT^BGP0D37`, an owner decision).

    - An influenza CPT NMI refusal counts: a not-done Procedure in `[BGP CPT FLU]` with PCC refusal reason `N`, dated from birth through the period end (`CPTREFT^BGP0UTL1`, rook#273). A same-day refusal of that code that is not itself a clean N refusal cannot be determined.

    - The National GPRA/GPRAMA Report 2026 (v26.0) measure definitions as data under `definitions/` (rook#232, ADR 0004): one reviewable YAML file per measure topic, the denominator populations, an index and one release JSON, every clause traceable to its printed page, with a JSON Schema, a README, a CC0 LICENSE and a lock. `bin/measure-definitions extract` writes them from the pinned text rendering without a network or a PDF; `check` fails when the committed files differ from a fresh extraction.

    - The 26.0 dental GPRA measures (section 2.2) are computed by `Rook::Crs::NationalGpraReport` (`DENTAL_MEASURES`, `dental_results`, `undetermined_dental_records`). Dental records with no date are counted and never satisfy a numerator; V DENTAL `1354` and D1201 to D1205 do not count toward fluoride. Evidence: `docs/measures/dental.md`.

    - The parity population gains synthetic dental facts (a V DENTAL 0180, a V EXAM 30, and patients at the sealant and fluoride age edges), seeded on the twin through DDR FILER, and the golden master and the parity table carry the three dental rows (rook#150). No sealant or fluoride numerator fact is seeded yet (the twin's ADA and CPT files lack those codes), so those two numerators are not yet verified on the twin and read "not yet shown to match CRS" in the parity table.

    - Rook::Crs measures (built, not yet shown to match CRS): Dental Access, Dental Sealants, Topical Fluoride.

    - `Rook::MeasureTrend` evaluates a measure over a baseline period and the trailing 12 months to each given month end, through `MeasureDefinition#evaluate`, and reports each month's rate and change from the baseline in percentage points. A baseline or month with an empty denominator has a nil rate, never 0% and never carried forward (rook#124).

    - A `blood_pressure` report-extract kind loads vitals rows as vital-signs Observations (LOINC 85354-9 with systolic and diastolic components in mm[Hg]) that reference their visit's Encounter, with `etc/report_mappings/vitals.yml` and a sample extract. A blood_pressure mapping must use an AMB, VR, IMP, SS or OBSENC encounter class and keep its systolic, diastolic and unit columns to itself, a row whose systolic is not above its diastolic is rejected, and `Rook::Ingest.load` raises `DuplicateVisitError` when two report extracts carry the same visit (compared by patient reference and start calendar date; malformed Encounters are skipped). In a mapping with a `blood_pressure` entry, a repeated reading, diagnosis or procedure on a later row adds nothing and keeps the first row's lineage, and a repeated lab collapses only when its value and unit are equal, so one extract can carry a visit's diagnoses beside its readings. Another entry's `patient` cannot name the blood pressure columns. Patient, other vitals and survey kinds remain follow-ups on #193.

    - `Rook::SiteProfile` maps a non-RPMS site's department, location, or encounter-type codes onto the IHS clinic code and encounter class at the ingest seam. In Hospital stays undetermined until that contract gap closes.

    - The golden master recorded from the twin covers every implemented measure, and the committed parity table is complete. The recorder reports unmapped and incomplete measures (rook#242).

    - `Rook::Crs::NationalGpraReport` accepts `site_profile:` (a `Rook::SiteProfile::Application`) in place of `resources:`, and reports `site_profile_version`, `undetermined_encounters` and `undetermined_patients`. A patient with an undetermined Encounter is held out of every measure, neither in nor out. `ReportRenderer` names the profile version, adds a "Could not determine" section, and reads every measure not verified while any patient is held out or any undetermined Encounter row is listed. A report refuses a profile version that is empty, not a String, or carries whitespace at its edges or invisible characters; `Rook::SiteProfile.load` also rejects line and paragraph separators. A continuity run built from a report with held-out patients is unreadable, so a comparison reads not determined rather than "left" (rook#173). A reference resolves to its last non-empty segment after one trailing `/_history/VERSION` is removed, so `Patient/ID/_history/VERSION` resolves to its patient; an undetermined Encounter that resolves to no patient is counted in `unattributed_undetermined_encounters` and holds every patient out (a Patient with a blank id is left out). A version of invisible, default-ignorable or blank-filler characters is refused, and `SiteProfile` reads a lone Hash `extension` marker as a list.

    - The README and CHANGELOG match lists are checked against the parity table (rook#207). A measure is listed only when the table reports a match and every platform agrees with the recording, and each entry names the recording's version, BGP build and twin image. The table's `golden_master` now carries them for a recording.

    - Rails-free compute library that boots on plain Ruby (Ruby 4.0 or newer). A host application supplies persistence and HTTP.

    - Rook::Crs measures (built, not yet shown to match CRS): Poor Glycemic Control, Good Glycemic Control, Controlling High Blood Pressure, Depression Screening 12-17, Depression Screening 18+.

    - NDJSON ingest through `Rook::Ingest::NdjsonFeed`, merged by `Rook::Ingest.load`, and CSV report extracts through `Rook::Ingest::TabularFeed`.

    - National GPRA report (`Rook::Crs::NationalGpraReport`) with text and HTML rendering (`Rook::Crs::ReportRenderer`), and summary FHIR MeasureReport output (`Rook::MeasureResult`).

    - Parity table (`features/parity/report/parity_table.md`) comparing a synthetic population across platforms against a hand-written fixture golden master; measures are not yet shown to match CRS.

    - `Rook::Demo`, a UDS-shaped preview over synthetic FHIR, separate from Rook::Crs.

    - The test suite builds the gem, installs it into a temporary gem home, and boots it with plain Ruby.

    ### Changed

    - Rook::Crs measure ids (and so their MeasureReport canonical URLs) move from the superseded v25 measure ids to v26 measure ids, and the parity Cucumber tag moves from the superseded v25 tag to the v26 tag. No measure logic changed.

    [Unreleased]: https://github.com/lakeraven/rook/compare/v0.1.0...HEAD
    [0.1.0]: https://github.com/lakeraven/rook/releases/tag/v0.1.0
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
    matching = table.fetch("measures").select { |row| row.fetch("crs_parity") == TABLE::MATCHES_CRS }
                    .map { |row| row.fetch("measure") }
    refute_empty matching
    refute_includes matching, "Dental Sealants"
    refute_includes matching, "Topical Fluoride"
    assert_equal matching, proven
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
