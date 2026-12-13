# frozen_string_literal: true

require "test_helper"
require "date"
require "set"
require "rook/crs/national_gpra_report"
require_relative "support/crs_release_names_scan"

# Scan needles in this file (excluded from the repo scan): crs-v25, @crs-v25, v25.1
class CrsReleaseNamesTest < Minitest::Test
  SCAN = CrsReleaseNamesScan
  README = File.expand_path("../docs/measures/README.md", __dir__).freeze
  EXPECTED_MEASURE_IDS = %w[
    crs-v26-diabetes-poor-glycemic-control
    crs-v26-diabetes-good-glycemic-control
    crs-v26-controlling-high-blood-pressure
    crs-v26-depression-screening-12-17
    crs-v26-depression-screening-18-
  ].freeze

  def test_tracked_files_and_evidence_dir_are_present
    files = SCAN.tracked_files
    assert_operator files.size, :>, 0, "git ls-files must list tracked paths"
    assert SCAN.evidence_dir_exists?, "v25 evidence directory must exist under docs/measures/evidence/crs-v25/"
  end

  def test_line_allowed_rejects_live_v25_tags_and_ids_even_when_superseded
    refute SCAN.line_allowed?('Before("@crs-v25") do # superseded')
    refute SCAN.line_allowed?('def id = "crs-v25-x" # superseded')
    assert SCAN.line_allowed?("# BGP v25.1 Build 98 (v25 evidence, superseded by CRS 26.0)")
    assert SCAN.line_allowed?('refute_includes path, "crs-v25" # v25 stem is superseded')
    assert SCAN.line_allowed?("`evidence/crs-v25/spec/populations.txt`")
    assert SCAN.line_allowed?('    "crs-v25/spec/populations.txt": {')
    refute SCAN.line_allowed?('"crs-v25-x/spec/populations.txt"')
    refute SCAN.line_allowed?('require "rook/crs-v25/measures"')
    refute SCAN.line_allowed?("features/crs-v25/x.feature")
    refute SCAN.line_allowed?("crs-v25-foo")
  end

  def test_no_current_reference_names_v25_outside_history
    files = SCAN.tracked_files
    assert_operator files.size, :>, 0, "git ls-files must list tracked paths"
    assert SCAN.evidence_dir_exists?, "v25 evidence directory must exist under docs/measures/evidence/crs-v25/"

    offenses = SCAN.offenses
    return if offenses.empty?

    flunk("lines must cite superseded history or drop v25 naming:\n#{offenses.join("\n")}")
  end

  def test_each_crs_measure_id_uses_crs_v26_stem
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
    report = Rook::Crs::NationalGpraReport.new(resources: [], period: period)
    ids = report.results.map { |r| r.measure.id }
    assert_equal EXPECTED_MEASURE_IDS.sort, ids.sort
    ids.each do |id|
      assert id.start_with?("crs-v26-"), "#{id} must use crs-v26- stem"
    end
  end

  def test_readme_names_crs_26_and_twin_and_supersedes_v25
    body = File.read(README, encoding: "UTF-8")
    assert_includes body, "CRS 26.0"
    assert_match(/twin/i, body)
    assert_includes body, "superseded"
    refute_includes body, "targets **CRS v25**"
  end
end
