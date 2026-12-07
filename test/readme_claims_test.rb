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
  HIDDEN_CLAIM = ReadmeHarness::ReadmeClaims::HIDDEN_CLAIM_MSG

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

  def test_rule_matches_section_claim_stem_without_crs_mention_fails
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "Synthetic population. See features/parity/report/parity_table.md.",
      "Poor glycemic control, good glycemic control: all six platforms, no differences."
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }
  end

  def test_rule_matches_section_measure_name_case_and_whitespace_insensitive
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "Synthetic population.",
      "Prose mentions synthetic   measure   a outside a bullet.\nSynthetic population."
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("name claims only as bullets") }
  end

  def test_rule_crs_slash_rpms_path_is_not_stripped_from_hidden_claim_scan
    assert_hidden_claim_on("Output is identical to CRS/RPMS output.")
  end

  def test_rule_non_exempt_code_span_keeps_crs_claim_text
    assert_hidden_claim_on("`Rook::Crs output matches CRS exactly` in staging.")
  end

  def test_rule_underscore_in_crs_token_counts_as_crs_mention
    assert_hidden_claim_on("Totals are identical to CRS_v25 output.")
  end

  def test_rule_lowercase_crs_word_counts_as_crs_mention
    assert_hidden_claim_on("Totals are identical to crs output.")
  end

  def test_rule_rook_crs_and_parity_table_path_without_other_crs_passes
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook\n",
      "# Rook\n\n`Rook::Crs` reads `features/parity/report/parity_table.md` for platform parity columns.\n\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    refute errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }, errors.join("\n")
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

  def test_rule_3_rejects_measure_name_outside_bullets_and_in_designed_section
    readme = valid_readme(
      matches: [ MEASURE_A ],
      built: [ MEASURE_B ],
      designed: [ "#99 Synthetic roadmap item" ]
    ).sub("- #{MEASURE_A}", "#{MEASURE_A} is listed here.\n- #{MEASURE_A}")
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?("name claims only as bullets") }

    designed_readme = valid_readme(
      matches: [],
      built: [ MEASURE_B ],
      designed: [ "#99 mentions #{MEASURE_B} by name" ]
    )
    errors = validate(designed_readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.designed_errors.any? { |line| line.include?("must not name parity table measure") }
  end

  def test_rule_4_designed_bullets_require_issue_reference_prefix
    readme = valid_readme(matches: [], built: [ MEASURE_B ], designed: [ "Synthetic roadmap item without issue" ])
    table = table_hash(measures: [ MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.designed_errors.any? { |line| line.include?("must start with an issue reference") }
  end

  def test_rule_5_paragraph_hidden_claim_and_line_wrap
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook",
      "# Rook\n\nA matches\nCRS.\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }

    formatted = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook",
      "# Rook\n\n**CRS** is verified in staging.\n"
    )
    errors = validate(formatted, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }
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

      This row matched CRS in a draft.

      - #{MEASURE_A}

      ## Built, not yet shown to match CRS

      - #{MEASURE_B}

      ## Designed, not built

      - #99 Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("not listed") }
    assert errors.any? { |line| line.include?(HIDDEN_CLAIM) }
  end

  def test_rejects_broadened_crs_phrases_outside_section
    phrases = [
      "This build matched CRS in staging.\n",
      "We are matching CRS outputs.\n",
      "Targets agree with CRS baseline.\n"
    ]
    phrases.each do |extra|
      readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub("# Rook\n", "# Rook\n\n#{extra}")
      table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
      errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
      assert errors.any? { |line| line.include?(HIDDEN_CLAIM) },
             "expected CRS phrase rejection for #{extra.inspect}, got: #{errors.inspect}"
    end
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

  def test_rejects_matches_crs_phrase_outside_section
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook",
      "# Rook\n\nThis build will match CRS soon.\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.any? { |line| line.include?(HIDDEN_CLAIM) }
  end

  def test_accepts_valid_claim_when_table_supports_it
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "crs-recorded", complete: true)
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert_empty errors, errors.join("\n")
  end

  def test_rule_10_validation_result_splits_matches_and_designed_errors
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ], designed: [ "no issue prefix" ]).sub(
      "# Rook",
      "# Rook\n\nThis build will match CRS soon.\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    result = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert result.designed_errors.any? { |line| line.include?("issue reference") }
    assert result.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }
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

  def test_commonmark_inline_backticks_are_not_a_fence
    readme = <<~MD
      # Rook

      ```Rook``` matches CRS on all five measures.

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
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) },
           "expected hidden claim on prose line with fake fence, got: #{errors.inspect}"
  end

  def test_crs_sources_constant_starts_empty
    assert_equal [], ReadmeHarness::ReadmeClaims::CRS_SOURCES
  end

  def test_rejects_measure_name_outside_measure_sections
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook\n",
      "# Rook\n\nSee #{MEASURE_B} in the parity report.\n\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(MEASURE_B) && line.include?("outside the measure sections") }
  end

  def test_accepts_measure_name_inside_fenced_code_outside_sections
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook\n",
      "# Rook\n\n```text\n#{MEASURE_B}\n```\n\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    refute errors.matches_errors.any? { |line| line.include?("outside the measure sections") },
           errors.join("\n")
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

  def test_rook_crs_does_not_count_as_crs_mention_for_hidden_claims
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook\n",
      "# Rook\n\n`Rook::Crs` mirrors synthetic staging data.\n\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    refute errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }, errors.join("\n")
  end

  def hidden_claim_fixture(claim_line)
    valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "Synthetic population. See features/parity/report/parity_table.md.",
      "Synthetic population. See features/parity/report/parity_table.md.\n\n#{claim_line}"
    )
  end

  def assert_hidden_claim_on(claim_line)
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(hidden_claim_fixture(claim_line), table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) },
           "expected hidden claim for #{claim_line.inspect}, got: #{errors.inspect}"
  end

  def test_hidden_claim_rook_has_crs_parity
    assert_hidden_claim_on("Rook has CRS parity.")
  end

  def test_hidden_claim_validated_against_crs
    assert_hidden_claim_on("Results were validated against CRS.")
  end

  def test_hidden_claim_reproduces_crs_output
    assert_hidden_claim_on("This build reproduces CRS output.")
  end

  def test_hidden_claim_equals_crs_output
    assert_hidden_claim_on("Totals equal CRS output.")
  end

  def test_hidden_claim_in_agreement_with_crs
    assert_hidden_claim_on("Numbers are in agreement with CRS.")
  end

  def test_hidden_claim_consistent_with_crs
    assert_hidden_claim_on("Platform cells are consistent with CRS.")
  end

  def test_hidden_claim_no_differences_from_crs
    assert_hidden_claim_on("There are no differences from CRS.")
  end

  def test_hidden_claim_proved_correct_against_crs
    assert_hidden_claim_on("Staging proved correct against CRS.")
  end

  def test_hidden_claim_crs_accurate
    assert_hidden_claim_on("Reporting is CRS-accurate.")
  end

  def test_hidden_claim_matches_ihs_clinical_reporting_system
    assert_hidden_claim_on("Output matches the IHS Clinical Reporting System.")
  end

  def test_hidden_claim_in_matches_crs_section_prose
    assert_hidden_claim_on("Every measure in the next section matches CRS.")
  end

  def test_hidden_claim_directly_under_built_heading_without_blank_line
    readme = valid_readme(matches: [], built: [ MEASURE_B ]).sub(
      "## Built, not yet shown to match CRS\n\n",
      "## Built, not yet shown to match CRS\nValidated against CRS in staging.\n\n"
    )
    table = table_hash(measures: [ MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }
  end

  def test_hidden_claim_indented_continuation_under_built_bullet
    readme = valid_readme(matches: [], built: [ MEASURE_B ]).sub(
      "- #{MEASURE_B}",
      "- #{MEASURE_B}\n  and matches CRS on staging."
    )
    table = table_hash(measures: [ MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }
  end

  MATCHES_CRS_METADATA_PARAGRAPH =
    "No measure is listed yet. The population is synthetic. The committed table is " \
    "features/parity/report/parity_table.md; its golden master is a hand-written fixture, not CRS output."

  def test_matches_crs_metadata_paragraph_ignores_path_parity_stem
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "Synthetic population. See features/parity/report/parity_table.md.",
      MATCHES_CRS_METADATA_PARAGRAPH
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "crs-recorded", complete: true)
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    refute errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }, errors.join("\n")
  end

  def test_matches_crs_metadata_paragraph_plus_explicit_parity_claim_fails
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "Synthetic population. See features/parity/report/parity_table.md.",
      "#{MATCHES_CRS_METADATA_PARAGRAPH} Rook has CRS parity."
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }
  end

  def test_backtick_crs_matches_triggers_hidden_claim
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook\n",
      "# Rook\n\n`CRS` matches synthetic staging totals.\n\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = validate(readme, table, crs_sources: ACCEPTED_SOURCES)
    assert errors.matches_errors.any? { |line| line.include?(HIDDEN_CLAIM) }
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
