# frozen_string_literal: true

require "test_helper"
require "json"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

# rook#207: the parity table JSON names the recording it was compared against,
# so README and CHANGELOG entries can be checked against it.
class ParityTableGoldenMetadataTest < Minitest::Test
  TABLE = ParityHarness::ParityTable
  REPORT_JSON = File.expand_path("../../features/parity/report/parity_table.json", __dir__).freeze
  FIXTURE_GOLDEN = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__).freeze
  COMMITTED_CAUSES = File.expand_path("../../features/parity/mismatch_causes.yml", __dir__).freeze
  RECORDING_KEYS = %w[crs_version bgp_build twin_image population_hash].freeze

  def population
    @population ||= ParityHarness::ParityPopulation.load
  end

  def recording
    @recording ||= JSON.parse(File.read(TABLE.crs_golden_path(population), encoding: "UTF-8"))
  end

  def generated_golden_master(golden_master_path)
    renderer = ParityHarness::PopulationRenderer.new(population)
    Dir.mktmpdir do |root|
      ParityHarness::PopulationRenderer::PLATFORMS.each { |platform| renderer.render(platform, root: root) }
      TABLE.generate(
        population: population,
        renderings_root: root,
        golden_master_path: golden_master_path,
        causes_path: COMMITTED_CAUSES
      ).to_h.fetch("golden_master")
    end
  end

  def assert_recording_metadata(golden_master)
    assert_equal TABLE::CRS_SOURCE, golden_master.fetch("source")
    RECORDING_KEYS.each do |key|
      assert golden_master.key?(key), "golden_master must carry #{key} for a CRS recording"
    end
    assert_equal recording.fetch("bgp_build").strip, golden_master.fetch("bgp_build")
    assert_equal recording.fetch("twin_image"), golden_master.fetch("twin_image")
    assert_equal recording.fetch("population_hash"), golden_master.fetch("population_hash")
    assert_equal recording.fetch("bgp_build").strip.split(" ").last, golden_master.fetch("crs_version"),
                 "crs_version is the version the recording's bgp_build names"
    assert_equal TABLE::CRS_VERSION, golden_master.fetch("crs_version")
  end

  def test_generated_table_names_the_crs_recording_and_never_a_fixture
    fixture = generated_golden_master(FIXTURE_GOLDEN)
    assert_equal "fixture", fixture.fetch("source")
    RECORDING_KEYS.each do |key|
      refute fixture.key?(key), "a fixture golden master must not carry #{key}"
    end

    assert_recording_metadata(generated_golden_master(TABLE.crs_golden_path(population)))
  end

  def test_committed_json_names_the_crs_recording
    committed = JSON.parse(File.read(REPORT_JSON, encoding: "UTF-8"))
    assert_recording_metadata(committed.fetch("golden_master"))
  end
end
