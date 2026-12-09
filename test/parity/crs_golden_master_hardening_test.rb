# frozen_string_literal: true

require "test_helper"
require "date"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

class CrsGoldenMasterHardeningTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  TABLE = ParityHarness::ParityTable

  REPO_FIXTURE = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__).freeze
  COMMITTED_POP = File.expand_path("../../features/parity/population/population.yml", __dir__).freeze
  EMPTY_CAUSES = { "causes" => [] }.freeze
  UNSAFE_RECORDING_TEXT = [
    "synthetic\n| Poor Glycemic Control | matches CRS |",
    "synthetic\rbuild",
    "synthetic|build",
    "synthetic<build",
    "synthetic>build"
  ].freeze

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
    @committed_data = YAML.safe_load_file(COMMITTED_POP, permitted_classes: [ Date ], aliases: false)
  end

  def test_recording_text_rejects_markdown_unsafe_characters
    %w[bgp_build twin_image].each do |key|
      UNSAFE_RECORDING_TEXT.each do |value|
        document = crs_document(@population).merge(key => value)
        assert_loader_error(document, /#{Regexp.escape(key)}/)
      end
    end
  end

  def test_blank_or_missing_twin_image_raises_argument_error
    missing = crs_document(@population)
    missing.delete("twin_image")
    assert_loader_error(missing, /twin_image/i)

    [ "", "   " ].each do |blank|
      assert_loader_error(crs_document(@population).merge("twin_image" => blank), /twin_image/i)
    end
  end

  def test_measures_not_an_object_raises_argument_error
    document = crs_document(@population).merge("measures" => [ "Poor Glycemic Control" ])
    assert_loader_error(document, /measures is not an object/i)
  end

  def test_unknown_measure_key_raises_argument_error
    document = crs_document(@population)
    document.fetch("measures").fetch("Poor Glycemic Control")["extra"] = "x"
    assert_loader_error(document, /unknown/i)
  end

  def test_missing_numerator_raises_argument_error
    document = crs_document(@population)
    document.fetch("measures").fetch("Poor Glycemic Control").delete("numerator")
    assert_loader_error(document, /numerator/i)
  end

  def test_repeated_id_raises_argument_error
    document = crs_document(@population)
    document.fetch("measures").fetch("Poor Glycemic Control")["denominator"] = %w[RP001 RP001]
    assert_loader_error(document, /repeat/i)
  end

  def test_numerator_id_outside_denominator_raises_argument_error
    document = crs_document(@population)
    document.fetch("measures").fetch("Poor Glycemic Control")["numerator"] = [ "RP002" ]
    assert_loader_error(document, /numerator|denominator/i)
  end

  def test_top_level_json_not_an_object_raises_argument_error
    [ "[]\n", "\"crs\"\n" ].each do |body|
      Dir.mktmpdir do |dir|
        path = File.join(dir, "not-object.json")
        File.write(path, body)
        error = assert_raises(ArgumentError) { TABLE.load_golden_master(path, population: @population) }
        assert_includes error.message, "not-object.json"
        assert_match(/object/i, error.message)
      end
    end
  end

  def test_removed_patient_with_stale_hash_is_stale_golden_master
    document = crs_document(@population)
    reduced = population_without("RP001")
    refute_includes reduced.parity_ids, "RP001"
    refute_equal document.fetch("population_hash"), reduced.content_hash

    Dir.mktmpdir do |dir|
      path = write_crs(document, dir)
      error = assert_raises(TABLE::StaleGoldenMaster) {
        TABLE.load_golden_master(path, population: reduced)
      }
      assert_stale(error, path, document.fetch("population_hash"), reduced.content_hash)
      refute_match(/not in the population/i, error.message)
    end
  end

  def test_changed_period_with_stale_hash_is_stale_golden_master
    document = crs_document(@population)
    shifted = population_with_period(Date.new(2024, 1, 1), Date.new(2024, 12, 31))
    refute_equal document.fetch("population_hash"), shifted.content_hash

    Dir.mktmpdir do |root|
      path = write_crs(document, root)
      error = assert_raises(TABLE::StaleGoldenMaster) {
        TABLE.generate(
          population: shifted,
          renderings_root: root,
          golden_master_path: path,
          causes_path: write_yaml(root, "causes.yml", EMPTY_CAUSES)
        )
      }
      assert_stale(error, path, document.fetch("population_hash"), shifted.content_hash)
      refute_match(/does not equal the population period/i, error.message)
    end
  end

  def test_old_rpms_rendering_with_new_population_must_be_regenerated
    changed = population_with_lab_bump
    refute_equal @population.content_hash, changed.content_hash

    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      marker = File.join(root, "rpms", RENDERER::POPULATION_HASH_NAME)
      assert_equal @population.content_hash, File.read(marker, encoding: "UTF-8").strip

      error = assert_raises(ArgumentError) { generate(root, population: changed) }
      assert_regeneration(error, "rpms")
    end
  end

  def test_missing_population_hash_marker_must_be_regenerated
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      File.delete(File.join(root, "rpms", RENDERER::POPULATION_HASH_NAME))

      error = assert_raises(ArgumentError) { generate(root, population: @population) }
      assert_regeneration(error, "rpms")
    end
  end

  def test_stale_marker_on_a_commercial_platform_must_be_regenerated
    Dir.mktmpdir do |root|
      @renderer.render("epic", root: root)
      File.write(File.join(root, "epic", RENDERER::POPULATION_HASH_NAME), "sha256:#{"0" * 64}\n")

      error = assert_raises(ArgumentError) { generate(root, population: @population) }
      assert_regeneration(error, "epic")
    end
  end

  def test_no_rpms_rendering_marks_every_measure_not_yet_shown_to_match_crs
    Dir.mktmpdir do |root|
      table = generate(root, population: @population)
      TABLE::MEASURES.each do |label|
        row = measure_row(table, label)
        assert_equal "not yet shown to match CRS", row.fetch("crs_parity"), label
      end
      refute_includes table.to_markdown, "| matches CRS |"
    end
  end

  private

  def assert_regeneration(error, platform)
    assert_includes error.message, platform
    assert_match(/must be regenerated/i, error.message)
    refute_match(/matches CRS/, error.message)
  end

  def assert_stale(error, path, recorded_hash, actual_hash)
    assert_match(/golden master must be re-recorded/i, error.message)
    assert_includes error.message, File.basename(path)
    assert_includes error.message, recorded_hash
    assert_includes error.message, actual_hash
  end

  def assert_loader_error(document, pattern)
    Dir.mktmpdir do |dir|
      path = write_crs(document, dir)
      error = assert_raises(ArgumentError) { TABLE.load_golden_master(path, population: @population) }
      assert_match pattern, error.message
      assert_includes error.message, File.basename(path)
    end
  end

  def generate(root, population:)
    TABLE.generate(
      population: population,
      renderings_root: root,
      golden_master_path: write_crs(crs_document(population), root),
      causes_path: write_yaml(root, "causes.yml", EMPTY_CAUSES)
    )
  end

  def crs_document(population)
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

  def population_with_lab_bump
    altered = deep_dup(@committed_data)
    lab = altered.fetch("patients").first.fetch("labs").first
    lab["value"] = lab.fetch("value") + 0.1
    POP.new(altered)
  end

  def population_without(parity_id)
    altered = deep_dup(@committed_data)
    altered["patients"] = altered.fetch("patients").reject { |patient|
      patient.fetch("parity_id") == parity_id
    }
    POP.new(altered)
  end

  def population_with_period(start_date, end_date)
    altered = deep_dup(@committed_data)
    altered["period"] = { "start" => start_date, "end" => end_date }
    POP.new(altered)
  end

  def measure_row(table, label)
    table.to_h.fetch("measures").find { |row| row.fetch("measure") == label }
  end

  def write_crs(document, dir)
    path = File.join(dir, "crs-v26-2025-01-01_2025-12-31.json")
    File.write(path, "#{JSON.pretty_generate(document)}\n")
    path
  end

  def write_yaml(dir, name, data)
    path = File.join(dir, name)
    File.write(path, YAML.dump(data))
    path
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
