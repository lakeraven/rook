# frozen_string_literal: true

require "test_helper"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/community_taxonomy_setup"
require_relative "support/live_gate"

# Live twin check for GPRA community taxonomy harness setup (rook#147). With
# no twin variables set the suite skips, and a skip is not a pass. A partial
# configuration fails, naming each missing variable. Every assertion reads
# through rpms-rpc, not the setup report alone.
class CommunityTaxonomyLiveTest < Minitest::Test
  include ParityHarness::LiveGate

  SETUP = ParityHarness::CommunityTaxonomySetup
  COMMUNITIES = SETUP::COMMUNITIES
  PREFIX = SETUP::PREFIX
  TAXONOMY_NAME = SETUP::TAXONOMY_NAME

  def setup
    require_live_twin!
    ParityHarness::RpcDoubles.rpms_rpc!
  end

  def twin = (@twin ||= ParityHarness::CrsTwin.from_env)
  def setup_obj = SETUP.new(twin)

  def test_setup_twice_leaves_one_community_one_member_and_a_site_pointing_at_the_taxonomy
    first = setup_obj.run
    second = setup_obj.run

    twin.as_operator do
      COMMUNITIES.each do |name|
        rows = RpmsRpc::DdrFileman.list_all(file: "9999999.05", fields: "@;.01", part: name, xref: "B")
          .select { |e| e[:pieces].first == name }
        assert_equal 1, rows.size, "COMMUNITY #{name.inspect} must exist exactly once on the B index"
        assert rows.first[:pieces].first.start_with?(PREFIX), "parity communities carry the harness prefix"
      end

      tax_rows = RpmsRpc::DdrFileman.list_all(file: "9002226", fields: "@;.01", part: TAXONOMY_NAME, xref: "B")
        .select { |e| e[:pieces].first == TAXONOMY_NAME }
      assert_equal 1, tax_rows.size, "TAXONOMY #{TAXONOMY_NAME.inspect} must exist exactly once on the B index"
      assert_equal first[:taxonomy_ien], tax_rows.first[:ien].to_i

      tax_fields = RpmsRpc::DdrFileman.gets_entry(file: "9002226", iens: "#{first[:taxonomy_ien]},", fields: ".15", flags: "I")
      assert_equal "9999999.05", tax_fields[:fields].dig(".15", :internal).to_s,
        "the harness taxonomy must point at the COMMUNITY file (.15)"

      members = RpmsRpc::DdrFileman.list_all(file: "9002226.02101", fields: "@;.01;.02", iens: ",#{first[:taxonomy_ien]},", xref: "#")
        .map { |e| e[:pieces].first }
      assert_equal COMMUNITIES.sort, members.sort, "taxonomy members must be exactly the parity communities"

      # Supplementary CRS warning check; member reads above are the primary proof.
      check = RpmsRpc::Crs.community_taxonomy(first[:taxonomy_ien])
      assert_empty check[:warnings], "COMCHK must raise no warnings for members on COMMUNITY"

      site_read = RpmsRpc::DdrFileman.gets_entry(file: "90241.02", iens: "#{first[:site_ien]},", fields: ".04", flags: "I")
      eiss = site_read[:fields].dig(".04", :internal).to_s
      assert_includes %w[Y N], eiss, "site .04 (web EISS inclusion) must be filed as Y or N"

      sites = RpmsRpc::Crs.site_parameters
      division_sites = sites.select { |s| s[:location][:ien].to_i == first[:site_ien] }
      assert_equal 1, division_sites.size,
        "BGP SITE PARAMETERS must answer exactly one entry for the signed-on division"
      site = division_sites.first
      assert_equal first[:taxonomy_ien], site[:community_taxonomy][:ien].to_i
    end

    assert_empty second[:created][:communities]
    refute second[:created][:taxonomy]
    assert_empty second[:created][:members]
    refute second[:created][:site]
    refute second[:created][:site_updated]
    assert_equal first[:taxonomy_ien], second[:taxonomy_ien]
    assert_equal first[:site_ien], second[:site_ien]
    assert_equal first[:community_iens], second[:community_iens]
  end
end
