# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "open3"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

class ParityTableCommittedTest < Minitest::Test
  TABLE = ParityHarness::ParityTable
  REPORT_DIR = File.expand_path("../../features/parity/report", __dir__).freeze
  FIXTURE_GOLDEN = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__).freeze
  COMMITTED_CAUSES = File.expand_path("../../features/parity/mismatch_causes.yml", __dir__).freeze

  def test_committed_report_matches_regeneration
    assert_path_exists COMMITTED_CAUSES, "committed mismatch_causes.yml missing"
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

      json_path = File.join(REPORT_DIR, "parity_table.json")
      md_path = File.join(REPORT_DIR, "parity_table.md")
      assert_path_exists json_path, "committed parity_table.json missing"
      assert_path_exists md_path, "committed parity_table.md missing"

      assert_equal "#{JSON.pretty_generate(table.to_h)}\n", File.read(json_path)
      assert_equal table.to_markdown, File.read(md_path)
    end
  end

  def test_rake_parity_check_succeeds_against_committed_report
    assert_path_exists File.join(REPORT_DIR, "parity_table.json"), "committed parity_table.json missing"
    assert_path_exists File.join(REPORT_DIR, "parity_table.md"), "committed parity_table.md missing"

    _out, err, status = Open3.capture3("bundle", "exec", "rake", "parity:check", chdir: File.expand_path("../..", __dir__))
    assert status.success?, "expected rake parity:check to succeed; stderr:\n#{err}"
  end

  def test_rake_lists_parity_table_task
    out, = Open3.capture2("bundle", "exec", "rake", "-T", chdir: File.expand_path("../..", __dir__))
    assert_match(/\bparity:table\b/, out)

    out_tasks, = Open3.capture2("bundle", "exec", "rake", "-P", chdir: File.expand_path("../..", __dir__))
    assert_match(/\bparity:table\b/, out_tasks)
  end
end
