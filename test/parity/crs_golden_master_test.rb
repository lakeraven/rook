# frozen_string_literal: true

require "test_helper"
require "date"
require "digest"
require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "population_canon_helpers"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

class CrsGoldenMasterTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  TABLE = ParityHarness::ParityTable
  CANON = PopulationCanonHelpers

  REPO_FIXTURE = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__).freeze
  COMMITTED_POP = File.expand_path("../../features/parity/population/population.yml", __dir__).freeze
  CRS_FIXTURE = File.expand_path("../fixtures/parity/crs-v26-2025-01-01_2025-12-31.json", __dir__).freeze
  CRS_V25_FIXTURE = File.expand_path("../fixtures/parity/crs-v25-2025-01-01_2025-12-31.json", __dir__).freeze # v25 stem is superseded
  GOLDEN_DIR = File.expand_path("../../features/parity/golden", __dir__).freeze
  EMPTY_CAUSES = { "causes" => [] }.freeze

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
    @committed_data = YAML.safe_load_file(COMMITTED_POP, permitted_classes: [ Date ], aliases: false)
    @expected_committed_hash = CANON.content_hash_for_data(@committed_data)
  end

  # -- population content hash -------------------------------------------------

  def test_content_hash_matches_spec_canonicaliser
    assert_equal @expected_committed_hash, @population.content_hash
  end

  def test_content_hash_format_is_sha256_hex
    assert CANON.content_hash_format?(@population.content_hash)
  end

  def test_content_hash_is_deterministic_across_two_loads
    again = POP.load
    assert_equal @population.content_hash, again.content_hash
  end

  def test_content_hash_ignores_yaml_key_order
    Dir.mktmpdir do |dir|
      reversed = reverse_top_level_keys(@committed_data)
      path = File.join(dir, "population.yml")
      File.write(path, YAML.dump(reversed))
      reordered = POP.load(path)
      assert_equal @population.content_hash, reordered.content_hash
    end
  end

  def test_content_hash_changes_when_one_patient_lab_changes
    altered = deep_dup(@committed_data)
    lab = altered.fetch("patients").first.fetch("labs").first
    lab["value"] = lab.fetch("value") + 0.1
    changed = POP.new(altered)
    refute_equal @population.content_hash, changed.content_hash
  end

  # -- CRS golden path ---------------------------------------------------------

  def test_crs_golden_path_for_committed_population
    expected = File.join(GOLDEN_DIR, "crs-v26-2025-01-01_2025-12-31.json")
    assert_equal expected, TABLE.crs_golden_path(@population)
    refute_includes TABLE.crs_golden_path(@population), "crs-v25" # v25 stem is superseded
  end

  def test_crs_v25_golden_fixture_file_is_gone
    refute File.file?(CRS_V25_FIXTURE), "CRS golden fixture must use crs-v26 stem, not crs-v25" # v25 stem is superseded
  end

  def test_committed_crs_fixture_population_hash_matches_population
    fixture = JSON.parse(File.read(CRS_FIXTURE, encoding: "UTF-8"))
    assert_equal @population.content_hash, fixture.fetch("population_hash"),
      "CRS golden fixture must be re-recorded when the committed population changes"
    assert_equal @expected_committed_hash, @population.content_hash
  end

  # -- JSON golden master loader -----------------------------------------------

  def test_crs_golden_master_loads_matching_fixture
    Dir.mktmpdir do |dir|
      path = write_crs_json(crs_golden_document(@population), dir: dir)
      golden = TABLE.load_golden_master(path, population: @population)
      assert_crs_golden_fields(golden)
    end
  end

  def assert_crs_golden_fields(golden)
    assert_equal "crs", golden.source
    assert_equal "SYNTHETIC CLINICAL REPORTING 26.0", golden.bgp_build
    assert_equal "synthetic-twin-image", golden.twin_image
    assert_equal @expected_committed_hash, golden.population_hash
    membership = golden.measures.fetch("Poor Glycemic Control")
    assert_equal %w[RP001 RP008 RP014 RP015 RP018], membership.denominator
    assert_equal %w[RP001 RP018], membership.numerator
    assert_empty membership.exclusion
  end

  def test_crs_golden_master_invalid_json_raises_argument_error
    Dir.mktmpdir do |dir|
      path = File.join(dir, "bad.json")
      File.write(path, "{not json")
      error = assert_raises(ArgumentError) { TABLE.load_golden_master(path, population: @population) }
      assert_includes error.message, "bad.json"
    end
  end

  def test_crs_golden_master_unknown_top_level_key_raises_argument_error
    document = crs_golden_document(@population).merge("extra" => "x")
    assert_crs_loader_error(document, /unknown/i)
  end

  def test_crs_golden_master_wrong_source_raises_argument_error
    document = crs_golden_document(@population).merge("source" => "fixture")
    assert_crs_loader_error(document, /source/i)
  end

  def test_crs_golden_master_blank_bgp_build_raises_argument_error
    document = crs_golden_document(@population).merge("bgp_build" => "  ")
    assert_crs_loader_error(document, /bgp_build/i)
  end

  def test_crs_golden_master_bgp_build_25_1_raises_with_crs_membership_detail
    document = crs_golden_document(@population).merge("bgp_build" => "IHS CLINICAL REPORTING 25.1")
    Dir.mktmpdir do |dir|
      path = write_crs_json(document, dir: dir)
      error = assert_raises(ArgumentError) { TABLE.load_golden_master(path, population: @population) }
      assert_includes error.message, "bgp_build"
      assert_includes error.message, "25.1"
      assert_includes error.message, "26.0"
      assert_includes error.message, File.basename(path)
    end
  end

  def test_crs_golden_master_bgp_build_nbsp_version_raises_with_bgp_build_detail
    document = crs_golden_document(@population).merge("bgp_build" => "\u00A026.0")
    assert_crs_bgp_build_rejected(document)
  end

  def test_crs_golden_master_bgp_build_without_crs_version_raises_with_bgp_build_detail
    document = crs_golden_document(@population).merge("bgp_build" => "synthetic-bgp-build")
    assert_crs_bgp_build_rejected(document)
  end

  def test_generate_with_wrong_bgp_build_raises_argument_error
    document = crs_golden_document(@population).merge("bgp_build" => "IHS CLINICAL REPORTING 25.1")
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      path = write_crs_json(document, dir: root)
      causes_path = write_yaml(root, "causes.yml", EMPTY_CAUSES)
      error = assert_raises(ArgumentError) {
        TABLE.generate(
          population: @population,
          renderings_root: root,
          golden_master_path: path,
          causes_path: causes_path
        )
      }
      assert_includes error.message, "bgp_build"
      assert_includes error.message, "25.1"
      assert_includes error.message, "26.0"
    end
  end

  def test_generate_with_malformed_golden_json_raises_same_error_class_as_loader
    Dir.mktmpdir do |root|
      path = File.join(root, "crs-v26-2025-01-01_2025-12-31.json")
      File.write(path, "{not json")
      loader_error_class = assert_raises(ArgumentError) {
        TABLE.load_golden_master(path, population: @population)
      }.class
      @renderer.render("rpms", root: root)
      causes_path = write_yaml(root, "causes.yml", EMPTY_CAUSES)
      assert_raises(loader_error_class) {
        TABLE.generate(
          population: @population,
          renderings_root: root,
          golden_master_path: path,
          causes_path: causes_path
        )
      }
    end
  end

  def test_crs_golden_master_bad_population_hash_raises_argument_error
    document = crs_golden_document(@population).merge("population_hash" => "sha256:abc")
    assert_crs_loader_error(document, /population_hash/i)
  end

  def test_crs_golden_master_period_mismatch_raises_argument_error
    document = crs_golden_document(@population)
    document["period"] = { "start" => "2024-01-01", "end" => "2024-12-31" }
    assert_crs_loader_error(document, /period/i)
  end

  def test_crs_golden_master_missing_exclusion_key_raises_argument_error
    document = crs_golden_document(@population)
    row = document.fetch("measures").fetch("Poor Glycemic Control")
    row.delete("exclusion")
    assert_crs_loader_error(document, /exclusion/i)
  end

  def test_crs_golden_master_exclusion_id_not_in_denominator_raises_argument_error
    document = crs_golden_document(@population)
    document.fetch("measures").fetch("Poor Glycemic Control")["exclusion"] = [ "RP002" ]
    assert_crs_loader_error(document, /exclusion|denominator/i)
  end

  def test_crs_golden_master_empty_denominator_raises_argument_error
    document = crs_golden_document(@population)
    document.fetch("measures").fetch("Poor Glycemic Control")["denominator"] = []
    assert_crs_loader_error(document, /verifies nothing|denominator/i)
  end

  def test_crs_golden_master_stale_population_hash_raises_stale_golden_master
    document = crs_golden_document(@population)
    document["population_hash"] = @expected_committed_hash
    altered = deep_dup(@committed_data)
    altered.fetch("patients").first.fetch("labs").first["value"] = 99.9
    stale_population = POP.new(altered)
    Dir.mktmpdir do |dir|
      path = write_crs_json(document, dir: dir)
      error = assert_raises(TABLE::StaleGoldenMaster) {
        TABLE.load_golden_master(path, population: stale_population)
      }
      assert_match(/golden master must be re-recorded/i, error.message)
      assert_includes error.message, File.basename(path)
      assert_includes error.message, @expected_committed_hash
      assert_includes error.message, stale_population.content_hash
    end
  end

  def test_generate_with_stale_crs_golden_raises_stale_golden_master
    document = crs_golden_document(@population)
    altered_data = deep_dup(@committed_data)
    altered_data.fetch("patients").first.fetch("labs").first["value"] = 88.8
    stale_population = POP.new(altered_data)
    Dir.mktmpdir do |root|
      path = write_crs_json(document, dir: root)
      RENDERER.new(stale_population).render("rpms", root: root)
      causes_path = write_yaml(root, "causes.yml", EMPTY_CAUSES)
      error = assert_raises(TABLE::StaleGoldenMaster) {
        TABLE.generate(
          population: stale_population,
          renderings_root: root,
          golden_master_path: path,
          causes_path: causes_path
        )
      }
      assert_match(/golden master must be re-recorded/i, error.message)
    end
  end

  # -- comparison and parity table output --------------------------------------

  def test_matching_crs_golden_shows_matches_crs_for_rpms
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      table = generate_crs_table(root)
      row = measure_row(table, "Poor Glycemic Control")
      assert_equal "matches CRS", row.fetch("crs_parity")
      assert_equal 0, table.cell("Poor Glycemic Control", "rpms").fetch("exclusion")
      assert_equal 0, row.fetch("golden").fetch("exclusion")
    end
  end

  def test_extra_golden_numerator_raises_unexplained_mismatch_naming_id_and_measure
    document = crs_golden_document(@population)
    poor = document.fetch("measures").fetch("Poor Glycemic Control")
    poor["numerator"] = (poor.fetch("numerator") + [ "RP008" ]).uniq.sort
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      path = write_crs_json(document, dir: root)
      causes_path = write_yaml(root, "causes.yml", EMPTY_CAUSES)
      error = assert_raises(TABLE::UnexplainedMismatch) {
        TABLE.generate(
          population: @population,
          renderings_root: root,
          golden_master_path: path,
          causes_path: causes_path
        )
      }
      assert_includes error.message, "RP008"
      assert_includes error.message, "Poor Glycemic Control"
    end
  end

  def test_explained_numerator_mismatch_shows_does_not_match_crs
    document = crs_golden_document(@population)
    poor = document.fetch("measures").fetch("Poor Glycemic Control")
    poor["numerator"] = (poor.fetch("numerator") + [ "RP008" ]).uniq.sort
    causes = {
      "causes" => [
        {
          "measure" => "Poor Glycemic Control",
          "platform" => "rpms",
          "population" => "numerator",
          "rook" => "out",
          "parity_ids" => [ "RP008" ],
          "cause" => "crs-bug",
          "note" => "Synthetic CRS numerator disagreement for parity harness."
        }
      ]
    }
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      path = write_crs_json(document, dir: root)
      causes_path = write_yaml(root, "causes.yml", causes)
      table = TABLE.generate(
        population: @population,
        renderings_root: root,
        golden_master_path: path,
        causes_path: causes_path
      )
      assert_equal "does not match CRS", measure_row(table, "Poor Glycemic Control").fetch("crs_parity")
      # An empty golden numerator never verifies (rook#150 amendment): those
      # rows read not yet shown to match CRS even with zero mismatches.
      (TABLE::MEASURES - [ "Poor Glycemic Control" ]).each do |label|
        expected = document.fetch("measures").fetch(label).fetch("numerator").empty? ? TABLE::NOT_YET_CRS : TABLE::MATCHES_CRS
        assert_equal expected, measure_row(table, label).fetch("crs_parity"), label
      end
    end
  end

  def test_golden_exclusion_mismatch_populates_exclusion_rows
    document = crs_golden_document(@population)
    document.fetch("measures").fetch("Poor Glycemic Control")["exclusion"] = [ "RP008" ]
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      path = write_crs_json(document, dir: root)
      causes_path = write_yaml(root, "causes.yml", EMPTY_CAUSES)
      error = assert_raises(TABLE::UnexplainedMismatch) {
        TABLE.generate(
          population: @population,
          renderings_root: root,
          golden_master_path: path,
          causes_path: causes_path
        )
      }
      assert_match(/exclusion|RP008/i, error.message)
    end
  end

  def test_missing_crs_golden_file_marks_every_measure_not_yet_shown
    Dir.mktmpdir do |root|
      missing = File.join(root, "crs-v26-2025-01-01_2025-12-31.json")
      refute_path_exists missing
      @renderer.render("rpms", root: root)
      causes_path = write_yaml(root, "causes.yml", EMPTY_CAUSES)
      table = TABLE.generate(
        population: @population,
        renderings_root: root,
        golden_master_path: missing,
        causes_path: causes_path
      )
      refute table.complete?
      TABLE::MEASURES.each do |label|
        row = measure_row(table, label)
        assert_equal "not yet shown to match CRS", row.fetch("crs_parity"), label
        assert_nil row.fetch("golden")
      end
    end
  end

  def test_crs_markdown_includes_crs_parity_column_and_provenance
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      table = generate_crs_table(root)
      md = table.to_markdown
      assert_includes md, "CRS parity"
      assert_includes md, "matches CRS"
      assert_includes md, "SYNTHETIC CLINICAL REPORTING 26.0"
      assert_includes md, "synthetic-twin-image"
      assert_includes md, @expected_committed_hash
    end
  end

  def test_omitted_measure_in_crs_golden_is_not_yet_shown_to_match
    document = crs_golden_document(@population)
    document.fetch("measures").delete("Poor Glycemic Control")
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      path = write_crs_json(document, dir: root)
      causes_path = write_yaml(root, "causes.yml", EMPTY_CAUSES)
      table = TABLE.generate(
        population: @population,
        renderings_root: root,
        golden_master_path: path,
        causes_path: causes_path
      )
      assert_equal "not yet shown to match CRS", measure_row(table, "Poor Glycemic Control").fetch("crs_parity")
    end
  end

  private

  def crs_golden_document(population)
    fixture = YAML.safe_load_file(REPO_FIXTURE, permitted_classes: [ Date ], aliases: false)
    measures = fixture.fetch("measures").to_h { |label, row|
      [
        label,
        {
          "denominator" => row.fetch("denominator"),
          "numerator" => row.fetch("numerator"),
          "exclusion" => []
        }
      ]
    }
    {
      "source" => "crs",
      "bgp_build" => "SYNTHETIC CLINICAL REPORTING 26.0",
      "twin_image" => "synthetic-twin-image",
      "population_hash" => population.content_hash,
      "period" => { "start" => "2025-01-01", "end" => "2025-12-31" },
      "measures" => measures
    }
  end

  def write_crs_json(document, dir:)
    path = File.join(dir, "crs-v26-2025-01-01_2025-12-31.json")
    File.write(path, "#{JSON.pretty_generate(document)}\n")
    path
  end

  def generate_crs_table(root)
    path = write_crs_json(crs_golden_document(@population), dir: root)
    causes_path = write_yaml(root, "causes.yml", EMPTY_CAUSES)
    TABLE.generate(
      population: @population,
      renderings_root: root,
      golden_master_path: path,
      causes_path: causes_path
    )
  end

  def measure_row(table, label)
    table.to_h.fetch("measures").find { |row| row.fetch("measure") == label }
  end

  def assert_crs_loader_error(document, pattern)
    Dir.mktmpdir do |dir|
      path = write_crs_json(document, dir: dir)
      error = assert_raises(ArgumentError) { TABLE.load_golden_master(path, population: @population) }
      assert_match pattern, error.message
      assert_includes error.message, File.basename(path)
    end
  end

  def assert_crs_bgp_build_rejected(document)
    Dir.mktmpdir do |dir|
      path = write_crs_json(document, dir: dir)
      error = assert_raises(ArgumentError) { TABLE.load_golden_master(path, population: @population) }
      assert_includes error.message, "bgp_build"
      assert_includes error.message, File.basename(path)
    end
  end

  def write_yaml(dir, name, data)
    path = File.join(dir, name)
    File.write(path, YAML.dump(data))
    path
  end

  def reverse_top_level_keys(data)
    data.to_a.reverse.to_h
  end

  def deep_dup(value)
    case value
    when Hash
      value.to_h { |key, child| [ deep_dup(key), deep_dup(child) ] }
    when Array
      value.map { |child| deep_dup(child) }
    else
      value
    end
  end
end
