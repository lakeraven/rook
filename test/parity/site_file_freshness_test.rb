# frozen_string_literal: true

require "test_helper"
require_relative "../../features/harness/step_definitions/site_file_freshness"

class SiteFileFreshnessTest < Minitest::Test
  def test_not_fresh_message_names_site_file_and_reset_command
    message = HarnessSiteFileFreshness.not_fresh_message

    assert_includes message, ParityHarness::CommunityTaxonomySetup::SITE_FILE
    assert_includes message, HarnessSiteFileFreshness::RESET_COMMAND
  end

  def test_site_file_data_true_when_site_row_matches_division
    division = "42"
    rows = [ { ien: "42", pieces: [ "SITE" ] } ]

    assert HarnessSiteFileFreshness.site_file_data?(
      division_ien: division,
      site_rows: rows,
      community_rows_by_name: {}
    )
  end

  def test_site_file_data_true_when_parity_community_has_exact_row
    name = ParityHarness::CommunityTaxonomySetup::COMMUNITIES.first

    assert HarnessSiteFileFreshness.site_file_data?(
      division_ien: "99",
      site_rows: [],
      community_rows_by_name: { name => [ { ien: "1", pieces: [ name ] } ] }
    )
  end

  def test_site_file_data_false_when_both_empty
    refute HarnessSiteFileFreshness.site_file_data?(
      division_ien: "1",
      site_rows: [],
      community_rows_by_name: {}
    )
  end

  def test_site_file_data_false_for_other_division_site_row
    refute HarnessSiteFileFreshness.site_file_data?(
      division_ien: "1",
      site_rows: [ { ien: "2", pieces: [ "SITE" ] } ],
      community_rows_by_name: {}
    )
  end

  def test_site_file_data_false_when_community_name_only_prefix_match
    name = ParityHarness::CommunityTaxonomySetup::COMMUNITIES.first
    partial = "#{name} EXTRA"

    refute HarnessSiteFileFreshness.site_file_data?(
      division_ien: "1",
      site_rows: [],
      community_rows_by_name: { name => [ { ien: "1", pieces: [ partial ] } ] }
    )
  end
end
