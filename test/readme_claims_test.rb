# frozen_string_literal: true

require "test_helper"
require_relative "../features/readme/support/readme_claims"
require_relative "../features/readme/support/private_boundary"
require_relative "../features/parity/support/population_renderer"

class ReadmeClaimsTest < Minitest::Test
  MEASURE_A = "Synthetic Measure A"
  MEASURE_B = "Synthetic Measure B"
  PLATFORMS = ReadmeHarness::ReadmeClaims::PLATFORMS
  ACCEPTED_SOURCES = %w[crs-recorded].freeze

  def valid_readme(matches:, built: [], designed: [ "#99 Synthetic roadmap item" ])
    <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      #{matches.map { |m| "- #{m}" }.join("\n")}

      ## Built, not yet shown to match CRS

      #{built.map { |m| "- #{m}" }.join("\n")}

      ## Designed, not built

      #{designed.map { |d| "- #{d}" }.join("\n")}
    MD
  end

  def determined_cell(mismatches: [])
    {
      "status" => "determined",
      "numerator" => 0,
      "denominator" => 0,
      "exclusion" => nil,
      "mismatch_count" => mismatches.size,
      "mismatches" => mismatches
    }
  end

  def table_hash(measures:, source: "crs-recorded", complete: true, platforms: PLATFORMS,
                 incomplete_reasons: [], cell_builder: nil)
    builder = cell_builder || ->(_measure) { PLATFORMS.to_h { |platform| [ platform, determined_cell ] } }
    {
      "golden_master" => { "source" => source, "description" => "Synthetic parity golden master." },
      "complete" => complete,
      "incomplete_reasons" => incomplete_reasons,
      "platforms" => platforms,
      "measures" => measures.map do |name|
        {
          "measure" => name,
          "golden" => { "numerator" => 0, "denominator" => 0, "exclusion" => nil },
          "cells" => builder.call(name)
        }
      end
    }
  end

  def validate(readme, table, crs_sources: [])
    ReadmeHarness::ReadmeClaims.validate(readme, table, crs_sources: crs_sources)
  end

  def test_rule_raw_html_outside_fence_is_error_with_line_number
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook",
      "# Rook\n\n<!-- hide -->\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("raw HTML") && line.include?("line") }
  end

  def test_rule_heading_order_matches_built_designed
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      - #{MEASURE_A}

      ## Designed, not built

      - #99 Synthetic roadmap item

      ## Built, not yet shown to match CRS

      - #{MEASURE_B}
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must appear in order") }
  end

  def test_rule_empty_table_measures_is_error
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("measures must not be empty") }
  end

  def test_rule_claimed_measure_requires_empty_incomplete_reasons
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      incomplete_reasons: [ "Synthetic incomplete note." ]
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("incomplete_reasons") }
  end

  def test_rule_claimed_measure_requires_exclusion_to_match_golden
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    drift_cell = determined_cell.merge("exclusion" => 1)
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) {
        PLATFORMS.to_h { |platform| [ platform, name == MEASURE_A ? drift_cell : determined_cell ] }
      }
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("exclusion") }
  end

  def test_rule_1_fenced_heading_does_not_end_section_and_fence_in_section_is_error
    readme = <<~MD
      # Rook

      ```
      ## Matches CRS
      ```

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      ```
      hidden fence
      ```

      - #{MEASURE_A}

      ## Built, not yet shown to match CRS

      - #{MEASURE_B}

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("fenced code blocks") },
           "expected fence-in-section error, got: #{errors.all_errors.inspect}"
    refute errors.matches_errors.any? { |line| line.include?("missing heading") }
  end

  def test_indented_fence_opener_with_column_zero_closer_flags_duplicate_matches_heading
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      - #{MEASURE_A}

       ```
      ## Matches CRS

      - Hidden Measure

      ```

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      - #{MEASURE_A}

      ## Built, not yet shown to match CRS

      - #{MEASURE_B}

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("Matches CRS") && line.include?("exactly once") },
           "expected duplicate Matches CRS heading, got: #{errors.all_errors.inspect}"
  end

  def test_heading_variant_with_trailing_hashes_is_the_canonical_heading
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "## Matches CRS",
      "## Matches CRS ##"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "crs-recorded", complete: true)
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert_empty errors, errors.join("\n")
  end

  def test_heading_variant_with_leading_space_duplicates_canonical_heading
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "## Matches CRS\n",
      "## Matches CRS\n\n ## Matches CRS\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("Matches CRS") && line.include?("exactly once") }
  end

  def test_rule_2_rejects_indented_dash_and_table_rows_in_checked_sections
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "- #{MEASURE_A}",
      "  - #{MEASURE_A}"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("list marker") }

    table_readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "Synthetic population.",
      "| Synthetic | row |\nSynthetic population."
    )
    errors = validate(table_readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("list marker") }
  end

  def test_rule_4_designed_bullets_require_issue_reference_prefix
    readme = valid_readme(matches: [], built: [ MEASURE_B ], designed: [ "Synthetic roadmap item without issue" ])
    table = table_hash(measures: [ MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.designed_errors.any? { |line| line.include?("must start with an issue reference") }
  end

  def test_rule_6_crs_sources_allowlist_rejects_fixture_and_accepts_configured_source
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "fixture", complete: true)
    errors = validate(readme, table, crs_sources: [])
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("not an accepted CRS source") }

    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("fixture") }
  end

  def test_rule_7_complete_must_be_boolean_true
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "crs-recorded", complete: "true")
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("not complete") }
  end

  def test_rule_8_platforms_constant_matches_renderer_and_cells_cover_all_platforms
    assert_equal ParityHarness::PopulationRenderer::PLATFORMS, ReadmeHarness::ReadmeClaims::PLATFORMS

    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], platforms: [])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("platforms must equal") }

    partial_cells = PLATFORMS[0..-2].to_h { |platform| [ platform, determined_cell ] }
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) { name == MEASURE_A ? partial_cells : PLATFORMS.to_h { |p| [ p, determined_cell ] } }
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("cells must include exactly") }
  end

  def test_rule_9_zero_mismatches_required_on_every_platform
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])

    explained = determined_cell(mismatches: [ { "cause" => "Synthetic explanation.", "parity_id" => "RP001" } ])
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) {
        PLATFORMS.to_h { |platform| [ platform, name == MEASURE_A ? explained : determined_cell ] }
      }
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("must have no mismatches") }

    bad_count = determined_cell.merge("mismatch_count" => 4, "mismatches" => [])
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) {
        PLATFORMS.to_h { |platform| [ platform, name == MEASURE_A ? bad_count : determined_cell ] }
      }
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("mismatch_count must equal") }
  end

  def test_rejects_fixture_golden_master_for_claimed_measure
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "fixture", complete: true)
    errors = validate(readme, table, crs_sources: [])
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("not an accepted CRS source") }
  end

  def test_rejects_incomplete_table_for_claimed_measure
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "crs-recorded", complete: false)
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("not complete") }
  end

  def test_rejects_missing_golden_master_source_for_claimed_measure
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "")
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("golden_master.source is missing") }

    table_without_key = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    table_without_key["golden_master"].delete("source")
    errors = validate(readme, table_without_key, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("golden_master.source is missing") }
  end

  def test_rejects_alternate_list_marker_in_matches_section
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "- #{MEASURE_A}",
      "* #{MEASURE_A}"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?("Matches CRS") && line.include?("list marker") }
  end

  def test_section_ends_at_level_one_heading
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      # Other

      - #{MEASURE_A}

      ## Built, not yet shown to match CRS

      - #{MEASURE_B}

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("not listed") }
  end

  def test_rejects_not_determined_cell_for_claimed_measure
    cells = PLATFORMS.to_h { |platform| [ platform, determined_cell ] }
    cells["epic"] = cells["epic"].merge("status" => "not determined")
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) { name == MEASURE_A ? cells : PLATFORMS.to_h { |p| [ p, determined_cell ] } }
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("epic") && line.include?("not determined") }
  end

  def test_rejects_claimed_name_not_in_table
    readme = valid_readme(matches: [ "Synthetic Measure Z" ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?("Synthetic Measure Z") && line.include?("not a parity table measure") }
  end

  def test_rejects_table_measure_in_neither_list
    readme = valid_readme(matches: [], built: [], designed: [ "#99 Synthetic roadmap item" ])
    table = table_hash(measures: [ MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?(MEASURE_B) && line.include?("not listed") }
  end

  def test_accepts_valid_claim_when_table_supports_it
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "crs-recorded", complete: true)
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert_empty errors, errors.join("\n")
  end

  def test_rule_10_validation_result_splits_matches_and_designed_errors
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ], designed: [ "no issue prefix" ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    result = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert result.designed_errors.any? { |line| line.include?("issue reference") }
    assert result.matches_errors.none? { |line| line.include?("issue reference") }
  end

  def test_rule_11_scan_readme_raises_without_blocklist
    with_env("BLOCKLIST" => "", "LAKERAVEN_BOUNDARY_BLOCKLIST" => "") do
      error = assert_raises(ArgumentError) { ReadmeHarness::PrivateBoundary.scan_readme(__FILE__) }
      assert_match(/not configured/, error.message)
    end
  end

  def test_boundary_matcher_flags_synthetic_term_on_word_boundary
    term = "Zebrafinch Clinic"
    hits = ReadmeHarness::PrivateBoundary.scan_text("see zebrafinch clinic.\n", [ term ], label: "README.md")
    assert_includes hits, "README.md:1"
  end

  def test_boundary_matcher_ignores_concatenated_spelling
    term = "Zebrafinch Clinic"
    hits = ReadmeHarness::PrivateBoundary.scan_text("zebrafinchclinics\n", [ term ], label: "README.md")
    assert_empty hits
  end

  def test_crs_sources_constant_starts_empty
    assert_equal [], ReadmeHarness::ReadmeClaims::CRS_SOURCES
  end

  def test_rejects_duplicate_measure_rows_in_table
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B, MEASURE_A ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("must appear once") }
  end

  def test_rejects_non_array_mismatches
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    bad_cell = determined_cell.merge("mismatches" => "none")
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) {
        PLATFORMS.to_h { |platform| [ platform, name == MEASURE_A ? bad_cell : determined_cell ] }
      }
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("mismatches must be an Array") }
  end

  def test_rejects_mismatch_count_not_equal_to_mismatches_size
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    bad_cell = determined_cell.merge("mismatch_count" => 1, "mismatches" => [])
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) {
        PLATFORMS.to_h { |platform| [ platform, name == MEASURE_A ? bad_cell : determined_cell ] }
      }
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("mismatch_count must equal") }
  end

  def test_rejects_determined_cell_counts_differing_from_golden
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    drift_cell = determined_cell.merge("numerator" => 1)
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) {
        PLATFORMS.to_h { |platform| [ platform, name == MEASURE_A ? drift_cell : determined_cell ] }
      }
    )
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("must match golden") }
  end

  def test_rejects_nil_golden_numerator
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    table["measures"].first["golden"]["numerator"] = nil
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("golden numerator is missing") }
  end

  def test_rejects_level_three_heading_inside_measure_section
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      - #{MEASURE_A}

      ### Note

      - #{MEASURE_B}

      ## Built, not yet shown to match CRS

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("below level 2") },
           "expected level-3 heading rejection, got: #{errors.all_errors.inspect}"
  end

  def test_level_three_subheading_does_not_end_section
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      - #{MEASURE_A}

      ### Note

      - Synthetic Measure Z

      ## Built, not yet shown to match CRS

      - #{MEASURE_B}

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("below level 2") }
    assert errors.matches_errors.any? { |line| line.include?("Synthetic Measure Z") },
           "bullet under ### must still be checked as a Matches CRS claim: #{errors.all_errors.inspect}"
  end

  def test_setext_measure_heading_counts_as_duplicate
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      - #{MEASURE_A}

      Built, not yet shown to match CRS
      -------------------------

      - #{MEASURE_B}

      ## Built, not yet shown to match CRS

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("Built, not yet shown to match CRS") && line.include?("exactly once") },
           "expected duplicate Built heading via setext, got: #{errors.all_errors.inspect}"
  end

  def test_setext_heading_ends_section_before_following_bullets
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      - #{MEASURE_A}

      Aside
      -----

      - #{MEASURE_B}

      ## Built, not yet shown to match CRS

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_B) && line.include?("not listed") },
           "expected #{MEASURE_B} to stay out of Matches CRS, got: #{errors.all_errors.inspect}"
  end

  def test_blank_line_before_thematic_break_does_not_end_matches_section
    glycemic = "Poor Glycemic Control"
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      ---

      - #{glycemic}

      ## Built, not yet shown to match CRS

      - #{glycemic}

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ glycemic ], source: "crs-recorded", complete: true)
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    refute errors.empty?, "expected failure for duplicate listing, got: #{errors.all_errors.inspect}"
    assert errors.matches_errors.any? { |line| line.include?("thematic break") },
           "expected thematic break error, got: #{errors.all_errors.inspect}"
    assert errors.matches_errors.any? { |line| line.include?(glycemic) && line.include?("both Matches CRS and Built") },
           "expected duplicate overlap error, got: #{errors.all_errors.inspect}"
  end

  def test_spaced_thematic_break_inside_matches_section_is_error
    glycemic = "Poor Glycemic Control"
    readme = <<~MD
      # Rook

      ## Matches CRS

      Synthetic population. See features/parity/report/parity_table.md.

      - - -

      - #{glycemic}

      ## Built, not yet shown to match CRS

      - #{glycemic}

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ glycemic ], source: "crs-recorded", complete: true)
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("thematic break") },
           "expected thematic break error, got: #{errors.all_errors.inspect}"
    assert errors.matches_errors.any? { |line| line.include?(glycemic) && line.include?("both Matches CRS and Built") },
           "expected duplicate overlap error, got: #{errors.all_errors.inspect}"
  end

  def test_matches_section_requires_synthetic_mention_and_parity_table_ref
    glycemic = "Glycemic Control A"
    readme = valid_readme(matches: [ glycemic ], built: [ MEASURE_B ]).sub(
      "Synthetic population. See features/parity/report/parity_table.md.",
      "See the committed parity report."
    )
    table = table_hash(measures: [ glycemic, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("synthetic") }
    assert errors.matches_errors.any? { |line| line.include?("parity_table.md") }
  end

  def with_env(updates)
    previous = updates.keys.to_h { |key| [ key, ENV.key?(key) ? ENV[key] : :missing ] }
    updates.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each do |key, value|
      if value == :missing
        ENV.delete(key)
      else
        ENV[key] = value
      end
    end
  end
end
