# frozen_string_literal: true

require "test_helper"
require_relative "support/rpc_fake_twin"
require_relative "support/taxonomy_members_stub"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/crs_report"
require_relative "../../features/parity/support/community_taxonomy_setup"

class SiteFileSetupTest < Minitest::Test
  COMMUNITY_SETUP = ParityHarness::CommunityTaxonomySetup
  COMMUNITIES = COMMUNITY_SETUP::COMMUNITIES
  TAXONOMY_NAME = COMMUNITY_SETUP::TAXONOMY_NAME
  REPORT = ParityHarness::CrsReport
  UNKNOWN = ParityHarness::RpcDoubles::UNKNOWN_COMMUNITY_IEN

  def setup
    @twin = nil
    @site_setup = nil
    @community_setup = nil
    @crs_report = nil
  end

  def twin = (@twin ||= ParityHarness::RpcDoubles::FakeTwin.new)
  def community_setup = (@community_setup ||= COMMUNITY_SETUP.new(twin))
  def crs_report = (@crs_report ||= REPORT.new(twin))

  def site_file_setup!
    require_relative "../../features/parity/support/site_file_setup"
  end

  def site_setup
    site_file_setup!
    @site_setup ||= ParityHarness::SiteFileSetup.new(twin)
  end

  def site_setup_constants
    site_file_setup!
    ParityHarness::SiteFileSetup
  end

  def filer_calls = twin.calls_to(:filer)

  def site_entry(fm) = fm.dig("90241.02", ParityHarness::RpcDoubles::DIVISION[:ien].to_s)

  def stubbed_with_taxonomy(answers = {}, &block)
    stubbed(answers) do |state|
      ParityHarness::RpcDoubles.with_taxonomy_members_stub(state[:fileman]) { block.call(state) }
    end
  end

  def attach_global_rpc_recorder
    writes = []
    twin.operator_cia.define_singleton_method(:call_rpc_global_array) do |*args|
      writes << args
      nil
    end
    writes
  end

  # -- constants ----------------------------------------------------------------

  def test_community_is_a_parity_community_and_site_file_is_90241_02
    mod = site_setup_constants
    assert_equal "90241.02", mod::SITE_FILE
    assert_includes COMMUNITIES, mod::COMMUNITY
    assert_equal COMMUNITIES.first, mod::COMMUNITY
  end

  # -- empty fake: one shared site entry ----------------------------------------

  def test_run_on_empty_fake_leaves_one_site_entry_pointing_at_parity_taxonomy
    stubbed_with_taxonomy do |state|
      fm = state[:fileman]
      report = site_setup.run

      site = site_entry(fm)
      refute_nil site, "division must have a site entry"
      tax_ien = site[".05"]
      assert_equal TAXONOMY_NAME, fm.dig("9002226", tax_ien, ".01")
      members = fm.fetch("9002226.02101", {}).select { |iens, _| iens.end_with?(",#{tax_ien},") }
                         .map { |_iens, row| row[".01"] }
      assert_includes members, site_setup_constants::COMMUNITY
      assert_equal report[:taxonomy_ien].to_s, tax_ien
    end
  end

  # -- order: community taxonomy first ------------------------------------------

  def test_after_community_taxonomy_setup_ensure_site_needs_no_more_writes
    stubbed_with_taxonomy do
      global_writes = attach_global_rpc_recorder
      community_setup.run
      filer_after_community = filer_calls.size
      global_after_community = global_writes.size

      site_setup.run
      taxonomy = crs_report.ensure_site!(community: site_setup_constants::COMMUNITY)

      assert_equal filer_after_community, filer_calls.size, "ensure_site! must not filer after shared setup"
      assert_equal global_after_community, global_writes.size, "ensure_site! must not call BQI/BGPG RPCs after shared setup"
      assert_equal TAXONOMY_NAME, taxonomy.fetch(:name)
    end
  end

  # -- order: shared site setup first -------------------------------------------

  def test_after_site_setup_community_taxonomy_run_files_nothing_new
    stubbed_with_taxonomy do
      site_setup.run
      crs_report.ensure_site!(community: site_setup_constants::COMMUNITY)
      twin.calls.clear

      second_community = community_setup.run
      assert_empty second_community[:created][:communities]
      refute second_community[:created][:taxonomy]
      assert_empty second_community[:created][:members]
      refute second_community[:created][:site]
      refute second_community[:created][:site_updated]
      assert_empty filer_calls
    end
  end

  def test_second_site_setup_run_files_nothing
    stubbed_with_taxonomy do
      site_setup.run
      twin.calls.clear
      site_setup.run
      assert_empty filer_calls
    end
  end

  # -- fail closed --------------------------------------------------------------

  def test_filer_refusing_site_file_raises_failed_with_site_file_in_message
    holder = {}
    failed = site_setup_constants::Failed
    filer = lambda do |**kwargs|
      if kwargs.fetch(:rows).any? { |row| row[:file].to_s == "90241.02" }
        { success: false, iens: {}, errors: [ "site file locked" ] }
      else
        holder.fetch(:base).call(**kwargs)
      end
    end
    error = stubbed_with_taxonomy(filer: filer) do |state|
      holder[:base] = ParityHarness::RpcDoubles.default_filer(state)
      assert_raises(failed) { site_setup.run }
    end
    assert_match(/could not set up site file 90241\.02/, error.message)
    assert_match(/site file locked/, error.message)
  end

  def test_site_list_all_rpc_error_raises_failed_with_no_filer_calls
    failed = site_setup_constants::Failed
    list_base = {}
    broken_site_list = lambda do |**kwargs|
      raise RpmsRpc::Client::RpcError, "DDR LISTER could not list #90241.02" if kwargs[:file].to_s == "90241.02"

      list_base.fetch(:list_all).call(**kwargs)
    end
    stubbed_with_taxonomy(list_all: broken_site_list) do |state|
      list_base[:list_all] = ParityHarness::RpcDoubles.default_list_all(state[:fileman])
      error = assert_raises(failed) { site_setup.run }
      assert_match(/could not set up site file 90241\.02/, error.message)
      assert_match(/90241|lister|list/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_site_on_another_taxonomy_raises_failed_before_any_filer_call
    failed = site_setup_constants::Failed
    stubbed_with_taxonomy do |state|
      fm = state[:fileman]
      fm["9002226"]["8"] = { ".01" => "OTHER TAXONOMY", ".15" => "9999999.05" }
      fm["9002226"]["9"] = { ".01" => TAXONOMY_NAME, ".15" => "9999999.05" }
      div = ParityHarness::RpcDoubles::DIVISION
      fm["90241.02"][div[:ien].to_s] = { ".01" => div[:ien].to_s, ".04" => "N", ".05" => "8" }
      COMMUNITIES.each_with_index do |name, i|
        code = (901 + i).to_s
        fm["9999999.05"][(30 + i).to_s] = {
          ".01" => name,
          ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
          ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
          ".07" => code,
          ".08" => "9999#{code}"
        }
      end
      fm["9002226.02101"]["1,9,"] = { ".01" => COMMUNITIES.first, ".02" => COMMUNITIES.first }

      error = assert_raises(failed) { site_setup.run }
      assert_match(/could not set up site file 90241\.02/, error.message)
      assert_empty filer_calls
    end
  end

  # -- live twin ----------------------------------------------------------------

  def test_live_site_file_setup_is_idempotent_and_lists_community
    skip "set ROOK_RPMS_HOST (and the persona codes) to run the site file live check" unless ParityHarness::CrsTwin.configured?
    site_file_setup!
    mod = ParityHarness::SiteFileSetup
    ParityHarness::RpcDoubles.rpms_rpc!
    live = ParityHarness::CrsTwin.from_env
    begin
      mod.new(live).run
      REPORT.new(live).ensure_site!(community: mod::COMMUNITY)
      COMMUNITY_SETUP.new(live).run
      mod.new(live).run

      live.as_operator do |cia|
        tax_rows = RpmsRpc::DdrFileman.list_all(file: "9002226", fields: "@;.01", part: TAXONOMY_NAME, xref: "B")
          .select { |e| e[:pieces].first == TAXONOMY_NAME }
        assert_equal 1, tax_rows.size
        tax_ien = tax_rows.first[:ien].to_i

        members = RpmsRpc::DdrFileman.list_all(file: "9002226.02101", fields: "@;.01", iens: ",#{tax_ien},", xref: "#")
          .map { |e| e[:pieces].first }
        assert_includes members, mod::COMMUNITY

        division_ien = cia.division[:ien]
        sites = RpmsRpc::Crs.site_parameters
        division_sites = sites.select { |s| s[:location][:ien].to_s == division_ien.to_s }
        assert_equal 1, division_sites.size
        assert_equal tax_ien, division_sites.first[:community_taxonomy][:ien].to_i
      end
    ensure
      live.close
    end
  end

  private

  def stubbed(answers = {}, &block)
    ParityHarness::RpcDoubles.with_rpc_stubs(twin, answers, &block)
  end
end
