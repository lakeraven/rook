# frozen_string_literal: true

require "json"
require "test_helper"
require_relative "../features/readme/support/readme_claims"
require_relative "../features/readme/support/private_boundary"
require_relative "../features/parity/support/population_renderer"

class ReadmeClaimsTest < Minitest::Test
  MEASURE_A = "Synthetic Measure A"
  MEASURE_B = "Synthetic Measure B"
  GLYCEMIC = "Poor Glycemic Control"
  PLATFORMS = ReadmeHarness::ReadmeClaims::PLATFORMS
  ACCEPTED_SOURCES = %w[crs-recorded].freeze
  MATCHES_METADATA = "Synthetic population. See features/parity/report/parity_table.md."
  # rook#207: a claim names the recording the table was compared against.
  PROVENANCE = {
    "crs_version" => "26.0",
    "bgp_build" => "SYNTHETIC REPORTING 26.0",
    "twin_image" => "registry.invalid/synthetic-twin:1"
  }.freeze

  def claim(name)
    "#{name} (CRS #{PROVENANCE.fetch("crs_version")}, BGP build #{PROVENANCE.fetch("bgp_build")}, " \
      "twin image #{PROVENANCE.fetch("twin_image")})"
  end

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
      "golden_master" => { "source" => source, "description" => "Synthetic parity golden master." }.merge(PROVENANCE),
      "complete" => complete,
      "incomplete_reasons" => incomplete_reasons,
      "platforms" => platforms,
      "measures" => measures.map do |name|
        {
          "measure" => name,
          "crs_parity" => "matches CRS",
          "golden" => { "numerator" => 0, "denominator" => 0, "exclusion" => nil },
          "cells" => builder.call(name)
        }
      end
    }
  end

  def validate(readme, table, crs_sources: [])
    ReadmeHarness::ReadmeClaims.validate(readme, table, crs_sources: crs_sources)
  end

  def attack_readme(matches_body, built: [ MEASURE_B ], designed: [ "#99 Synthetic roadmap item" ])
    built_lines = built.map { |m| "- #{m}" }.join("\n")
    designed_lines = designed.map { |d| "- #{d}" }.join("\n")
    <<~MD
      # Rook

      ## Matches CRS

      #{MATCHES_METADATA}

      #{matches_body}

      ## Built, not yet shown to match CRS

      #{built_lines}

      ## Designed, not built

      #{designed_lines}
    MD
  end

  def glycemic_table(built_measures: [ MEASURE_B ])
    table_hash(measures: [ GLYCEMIC ] + built_measures, source: "crs-recorded", complete: true)
  end

  def assert_matches_section_rejected(readme, table = glycemic_table)
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    refute_empty errors, "expected errors, got none"
    assert errors.matches_errors.any? { |line| line.include?("Matches CRS") || line.include?("measure heading") },
           errors.join("\n")
    errors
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

  def test_rejects_heading_variant_with_trailing_hashes
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "## Matches CRS",
      "## Matches CRS ##"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must match that heading exactly") }
  end

  def test_rejects_heading_variant_with_leading_space_duplicates_canonical_heading
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "## Matches CRS\n",
      "## Matches CRS\n\n ## Matches CRS\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must match that heading exactly") }
  end

  def test_rule_2_rejects_indented_dash_and_table_rows_in_checked_sections
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "- #{MEASURE_A}",
      "  - #{MEASURE_A}"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("does not allow") }

    table_readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "Synthetic population.",
      "| Synthetic | row |\nSynthetic population."
    )
    errors = validate(table_readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("does not allow") }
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

  def test_fixture_source_is_never_accepted_even_if_allowlisted
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "fixture", complete: true)

    [ %w[fixture], %w[fixture] + ACCEPTED_SOURCES ].each do |crs_sources|
      errors = validate(readme, table, crs_sources: crs_sources)
      assert errors.matches_errors.any? { |line| line.include?(MEASURE_A) && line.include?("fixture") },
             "expected fixture rejection for crs_sources #{crs_sources.inspect}, got #{errors.matches_errors.inspect}"
    end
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
    assert errors.any? { |line| line.include?("Matches CRS") && line.include?("does not allow") }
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
    readme = valid_readme(matches: [ claim(MEASURE_A) ], built: [ MEASURE_B ])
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

  def test_crs_sources_constant_accepts_only_the_recorded_crs_source
    assert_equal %w[crs], ReadmeHarness::ReadmeClaims::CRS_SOURCES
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
    readme = attack_readme(<<~BODY)
      - #{MEASURE_A}

      ### Note

      - #{MEASURE_B}
    BODY
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("does not allow") }
  end

  def test_level_three_subheading_does_not_end_section
    readme = attack_readme(<<~BODY)
      - #{MEASURE_A}

      ### Note

      - Synthetic Measure Z
    BODY
    table = table_hash(measures: [ MEASURE_A, MEASURE_B, "Synthetic Measure Z" ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("does not allow") && line.include?("line 9") }
  end

  def test_rejects_setext_style_duplicate_built_heading_in_section
    readme = attack_readme(<<~BODY)
      - #{MEASURE_A}

      Built, not yet shown to match CRS
      -------------------------
    BODY
    errors = validate(readme, table_hash(measures: [ MEASURE_A, MEASURE_B ]), crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must match that heading exactly") }
  end

  def test_rejects_tab_after_dash_bullet
    assert_matches_section_rejected(attack_readme("- #{GLYCEMIC}".sub("- ", "-\t")))
  end

  def test_rejects_empty_dash_with_indented_body
    assert_matches_section_rejected(attack_readme("-\n  #{GLYCEMIC}"))
  end

  def test_rejects_blockquote_bullet
    assert_matches_section_rejected(attack_readme("> - #{GLYCEMIC}"))
  end

  def test_rejects_zero_width_char_before_bullet
    zwsp = "\u200B"
    assert_matches_section_rejected(attack_readme("#{zwsp}- #{GLYCEMIC}"))
  end

  def test_rejects_false_setext_after_blockquote_line
    assert_matches_section_rejected(attack_readme("> Verified measures:\n===\n- #{GLYCEMIC}"))
  end

  def test_rejects_false_setext_after_link_reference
    assert_matches_section_rejected(attack_readme("[t]: https://example.invalid\n===\n- #{GLYCEMIC}"))
  end

  def test_rejects_extra_matches_heading_two_spaces
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]) + "\n##  Matches CRS\n"
    errors = validate(readme, table_hash(measures: [ MEASURE_A, MEASURE_B ]), crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("exactly once") || line.include?("must match that heading exactly") }
  end

  def test_rejects_extra_matches_heading_tab
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]) + "\n##\tMatches CRS\n"
    errors = validate(readme, table_hash(measures: [ MEASURE_A, MEASURE_B ]), crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must match that heading exactly") }
  end

  def test_rejects_extra_matches_heading_html_entity
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]) + "\n## Matches&#32;CRS\n"
    errors = validate(readme, table_hash(measures: [ MEASURE_A, MEASURE_B ]), crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must match that heading exactly") }
  end

  def test_rejects_level_one_matches_heading_appended
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]) + "\n# Matches CRS\n"
    errors = validate(readme, table_hash(measures: [ MEASURE_A, MEASURE_B ]), crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must match that heading exactly") }
  end

  def test_rejects_level_three_matches_heading_appended
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]) + "\n### Matches CRS\n"
    errors = validate(readme, table_hash(measures: [ MEASURE_A, MEASURE_B ]), crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must match that heading exactly") }
  end

  def test_rejects_setext_matches_heading_appended
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]) + "\nMatches  CRS\n---\n"
    errors = validate(readme, table_hash(measures: [ MEASURE_A, MEASURE_B ]), crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("must match that heading exactly") }
  end

  def test_rejects_unclosed_fence_list_item_hiding_second_heading
    body = "- note\n  ```\n  x\n\n## Matches CRS\n\n- #{GLYCEMIC}\n"
    readme = attack_readme(body, built: [])
    errors = validate(readme, glycemic_table(built_measures: []), crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("fenced code blocks") || line.include?("does not allow") }
  end

  def test_rejects_duplicate_measure_in_built_section
    readme = valid_readme(matches: [], built: [ GLYCEMIC, GLYCEMIC ])
    table = table_hash(measures: [ GLYCEMIC ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(GLYCEMIC) && line.include?("more than once") }
  end

  # rook#255: the committed README now claims measures, so it is checked
  # against the sources the release gate accepts, not the synthetic test one.
  def test_real_readme_passes_claim_checker
    readme = File.read(File.expand_path("../README.md", __dir__))
    table = JSON.parse(File.read(File.expand_path("../features/parity/report/parity_table.json", __dir__)))
    errors = validate(readme, table, crs_sources: ReadmeHarness::ReadmeClaims::CRS_SOURCES)
    assert_empty errors.matches_errors, errors.matches_errors.join("\n")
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
