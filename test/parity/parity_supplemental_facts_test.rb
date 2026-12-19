# frozen_string_literal: true

require "test_helper"
require "digest"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

# rook#255: with Rook::Crs::Population reading supplemental facts, the
# cross-EHR parity table regenerated from the committed CRS 26.0 golden master
# reads "matches CRS" with no mismatch on every platform, and no recorded
# cause is supplemental-fact. The golden master itself is never edited.
class ParitySupplementalFactsTest < Minitest::Test
  TABLE = ParityHarness::ParityTable
  RENDERER = ParityHarness::PopulationRenderer
  T = Rook::Crs::Terminology
  ROOT = File.expand_path("../..", __dir__).freeze
  REPORT_JSON = File.join(ROOT, "features/parity/report/parity_table.json").freeze
  COMMITTED_CAUSES = File.join(ROOT, "features/parity/mismatch_causes.yml").freeze
  GOLDEN = File.join(ROOT, "features/parity/golden/crs-v26-2025-01-01_2025-12-31.json").freeze
  GOLDEN_SHA256 = "3e9e2d4d2717508ba69eb7f6e013d38df848b81a57363182eb76dc17a46238d9"

  # The rpms numbers today; every other platform must carry the same ones.
  COUNTS = {
    "Poor Glycemic Control" => { "numerator" => 2, "denominator" => 5, "exclusion" => 0 },
    "Good Glycemic Control" => { "numerator" => 1, "denominator" => 5, "exclusion" => 0 },
    "Controlling High Blood Pressure" => { "numerator" => 3, "denominator" => 4, "exclusion" => 0 },
    "Depression Screening 12-17" => { "numerator" => 3, "denominator" => 4, "exclusion" => 0 },
    "Depression Screening 18+" => { "numerator" => 1, "denominator" => 15, "exclusion" => 0 },
    "Dental Access" => { "numerator" => 2, "denominator" => 21, "exclusion" => 0 },
    "Dental Sealants" => { "numerator" => 0, "denominator" => 3, "exclusion" => 0 },
    "Topical Fluoride" => { "numerator" => 0, "denominator" => 4, "exclusion" => 0 }
  }.freeze

  # Dental Sealants and Topical Fluoride have empty CRS numerators, so they
  # read "not yet shown to match CRS" by design.
  NOT_YET_SHOWN = [ "Dental Sealants", "Topical Fluoride" ].freeze

  def test_renderer_systems_are_the_terminology_constants
    assert_same T::SUPPLEMENTAL_FACT_SYSTEM, RENDERER::SUPPLEMENTAL_FACT_SYSTEM
    assert_same T::BENEFICIARY_CLASS_SYSTEM, RENDERER::BENEFICIARY_SYSTEM
  end

  def test_golden_master_is_unchanged
    assert_equal GOLDEN_SHA256, Digest::SHA256.file(GOLDEN).hexdigest
  end

  def test_committed_causes_list_no_supplemental_fact_entry
    data = YAML.safe_load_file(COMMITTED_CAUSES, permitted_classes: [ Date ], aliases: false)
    causes = data.fetch("causes")

    assert_kind_of Array, causes
    offending = causes.select { |entry| entry["cause"] == "supplemental-fact" }
    assert_empty offending, "mismatch_causes.yml still lists #{offending.size} supplemental-fact entries"
    assert_includes TABLE::CAUSES, "supplemental-fact"
  end

  def test_regenerated_table_matches_crs_on_every_platform
    population = ParityHarness::ParityPopulation.load
    renderer = RENDERER.new(population)

    Dir.mktmpdir do |root|
      RENDERER::PLATFORMS.each { |platform| renderer.render(platform, root: root) }
      table = TABLE.generate(
        population: population, renderings_root: root,
        golden_master_path: TABLE.crs_golden_path(population), causes_path: COMMITTED_CAUSES
      )

      assert table.complete?, table.incomplete_reasons.inspect
      assert_every_cell_matches(table.to_h)
    end
  end

  def test_committed_table_matches_crs_on_every_platform_with_the_rpms_numbers
    document = JSON.parse(File.read(REPORT_JSON, encoding: "UTF-8"))

    assert document.fetch("complete")
    assert_equal RENDERER::PLATFORMS, document.fetch("platforms")
    assert_every_cell_matches(document)
  end

  private

  def assert_every_cell_matches(document)
    rows = document.fetch("measures")
    assert_equal TABLE::MEASURES, rows.map { |row| row.fetch("measure") }

    rows.each do |row|
      measure = row.fetch("measure")
      crs_parity = NOT_YET_SHOWN.include?(measure) ? TABLE::NOT_YET_CRS : TABLE::MATCHES_CRS
      assert_equal crs_parity, row.fetch("crs_parity"), measure
      expected = COUNTS.fetch(measure)
      RENDERER::PLATFORMS.each do |platform|
        cell = row.fetch("cells").fetch(platform)
        where = "#{measure} #{platform}"
        assert_equal "determined", cell.fetch("status"), where
        assert_equal 0, cell.fetch("mismatch_count"), where
        assert_empty cell.fetch("mismatches"), where
        expected.each { |kind, count| assert_equal count, cell.fetch(kind), "#{where} #{kind}" }
      end
    end
  end
end
