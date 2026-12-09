# frozen_string_literal: true

require "test_helper"
require "date"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

class CrsGoldenMasterMarkdownTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  TABLE = ParityHarness::ParityTable
  REPO_FIXTURE = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__).freeze

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
  end

  def test_markdown_prints_an_integer_exclusion_and_not_applicable_for_nil
    integer_md = table_with_exclusion(3).to_markdown
    assert_includes integer_md, "N 1 / D 4 / E 3 · 0 mismatched"
    refute_includes integer_md, "E n/a"

    zero_md = table_with_exclusion(0).to_markdown
    assert_includes zero_md, "N 1 / D 4 / E 0 · 0 mismatched"

    nil_md = table_with_exclusion(nil).to_markdown
    assert_includes nil_md, "N 1 / D 4 / E n/a · 0 mismatched"
    refute_match(%r{/ E \d+ }, nil_md)
  end

  def test_crs_golden_master_markdown_prints_the_cell_exclusion_integer
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      table = generate(root, golden_path: write_crs(root))
      md = table.to_markdown
      cells = determined_cells(table)
      refute_empty cells
      cells.each do |cell|
        assert_instance_of Integer, cell.fetch("exclusion")
        assert_includes md, determined_text(cell)
      end
      refute_includes md, "E n/a"
    end
  end

  def test_fixture_markdown_prints_exclusion_not_applicable_when_nil
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      table = generate(root, golden_path: REPO_FIXTURE)
      md = table.to_markdown
      cells = determined_cells(table)
      refute_empty cells
      cells.each do |cell|
        assert_nil cell.fetch("exclusion")
        assert_includes md, determined_text(cell)
      end
      refute_match(%r{/ E \d+ }, md)
    end
  end

  private

  def determined_text(cell)
    exclusion = cell.fetch("exclusion")
    token = exclusion.is_a?(Integer) ? "E #{exclusion}" : "E n/a"
    "N #{cell.fetch("numerator")} / D #{cell.fetch("denominator")} / #{token} · " \
      "#{cell.fetch("mismatch_count")} mismatched"
  end

  def determined_cells(table)
    TABLE::MEASURES.flat_map { |label|
      TABLE::PLATFORMS.filter_map { |platform|
        cell = table.cell(label, platform)
        cell if cell["status"] == "determined"
      }
    }
  end

  def table_with_exclusion(exclusion)
    TABLE.new(**table_kwargs(exclusion))
  end

  def table_kwargs(exclusion)
    {
      source: exclusion.nil? ? "fixture" : "crs",
      description: exclusion.nil? ? "Hand-written fixture, not CRS output." : nil,
      bgp_build: exclusion.nil? ? nil : "SYNTHETIC CLINICAL REPORTING 26.0",
      twin_image: exclusion.nil? ? nil : "synthetic-twin-image",
      population_hash: exclusion.nil? ? nil : "sha256:#{"ab" * 32}",
      period_start: Date.new(2025, 1, 1),
      period_end: Date.new(2025, 12, 31),
      golden_basename: "crs-v26-2025-01-01_2025-12-31.json",
      cells: cell_grid(determined_record(exclusion)),
      golden: TABLE::MEASURES.to_h { |label| [ label, exclusion.nil? ? nil : { "exclusion" => exclusion } ] },
      incomplete_reasons: []
    }
  end

  def determined_record(exclusion)
    {
      "status" => "determined",
      "numerator" => 1,
      "denominator" => 4,
      "exclusion" => exclusion,
      "mismatch_count" => 0,
      "mismatches" => []
    }
  end

  def cell_grid(record)
    TABLE::MEASURES.to_h { |label|
      [ label, TABLE::PLATFORMS.to_h { |platform| [ platform, record ] } ]
    }
  end

  def generate(root, golden_path:)
    TABLE.generate(
      population: @population,
      renderings_root: root,
      golden_master_path: golden_path,
      causes_path: write_yaml(root, "causes.yml", { "causes" => [] })
    )
  end

  def write_crs(dir)
    write_json(dir, "crs-v26-2025-01-01_2025-12-31.json", crs_document)
  end

  def crs_document
    fixture = YAML.safe_load_file(REPO_FIXTURE, permitted_classes: [ Date ], aliases: false)
    {
      "source" => "crs",
      "bgp_build" => "SYNTHETIC CLINICAL REPORTING 26.0",
      "twin_image" => "synthetic-twin-image",
      "population_hash" => @population.content_hash,
      "period" => { "start" => "2025-01-01", "end" => "2025-12-31" },
      "measures" => crs_measures(fixture.fetch("measures"))
    }
  end

  def crs_measures(rows)
    rows.to_h { |label, row|
      [
        label,
        {
          "denominator" => row.fetch("denominator"),
          "numerator" => row.fetch("numerator"),
          "exclusion" => []
        }
      ]
    }
  end

  def write_json(dir, name, document)
    path = File.join(dir, name)
    File.write(path, "#{JSON.pretty_generate(document)}\n")
    path
  end

  def write_yaml(dir, name, data)
    path = File.join(dir, name)
    File.write(path, YAML.dump(data))
    path
  end
end
