# frozen_string_literal: true

require "cgi/escape"
require "fileutils"
require "open3"
require "test_helper"

class CrsGpraReportDemoTest < Minitest::Test
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  DEMO = File.join(REPO_ROOT, "examples/crs_gpra_report_demo.rb").freeze

  def renderer_constants
    require "rook/crs/report_renderer"
    Rook::Crs::ReportRenderer
  end

  def test_demo_script_exists
    assert_path_exists DEMO, "expected examples/crs_gpra_report_demo.rb"
  end

  def test_rpms_stdout_fixture_set_line_measures_not_verified_and_html_banner
    assert_path_exists DEMO, "expected examples/crs_gpra_report_demo.rb"
    Dir.mktmpdir do |tmpdir|
      html_path = File.join(tmpdir, "crs_gpra_report.html")
      out, err, status = Open3.capture3(
        "ruby", "-Ilib", DEMO, "rpms", html_path,
        chdir: REPO_ROOT
      )
      assert status.success?, "expected exit 0 for rpms; stderr:\n#{err}\nstdout:\n#{out}"
      assert_equal "Fixture set: rpms", out.lines.map(&:chomp).find { |l| l.start_with?("Fixture set:") }

      banner = renderer_constants::BANNER
      not_verified = renderer_constants::NOT_VERIFIED
      assert_includes out, banner
      measure_lines = out.lines.select { |l| l.match?(/\d+\s+\d+/) && l.include?(not_verified) }
      assert_equal 5, measure_lines.size, "expected five measure lines ending with not verified"
      measure_lines.each do |line|
        assert line.rstrip.end_with?(not_verified), "measure line did not end with not verified: #{line.inspect}"
      end

      html = File.read(html_path, encoding: "UTF-8")
      refute_empty html
      assert_includes html, CGI.escapeHTML(banner)
      assert_includes html, CGI.escapeHTML(not_verified)
    end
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
        assert_equal "Fixture set: #{fixture_set}",
          out.lines.map(&:chomp).find { |l| l.start_with?("Fixture set:") }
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
