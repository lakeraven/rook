# frozen_string_literal: true

require_relative "../../parity/support/community_taxonomy_setup"

# Fresh-twin checks for site_file_order harness scenarios (rook#200).

module HarnessSiteFileFreshness
  RESET_COMMAND = "docker volume rm rpms-rpc_rpms-data"
  SETUP = ParityHarness::CommunityTaxonomySetup

  module_function

  def not_fresh_message
    "twin is not fresh (division site entry in #{SETUP::SITE_FILE} or a parity COMMUNITY entry " \
      "is already present); reset with #{RESET_COMMAND} and rerun this scenario alone"
  end

  def site_file_data?(division_ien:, site_rows:, community_rows_by_name:)
    division = division_ien.to_s
    site_present = site_rows.any? { |entry| entry[:ien].to_s == division }
    community_present = SETUP::COMMUNITIES.any? do |name|
      (community_rows_by_name[name] || []).any? { |entry| entry[:pieces].first == name }
    end
    site_present || community_present
  end
end
