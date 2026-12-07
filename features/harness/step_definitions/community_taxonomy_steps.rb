# frozen_string_literal: true

# Steps for features/harness/community_taxonomy.feature (rook#147).

require_relative "../../../test/parity/support/rpc_fake_twin"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/community_taxonomy_setup"

module HarnessCommunityTaxonomyWorld
  PREFIX = ParityHarness::CommunityTaxonomySetup::PREFIX
  COMMUNITIES = ParityHarness::CommunityTaxonomySetup::COMMUNITIES
  TAXONOMY_NAME = ParityHarness::CommunityTaxonomySetup::TAXONOMY_NAME

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def live_twin? = ParityHarness::CrsTwin.live_check == :run

  def parity_twin
    @parity_twin ||= live_twin? ? ParityHarness::CrsTwin.from_env : ParityHarness::RpcDoubles::FakeTwin.new
  end

  def run_setup_on(twin)
    ParityHarness::RpcDoubles.rpms_rpc! if live_twin?
    if twin.is_a?(ParityHarness::RpcDoubles::FakeTwin)
      ParityHarness::RpcDoubles.with_rpc_stubs(twin) do |state|
        @fileman = state[:fileman]
        @setup_report = ParityHarness::CommunityTaxonomySetup.new(twin).run
      end
    else
      @fileman = nil
      @setup_report = ParityHarness::CommunityTaxonomySetup.new(twin).run
    end
  end

  def double_reads
    answers = {
      list_all: ParityHarness::RpcDoubles.default_list_all(@fileman),
      lister: ParityHarness::RpcDoubles.default_lister(@fileman),
      gets_entry: ParityHarness::RpcDoubles.default_gets_entry(@fileman),
      site_parameters: ParityHarness::RpcDoubles.default_site_parameters(@fileman)
    }
    ParityHarness::RpcDoubles.with_rpc_stubs(parity_twin, answers) { yield }
  end

  def operator_read
    if @fileman
      double_reads { yield }
    else
      parity_twin.as_operator { yield }
    end
  end

  def community_names_on_twin
    names = []
    operator_read do
      COMMUNITIES.each do |name|
        rows = RpmsRpc::DdrFileman.list_all(file: "9999999.05", fields: "@;.01", part: name, xref: "B")
          .select { |e| e[:pieces].first == name }
        harness_assert rows.size == 1, "expected exactly one COMMUNITY entry for #{name.inspect}, got #{rows.size}"
        names << rows.first[:pieces].first
      end
    end
    names
  end

  def taxonomy_named_once_on_b
    operator_read do
      rows = RpmsRpc::DdrFileman.list_all(file: "9002226", fields: "@;.01", part: TAXONOMY_NAME, xref: "B")
        .select { |e| e[:pieces].first == TAXONOMY_NAME }
      harness_assert rows.size == 1, "expected exactly one TAXONOMY named #{TAXONOMY_NAME.inspect}, got #{rows.size}"
    end
  end

  def site_parameters_count_for_division(site_ien)
    operator_read do
      sites = RpmsRpc::Crs.site_parameters
      sites.count { |s| s[:location][:ien].to_i == site_ien.to_i }
    end
  end

  def taxonomy_member_names(tax_ien)
    operator_read do
      RpmsRpc::DdrFileman.list_all(file: "9002226.02101", fields: "@;.01", iens: ",#{tax_ien},", xref: "#")
        .map { |e| e[:pieces].first }
    end
  end

  def site_community_taxonomy_ien(site_ien)
    operator_read do
      sites = RpmsRpc::Crs.site_parameters
      site = sites.find { |s| s[:location][:ien].to_i == site_ien.to_i }
      harness_assert site, "BGP SITE PARAMETERS must have an entry for site ien #{site_ien}"
      site[:community_taxonomy]&.fetch(:ien)
    end
  end
end
World(HarnessCommunityTaxonomyWorld)

When("harness setup runs") do
  run_setup_on(parity_twin)
end

When("harness setup runs twice") do
  twin = parity_twin
  ParityHarness::RpcDoubles.rpms_rpc! if live_twin?
  if twin.is_a?(ParityHarness::RpcDoubles::FakeTwin)
    ParityHarness::RpcDoubles.with_rpc_stubs(twin) do |state|
      @fileman = state[:fileman]
      setup = ParityHarness::CommunityTaxonomySetup.new(twin)
      @first_report = setup.run
      filer_before = twin.calls_to(:filer).size
      @second_report = setup.run
      @filer_delta = twin.calls_to(:filer).size - filer_before
    end
  else
    @fileman = nil
    setup = ParityHarness::CommunityTaxonomySetup.new(twin)
    @first_report = setup.run
    @second_report = setup.run
    @filer_delta = 0
  end
end

Then("the site's GPRA community taxonomy lists every community the parity population uses") do
  tax_ien = @setup_report[:taxonomy_ien]
  members = taxonomy_member_names(tax_ien)
  communities = HarnessCommunityTaxonomyWorld::COMMUNITIES
  harness_assert members.sort == communities.sort,
    "taxonomy members #{members.inspect} must list every parity community #{communities.inspect}"
  harness_assert members.size == communities.size, "an empty or partial member list must not pass"
end

Then("every parity community is in the COMMUNITY file with the {string} prefix") do |prefix|
  names = community_names_on_twin
  harness_assert names.all? { |n| n.start_with?(prefix) }, "every community must carry #{prefix.inspect}"
  harness_assert names.sort == HarnessCommunityTaxonomyWorld::COMMUNITIES.sort,
    "COMMUNITY must hold exactly the parity communities"
end

Then("the division has a CRS site entry pointing at the taxonomy") do
  tax_ien = @setup_report[:taxonomy_ien]
  site_tax = site_community_taxonomy_ien(@setup_report[:site_ien])
  harness_assert site_tax.to_i.positive?, "the site entry must point at a community taxonomy"
  harness_assert tax_ien == site_tax.to_i, "the site taxonomy must be the setup taxonomy"
end

Then("the taxonomy holds each community once") do
  tax_ien = @first_report[:taxonomy_ien]
  members = taxonomy_member_names(tax_ien)
  communities = HarnessCommunityTaxonomyWorld::COMMUNITIES
  harness_assert members.sort == communities.sort,
    "taxonomy members #{members.inspect} must match parity communities #{communities.inspect}"
  communities.each do |name|
    count = members.count { |m| m == name }
    harness_assert count == 1, "#{name} must appear once in the taxonomy, not #{count} times"
  end
end

Then("no second site entry or community entry is filed") do
  if parity_twin.is_a?(ParityHarness::RpcDoubles::FakeTwin)
    harness_assert @filer_delta.zero?, "a second setup run must send no filer calls on the double"
  end
  harness_assert @second_report[:created][:communities].empty?,
    "a second run must not file community entries"
  harness_assert !@second_report[:created][:taxonomy], "a second run must not file a taxonomy"
  harness_assert @second_report[:created][:members].empty?,
    "a second run must not file taxonomy members"
  harness_assert !@second_report[:created][:site], "a second run must not ADD a site entry"
  harness_assert !@second_report[:created][:site_updated], "a second run must not EDIT the site entry"
  harness_assert @first_report[:taxonomy_ien] == @second_report[:taxonomy_ien],
    "taxonomy ien must be unchanged after a second setup run"
  harness_assert @first_report[:site_ien] == @second_report[:site_ien],
    "site ien must be unchanged after a second setup run"

  community_names_on_twin
  taxonomy_named_once_on_b
  count = site_parameters_count_for_division(@second_report[:site_ien])
  harness_assert count == 1,
    "BGP SITE PARAMETERS must list exactly one entry for the division, not #{count}"
end
