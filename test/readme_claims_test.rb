# frozen_string_literal: true

require "test_helper"
require_relative "../features/readme/support/readme_claims"
require_relative "../features/readme/support/private_boundary"

class ReadmeClaimsTest < Minitest::Test
  MEASURE_A = "Synthetic Measure A"
  MEASURE_B = "Synthetic Measure B"
  PLATFORMS = %w[rpms epic greenway ecw nextgen cerner].freeze

  def valid_readme(matches:, built: [], designed: [ "Synthetic roadmap item" ])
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

  def table_hash(measures:, source: "crs-twin", complete: true, cell_builder: nil)
    builder = cell_builder || ->(_measure) { PLATFORMS.to_h { |platform| [ platform, determined_cell ] } }
    {
      "golden_master" => { "source" => source, "description" => "Synthetic parity golden master." },
      "complete" => complete,
      "platforms" => PLATFORMS,
      "measures" => measures.map do |name|
        {
          "measure" => name,
          "golden" => { "numerator" => 0, "denominator" => 0, "exclusion" => nil },
          "cells" => builder.call(name)
        }
      end
    }
  end

  def test_rejects_fixture_golden_master_for_claimed_measure
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "fixture", complete: true)
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("fixture") },
           "expected fixture rejection for #{MEASURE_A}, got: #{errors.inspect}"
  end

  def test_rejects_incomplete_table_for_claimed_measure
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "crs-twin", complete: false)
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("not complete") }
  end

  def test_rejects_missing_golden_master_source_for_claimed_measure
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ], source: "")
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("golden_master.source is missing") }

    table_without_key = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    table_without_key["golden_master"].delete("source")
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table_without_key)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("golden_master.source is missing") }
  end

  def test_rejects_alternate_list_marker_in_matches_section
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "- #{MEASURE_A}",
      "* #{MEASURE_A}"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?("Matches CRS") && line.include?("list marker") && line.include?("line") }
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

      - Synthetic roadmap item
    MD
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("not listed") },
           "expected #{MEASURE_A} outside Matches CRS after # Other, got: #{errors.inspect}"
    assert errors.any? { |line| line.include?("outside the Matches CRS section") },
           "expected hidden claim under # Other, got: #{errors.inspect}"
  end

  def test_rejects_broadened_crs_phrases_outside_section
    phrases = [
      "This build matched CRS in staging.\n",
      "We are matching CRS outputs.\n",
      "Targets match the CRS baseline.\n"
    ]
    phrases.each do |extra|
      readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub("# Rook\n", "# Rook\n\n#{extra}")
      table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
      errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
      assert errors.any? { |line| line.include?("outside the Matches CRS section") },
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
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("epic") && line.include?("not determined") }
  end

  def test_rejects_mismatch_with_empty_cause_for_claimed_measure
    bad = determined_cell(mismatches: [ { "cause" => "", "parity_id" => "RP001" } ])
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(
      measures: [ MEASURE_A, MEASURE_B ],
      cell_builder: ->(name) {
        PLATFORMS.to_h { |platform| [ platform, name == MEASURE_A ? bad : determined_cell ] }
      }
    )
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?(MEASURE_A) && line.include?("no recorded cause") }
  end

  def test_rejects_claimed_name_not_in_table
    readme = valid_readme(matches: [ "Synthetic Measure Z" ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_B ])
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?("Synthetic Measure Z") && line.include?("not a parity table measure") }
  end

  def test_rejects_table_measure_in_neither_list
    readme = valid_readme(matches: [], built: [])
    table = table_hash(measures: [ MEASURE_B ])
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?(MEASURE_B) && line.include?("not listed") }
  end

  def test_rejects_matches_crs_phrase_outside_section
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ]).sub(
      "# Rook",
      "# Rook\n\nThis build will match CRS soon.\n"
    )
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert errors.any? { |line| line.include?("outside the Matches CRS section") }
  end

  def test_accepts_valid_claim_when_table_supports_it
    readme = valid_readme(matches: [ MEASURE_A ], built: [ MEASURE_B ])
    table = table_hash(measures: [ MEASURE_A, MEASURE_B ])
    errors = ReadmeHarness::ReadmeClaims.validate(readme, table)
    assert_empty errors, errors.join("\n")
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
end
