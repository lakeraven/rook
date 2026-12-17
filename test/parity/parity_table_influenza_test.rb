# frozen_string_literal: true

require "test_helper"
require "date"
require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/crs_report"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

# Influenza rows in the CRS golden master and parity table (rook#257).
class ParityTableInfluenzaTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  TABLE = ParityHarness::ParityTable
  RECORDER = ParityHarness::GoldenMasterRecorder
  REPORT = ParityHarness::CrsReport
  GPRA = Rook::Crs::NationalGpraReport

  INFLUENZA_LABELS = [ "Influenza 6 months-17", "Influenza 18+" ].freeze
  PRIOR_LABELS = [
    "Poor Glycemic Control",
    "Good Glycemic Control",
    "Controlling High Blood Pressure",
    "Depression Screening 12-17",
    "Depression Screening 18+",
    "Dental Access",
    "Dental Sealants",
    "Topical Fluoride"
  ].freeze
  INFLUENZA_PAIRS = {
    [ "Influenza 6 months-17", "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" ] => "Influenza 6 months-17",
    [ "Influenza", "Documented Influenza IZ 18+ (GPRAMA)" ] => "Influenza 18+"
  }.freeze
  CRS_FIXTURE = File.expand_path("../fixtures/parity/crs-v26-2025-01-01_2025-12-31.json", __dir__).freeze
  REPO_FIXTURE = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__).freeze
  REPORT_JSON = File.expand_path("../../features/parity/report/parity_table.json", __dir__).freeze
  REPORT_MD = File.expand_path("../../features/parity/report/parity_table.md", __dir__).freeze
  COMMITTED_CAUSES = File.expand_path("../../features/parity/mismatch_causes.yml", __dir__).freeze

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
  end

  def test_parity_table_measures_append_influenza_after_topical_fluoride
    assert_equal PRIOR_LABELS + INFLUENZA_LABELS, TABLE::MEASURES
  end

  def test_influenza_labels_are_national_gpra_report_influenza_measure_keys
    assert_equal GPRA::INFLUENZA_MEASURES.keys, INFLUENZA_LABELS
  end

  def test_recorder_maps_each_influenza_crs_numerator_list_to_its_label
    INFLUENZA_PAIRS.each do |pair, label|
      assert_equal label, RECORDER::MEASURE_LABELS[pair], "MEASURE_LABELS #{pair.inspect}"
    end
    assert_equal TABLE::MEASURES.sort, RECORDER::MEASURE_LABELS.values.sort
  end

  def test_required_measures_lists_both_influenza_labels_in_table_order
    assert_equal INFLUENZA_LABELS, RECORDER::REQUIRED_MEASURES
    assert RECORDER::REQUIRED_MEASURES.frozen?
  end

  def test_rpms_rendering_answers_the_influenza_rows_from_rook
    Dir.mktmpdir do |root|
      feeds = @renderer.render("rpms", root: root)
      report = GPRA.new(resources: Rook::Ingest.load(*feeds), period: @population.period)
      assertions = {
        "RP026" => [ "Influenza 6 months-17", true, true ],
        "RP030" => [ "Influenza 6 months-17", true, false ],
        "RP027" => [ "Influenza 18+", true, true ],
        "RP028" => [ "Influenza 18+", true, true ],
        "RP029" => [ "Influenza 18+", true, false ],
        "RP031" => [ "Influenza 18+", true, true ]
      }
      assertions.each do |parity_id, (label, denom, numer)|
        rid = "rpms-#{parity_id.downcase}"
        assert_equal denom, report.in_denominator?(rid, label), "#{parity_id} denominator #{label}"
        assert_equal numer, report.in_numerator?(rid, label), "#{parity_id} numerator #{label}"
      end
    end
  end

  def test_committed_report_json_has_influenza_rows_with_matches_crs
    json = JSON.parse(File.read(REPORT_JSON, encoding: "UTF-8"))
    INFLUENZA_LABELS.each do |label|
      row = json.fetch("measures").find { |entry| entry.fetch("measure") == label }
      refute_nil row, "committed parity_table.json lacks #{label}"
      assert_equal TABLE::MATCHES_CRS, row.fetch("crs_parity"), label
      assert_equal 0, row.fetch("cells").fetch("rpms").fetch("mismatch_count"), "#{label} rpms mismatches"
      TABLE::PLATFORMS.each do |platform|
        cell = row.fetch("cells").fetch(platform)
        mismatches = cell.fetch("mismatches")
        assert_equal cell.fetch("mismatch_count").zero?, mismatches.empty?,
                     "#{label} #{platform}: mismatch_count disagrees with the mismatches list"
        mismatches.each do |entry|
          cause = entry["cause"]
          assert cause.is_a?(String) && !cause.empty?,
                 "#{label} #{platform} #{entry["parity_id"]}: mismatch carries no cause"
        end
        unexplained = unexplained_mismatches(label, platform, mismatches)
        assert_empty unexplained, "#{label} #{platform}: mismatches without a recorded cause"
      end
    end
  end

  def test_committed_report_markdown_has_the_influenza_rows
    markdown = File.read(REPORT_MD, encoding: "UTF-8")
    INFLUENZA_LABELS.each do |label|
      line = markdown.lines.find { |text| text.start_with?("| #{label} |") }
      refute_nil line, "committed parity_table.md lacks #{label}"
    end
  end

  private

  # Each mismatch must be matched by a committed cause on measure, platform,
  # population, rook direction and parity id.
  def unexplained_mismatches(measure, platform, mismatches)
    causes = YAML.safe_load_file(COMMITTED_CAUSES, permitted_classes: [ Date ], aliases: false).fetch("causes")
    mismatches.reject do |entry|
      rook = entry.fetch("rook") ? "in" : "out"
      causes.any? do |cause|
        cause["measure"] == measure && cause["platform"] == platform &&
          cause["population"] == entry.fetch("population") && cause["rook"] == rook &&
          Array(cause["parity_ids"]).include?(entry.fetch("parity_id"))
      end
    end
  end
end
