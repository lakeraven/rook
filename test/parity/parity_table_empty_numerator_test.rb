# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

# Absence of data never verifies (rook#150 amendment). For a CRS golden
# master, a measure whose golden numerator list is empty reads
# NOT_YET_CRS even when the rpms cell is determined with zero mismatches:
# both sides finding nobody is not evidence that they agree on who counts.
# A measure with a non-empty golden numerator keeps the rpms rule
# (zero mismatches -> MATCHES_CRS).
#
# The table says why on the measure row: JSON key "crs_parity_reason" (a
# sibling of "crs_parity", named like the cell-level "reason" that explains
# a not-determined cell), a string naming the empty numerator.
class ParityTableEmptyNumeratorTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  TABLE = ParityHarness::ParityTable
  CRS_FIXTURE = File.expand_path("../fixtures/parity/crs-v26-2025-01-01_2025-12-31.json", __dir__).freeze
  REPORT_JSON = File.expand_path("../../features/parity/report/parity_table.json", __dir__).freeze
  REPORT_MD = File.expand_path("../../features/parity/report/parity_table.md", __dir__).freeze
  EMPTY_NUMERATOR = [ "Dental Sealants", "Topical Fluoride" ].freeze
  REASON_KEY = "crs_parity_reason"

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
  end

  # (a) empty golden numerator, rpms agrees -> not yet shown to match CRS
  def test_empty_crs_numerator_with_rpms_agreeing_reads_not_yet_shown_to_match_crs
    with_crs_table do |table, golden|
      EMPTY_NUMERATOR.each do |label|
        assert_empty golden.fetch("measures").fetch(label).fetch("numerator"), "#{label} golden numerator"
        cell = table.cell(label, "rpms")
        assert_equal "determined", cell.fetch("status"), label
        assert_equal 0, cell.fetch("mismatch_count"), "#{label}: rpms must agree with CRS for this case"
        assert_equal TABLE::NOT_YET_CRS, row(table, label).fetch("crs_parity"),
          "#{label}: an empty CRS numerator must not read #{TABLE::MATCHES_CRS.inspect}"
      end
    end
  end

  def test_empty_crs_numerator_row_states_the_reason_in_the_table_json
    with_crs_table do |table, _golden|
      EMPTY_NUMERATOR.each do |label|
        reason = row(table, label)[REASON_KEY]
        assert_kind_of String, reason, "#{label} row must carry #{REASON_KEY.inspect}"
        assert_match(/numerator/i, reason, label)
        assert_match(/empty/i, reason, label)
      end
    end
  end

  def test_empty_crs_numerator_row_reads_not_yet_in_the_markdown
    with_crs_table do |table, _golden|
      EMPTY_NUMERATOR.each do |label|
        assert_includes table.to_markdown, "| #{label} | #{TABLE::NOT_YET_CRS} |", label
      end
    end
  end

  # (b) non-empty golden numerator, rpms agrees -> matches CRS
  def test_non_empty_crs_numerator_with_rpms_agreeing_reads_matches_crs
    with_crs_table do |table, golden|
      (TABLE::MEASURES - EMPTY_NUMERATOR).each do |label|
        refute_empty golden.fetch("measures").fetch(label).fetch("numerator"), "#{label} golden numerator"
        assert_equal 0, table.cell(label, "rpms").fetch("mismatch_count"), label
        assert_equal TABLE::MATCHES_CRS, row(table, label).fetch("crs_parity"), label
      end
    end
  end

  def test_dental_access_with_rp022_and_rp023_in_the_numerator_reads_matches_crs
    with_crs_table do |table, golden|
      assert_equal %w[RP022 RP023], golden.fetch("measures").fetch("Dental Access").fetch("numerator")
      assert_equal TABLE::MATCHES_CRS, row(table, "Dental Access").fetch("crs_parity")
      refute_match(/empty/i, row(table, "Dental Access")[REASON_KEY].to_s)
    end
  end

  # (c) the committed report (fails until the worker regenerates it)
  def test_committed_report_json_reads_not_yet_for_the_empty_dental_numerators_and_matches_for_access
    json = JSON.parse(File.read(REPORT_JSON, encoding: "UTF-8"))
    EMPTY_NUMERATOR.each do |label|
      entry = committed_row(json, label)
      assert_equal TABLE::NOT_YET_CRS, entry.fetch("crs_parity"), "committed parity_table.json #{label}"
      reason = entry[REASON_KEY]
      assert_kind_of String, reason, "committed parity_table.json #{label} must carry #{REASON_KEY.inspect}"
      assert_match(/numerator/i, reason, label)
      assert_match(/empty/i, reason, label)
    end
    assert_equal TABLE::MATCHES_CRS, committed_row(json, "Dental Access").fetch("crs_parity")
  end

  def test_committed_report_markdown_reads_not_yet_for_the_empty_dental_numerators_and_matches_for_access
    markdown = File.read(REPORT_MD, encoding: "UTF-8")
    EMPTY_NUMERATOR.each do |label|
      assert_includes markdown, "| #{label} | #{TABLE::NOT_YET_CRS} |", "committed parity_table.md #{label}"
    end
    assert_includes markdown, "| Dental Access | #{TABLE::MATCHES_CRS} |", "committed parity_table.md Dental Access"
  end

  private

  def crs_golden
    golden = JSON.parse(File.read(CRS_FIXTURE, encoding: "UTF-8"))
    golden["population_hash"] = @population.content_hash
    golden
  end

  def with_crs_table
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      golden = crs_golden
      golden_dir = File.join(root, "golden")
      FileUtils.mkdir_p(golden_dir)
      golden_path = File.join(golden_dir, File.basename(CRS_FIXTURE))
      File.write(golden_path, "#{JSON.pretty_generate(golden)}\n")
      causes = File.join(root, "causes.yml")
      File.write(causes, YAML.dump({ "causes" => [] }))
      table = TABLE.generate(population: @population, renderings_root: root, golden_master_path: golden_path,
        causes_path: causes)
      yield table, golden
    end
  end

  def row(table, label)
    table.to_h.fetch("measures").find { |entry| entry.fetch("measure") == label }
  end

  def committed_row(json, label)
    entry = json.fetch("measures").find { |item| item.fetch("measure") == label }
    refute_nil entry, "committed parity_table.json lacks #{label}"
    entry
  end
end
