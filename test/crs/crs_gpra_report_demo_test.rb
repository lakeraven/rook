# frozen_string_literal: true

require "fileutils"
require "open3"
require "test_helper"

class CrsGpraReportDemoTest < Minitest::Test
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  DEMO = File.join(REPO_ROOT, "examples/crs_gpra_report_demo.rb").freeze
  BANNER = "Synthetic data. CRS v25 logic for 5 measures, tested against scenarios written from the " \
           "CRS v25 specification. Not yet compared with an actual CRS run."

  def test_demo_script_exists
    assert_path_exists DEMO, "expected examples/crs_gpra_report_demo.rb"
  end

  def test_rpms_epic_and_greenway_exit_zero_and_print_fixture_set
    assert_path_exists DEMO, "expected examples/crs_gpra_report_demo.rb"
    %w[rpms epic greenway].each do |fixture_set|
      Dir.mktmpdir do |tmpdir|
        html_path = File.join(tmpdir, "crs_gpra_report.html")
        out, err, status = Open3.capture3(
          "ruby", "-Ilib", DEMO, fixture_set, html_path,
          chdir: REPO_ROOT
        )
        assert status.success?, "expected exit 0 for #{fixture_set}; stderr:\n#{err}\nstdout:\n#{out}"
        assert_includes out, fixture_set
        assert_includes out, BANNER
        assert_path_exists html_path
        refute_empty File.read(html_path, encoding: "UTF-8")
      end
    end
  end

  def test_unknown_fixture_set_exits_nonzero
    assert_path_exists DEMO, "expected examples/crs_gpra_report_demo.rb"
    out, err, status = Open3.capture3("ruby", "-Ilib", DEMO, "not-a-fixture", chdir: REPO_ROOT)
    refute status.success?
    combined = "#{out}#{err}"
    assert_includes combined, "not-a-fixture"
  end
end
