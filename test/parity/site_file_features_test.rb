# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require_relative "../../features/harness/step_definitions/site_file_features"

class SiteFileFeaturesTest < Minitest::Test
  EXPECTED_COMMUNITY_FIRST = [
    "features/harness/community_taxonomy.feature",
    "features/harness/a1c_seeding.feature",
    "features/harness/crs_report.feature",
    "features/harness/crs_report_bp_depression.feature",
    "features/harness/golden_master.feature",
    "features/harness/shipped_population_seeding.feature"
  ].freeze

  EXPECTED_CRS_FIRST = [
    "features/harness/a1c_seeding.feature",
    "features/harness/crs_report.feature",
    "features/harness/crs_report_bp_depression.feature",
    "features/harness/golden_master.feature",
    "features/harness/shipped_population_seeding.feature",
    "features/harness/community_taxonomy.feature"
  ].freeze

  def test_derived_lists_match_harness_site_file_features
    assert_equal EXPECTED_COMMUNITY_FIRST, HarnessSiteFileFeatures.community_first_features
    assert_equal EXPECTED_CRS_FIRST, HarnessSiteFileFeatures.crs_first_features
  end

  def test_commented_site_file_tag_does_not_count
    Dir.mktmpdir("rook-site-file-features") do |root|
      harness = File.join(root, "features", "harness")
      FileUtils.mkdir_p(harness)
      File.write(
        File.join(harness, "community_taxonomy.feature"),
        <<~FEATURE
          @harness @site_file
          Feature: community

          Scenario: one
            Given harness setup runs
        FEATURE
      )
      File.write(
        File.join(harness, "other.feature"),
        <<~FEATURE
          # @site_file
          Feature: other

          Scenario: two
            Given nothing
        FEATURE
      )
      File.write(
        File.join(harness, "tagged.feature"),
        <<~FEATURE
          @site_file
          Feature: tagged

          Scenario: three
            Given nothing
        FEATURE
      )

      assert_equal [
        "features/harness/community_taxonomy.feature",
        "features/harness/tagged.feature"
      ], HarnessSiteFileFeatures.site_file_features(root)
    end
  end
end
