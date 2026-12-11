# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

class ParityTableCommittedTest < Minitest::Test
  TABLE = ParityHarness::ParityTable
  REPORT_DIR = File.expand_path("../../features/parity/report", __dir__).freeze
  FIXTURE_GOLDEN = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__).freeze
  COMMITTED_CAUSES = File.expand_path("../../features/parity/mismatch_causes.yml", __dir__).freeze
  CRS_GOLDEN_BASENAME = "crs-v26-2025-01-01_2025-12-31.json"

  def test_committed_report_matches_regeneration
    assert_path_exists COMMITTED_CAUSES, "committed mismatch_causes.yml missing"
    population = ParityHarness::ParityPopulation.load
    renderer = ParityHarness::PopulationRenderer.new(population)
    golden_master_path = TABLE.crs_golden_path(population)

    Dir.mktmpdir do |root|
      ParityHarness::PopulationRenderer::PLATFORMS.each { |platform| renderer.render(platform, root: root) }
      table = TABLE.generate(
        population: population,
        renderings_root: root,
        golden_master_path: golden_master_path,
        causes_path: COMMITTED_CAUSES
      )

      json_path = File.join(REPORT_DIR, "parity_table.json")
      md_path = File.join(REPORT_DIR, "parity_table.md")
      assert_path_exists json_path, "committed parity_table.json missing"
      assert_path_exists md_path, "committed parity_table.md missing"

      assert_equal "#{JSON.pretty_generate(table.to_h)}\n", File.read(json_path, encoding: "UTF-8")
      assert_equal table.to_markdown, File.read(md_path, encoding: "UTF-8")
    end
  end

  def test_committed_json_reflects_crs_golden_recording
    population = ParityHarness::ParityPopulation.load
    golden_path = TABLE.crs_golden_path(population)
    assert_path_exists golden_path,
      "committed CRS golden master missing for parity table expectations"

    golden_document = JSON.parse(File.read(golden_path, encoding: "UTF-8"))
    recorded_labels = golden_document.fetch("measures").keys

    json_path = File.join(REPORT_DIR, "parity_table.json")
    md_path = File.join(REPORT_DIR, "parity_table.md")
    assert_path_exists json_path, "committed parity_table.json missing"
    assert_path_exists md_path, "committed parity_table.md missing"

    json = JSON.parse(File.read(json_path, encoding: "UTF-8"))
    refute json.fetch("complete"),
      "committed table must not be marked complete while any measure lacks a CRS recording"

    reasons = json.fetch("incomplete_reasons")
    missing_golden = reasons.any? { |line|
      line.include?(CRS_GOLDEN_BASENAME) && line.match?(/missing/i)
    }
    refute missing_golden,
      "incomplete_reasons must not name #{CRS_GOLDEN_BASENAME} as a missing golden master"

    ParityHarness::GoldenMasterRecorder::MEASURE_LABELS.values.each do |label|
      row = json.fetch("measures").find { |entry| entry.fetch("measure") == label }
      assert row, "committed JSON missing measure row #{label.inspect}"
      refute_equal TABLE::NOT_YET_CRS, row.fetch("crs_parity"),
        "#{label} is recorded on the twin and must not read as #{TABLE::NOT_YET_CRS.inspect}"
    end

    (TABLE::MEASURES - recorded_labels).each do |label|
      row = json.fetch("measures").find { |entry| entry.fetch("measure") == label }
      assert row, "committed JSON missing measure row #{label.inspect}"
      assert_equal TABLE::NOT_YET_CRS, row.fetch("crs_parity"),
        "#{label} has no CRS recording and must stay #{TABLE::NOT_YET_CRS.inspect}"
    end
  end

  def test_regenerated_table_json_uses_golden_keys_not_crs
    population = ParityHarness::ParityPopulation.load
    renderer = ParityHarness::PopulationRenderer.new(population)

    Dir.mktmpdir do |root|
      ParityHarness::PopulationRenderer::PLATFORMS.each { |platform| renderer.render(platform, root: root) }
      table = TABLE.generate(
        population: population,
        renderings_root: root,
        golden_master_path: FIXTURE_GOLDEN,
        causes_path: COMMITTED_CAUSES
      )
      text = JSON.pretty_generate(table.to_h) + "\n"
      refute_match(/"crs"/, text, "regenerated JSON must not label fixture data as CRS")
      refute_json_has_key(table.to_h, "crs")
    end
  end

  def test_rake_parity_check_succeeds_against_committed_report
    assert_path_exists File.join(REPORT_DIR, "parity_table.json"), "committed parity_table.json missing"
    assert_path_exists File.join(REPORT_DIR, "parity_table.md"), "committed parity_table.md missing"

    env = ENV.to_h.merge("GOLDEN_MASTER" => nil)
    _out, err, status = Open3.capture3(
      env, "bundle", "exec", "rake", "parity:check", chdir: File.expand_path("../..", __dir__)
    )
    assert status.success?, "expected rake parity:check to succeed; stderr:\n#{err}"
  end

  def test_rake_lists_parity_table_task
    out, = Open3.capture2("bundle", "exec", "rake", "-T", chdir: File.expand_path("../..", __dir__))
    assert_match(/\bparity:table\b/, out)

    out_tasks, = Open3.capture2("bundle", "exec", "rake", "-P", chdir: File.expand_path("../..", __dir__))
    assert_match(/\bparity:table\b/, out_tasks)
  end

  def refute_json_has_key(value, forbidden_key, path = "$")
    case value
    when Hash
      value.each do |key, child|
        refute_equal forbidden_key, key.to_s, "unexpected #{forbidden_key.inspect} at #{path}.#{key}"
        refute_json_has_key(child, forbidden_key, "#{path}.#{key}")
      end
    when Array
      value.each_with_index { |child, index| refute_json_has_key(child, forbidden_key, "#{path}[#{index}]") }
    end
  end
end
