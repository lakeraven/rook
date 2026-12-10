# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/community_taxonomy_setup"

# ParityHarness::CommunityTaxonomySetup (#99 step 3, rook#147) files invented
# parity communities, a GPRA community taxonomy and a CRS site entry on the
# twin through DDR FILER only, as the operator persona. These tests run
# without a wire: RpcDoubles records filer rows and serves FileMan reads.
class CommunityTaxonomySetupTest < Minitest::Test
  include ParityHarness::RpcDoubles

  SUPPORT_DIR = File.expand_path("../../features/parity/support", __dir__)
  SETUP = ParityHarness::CommunityTaxonomySetup
  FAILED = SETUP::SetupFailed
  PREFIX = SETUP::PREFIX
  COMMUNITIES = SETUP::COMMUNITIES
  CHARLIE = "ZZROOKPARITY CHARLIE"
  TAXONOMY_NAME = SETUP::TAXONOMY_NAME
  M_SIGNS = [ /yottadb/i, /\^DIE\b/, /\^DIC\b/, /\^DIQ\b/, /\^XLFDT/, /\^BGPXDU/, /IO\.popen/, /\bHALT\b/, /ydb_gbldir/ ].freeze
  UNKNOWN = ParityHarness::RpcDoubles::UNKNOWN_COMMUNITY_IEN

  def twin = (@twin ||= FakeTwin.new)
  def setup_obj = (@setup_obj ||= SETUP.new(twin))
  def stubbed(answers = {}, &) = ParityHarness::RpcDoubles.with_rpc_stubs(twin, answers, &)

  def filer_calls = twin.calls_to(:filer)

  def filer_rows
    filer_calls.flat_map { |c| c.kwargs.fetch(:rows) }
  end

  def fm_date(date = Date.today)
    ((date.year - 1700) * 10_000) + (date.month * 100) + date.day
  end

  def filer_without_rows(state, &drop)
    base = ParityHarness::RpcDoubles.default_filer(state)
    lambda do |**kwargs|
      rows = kwargs.fetch(:rows).reject { |row| drop.call(row) }
      base.call(**kwargs.merge(rows: rows))
    end
  end

  def site_entry(fm) = fm.dig("90241.02", DIVISION[:ien].to_s)

  def stock_community_names
    ParityHarness::RpcDoubles.fileman.fetch("9999999.05").values.map { |f| f[".01"] }
  end

  # -- constants and invented names ---------------------------------------------

  def test_parity_communities_use_the_prefix_are_short_and_avoid_stock_names
    assert_equal "ZZROOKPARITY ", PREFIX
    assert_equal "ZZROOKPARITY GPRA COMMUNITIES", TAXONOMY_NAME
    assert_equal 2, COMMUNITIES.size
    assert COMMUNITIES.frozen?
    COMMUNITIES.each do |name|
      assert name.start_with?(PREFIX), name
      assert_operator name.length, :<=, 30
      refute_includes stock_community_names, name
    end
    assert_includes COMMUNITIES, "ZZROOKPARITY ALPHA"
    assert_includes COMMUNITIES, "ZZROOKPARITY BRAVO"
    assert SETUP.const_defined?(:OUTSIDE_COMMUNITIES), "CommunityTaxonomySetup must define OUTSIDE_COMMUNITIES"
    outside = SETUP.const_get(:OUTSIDE_COMMUNITIES)
    assert outside.frozen?
    assert_includes outside, CHARLIE
    refute_includes COMMUNITIES, CHARLIE
  end

  def test_community_taxonomy_setup_carries_no_direct_mode_m
    path = File.join(SUPPORT_DIR, "community_taxonomy_setup.rb")
    assert_path_exists path
    source = File.read(path).gsub(/^\s*#.*$/, "")
    M_SIGNS.each do |sign|
      refute_match sign, source, "community_taxonomy_setup.rb carries direct-mode M (#{sign.source})"
    end
  end

  # -- first run: lookups, filer contract, report --------------------------------

  def test_first_run_files_communities_taxonomy_members_and_site_as_the_operator
    report = stubbed { @report = setup_obj.run }

    first_community = COMMUNITIES.first
    name_lookup = twin.calls.find do |c|
      %i[list_all lister].include?(c.api) && c.kwargs[:file].to_s == "9999999.05" &&
        c.kwargs[:xref].to_s == "B" && c.kwargs[:part].to_s == first_community
    end
    refute_nil name_lookup, "exact-name COMMUNITY B lookup for the first parity community"
    unknown_read = twin.calls.find do |c|
      next false unless %i[list_all lister gets_entry].include?(c.api)
      next false unless c.kwargs[:file].to_s == "9999999.05"

      if c.api == :gets_entry
        c.kwargs[:iens].to_s.delete_suffix(",") == UNKNOWN
      else
        c.kwargs[:part].to_s == "UNKNOWN" && c.kwargs[:xref].to_s == "B"
      end
    end
    refute_nil unknown_read, "read of the stock UNKNOWN community for county/state"
    first_filer_at = twin.calls.index { |c| c.api == :filer }
    refute_nil first_filer_at
    [ name_lookup, unknown_read ].each do |read_call|
      assert_operator first_filer_at, :>, twin.calls.index(read_call),
        "the first filer call comes after prerequisite reads (read-backs after writes are allowed)"
    end
    assert (twin.calls - filer_calls).all? { |c| c.persona == :operator }, "reads and writes run as the operator persona"
    assert filer_calls.all? { |c| c.persona == :operator }

    rows = filer_rows
    community_rows = COMMUNITIES.flat_map do |name|
      i = COMMUNITIES.index(name) + 1
      code = (900 + i).to_s
      stcty = "9999#{code}"
      [
        { file: "9999999.05", field: ".01", value: name },
        { file: "9999999.05", field: ".02", value: ParityHarness::RpcDoubles.fileman.dig("9999999.05", UNKNOWN, ".02") },
        { file: "9999999.05", field: ".03", value: ParityHarness::RpcDoubles.fileman.dig("9999999.05", UNKNOWN, ".03") },
        { file: "9999999.05", field: ".07", value: code },
        { file: "9999999.05", field: ".08", value: stcty }
      ]
    end
    community_rows.each do |expected|
      match = rows.find { |r| r[:file].to_s == expected[:file] && r[:field].to_s == expected[:field] && r[:value].to_s == expected[:value] }
      assert match, "expected a filer row #{expected.inspect} among #{rows.inspect}"
    end

    tax_row = rows.find { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".01" }
    refute_nil tax_row
    assert_equal TAXONOMY_NAME, tax_row[:value]
    assert_equal OPERATOR_DUZ.to_s, rows.find { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".05" }[:value]

    COMMUNITIES.each do |name|
      member = rows.select { |r| r[:file].to_s == "9002226.02101" && r[:value].to_s == name }
      assert_equal 2, member.size, "each member files .01 and .02 for #{name}"
      assert member.all? { |r| r[:field].to_s == ".01" || r[:field].to_s == ".02" }
    end

    site_rows = rows.select { |r| r[:file].to_s == "90241.02" }
    assert site_rows.any? { |r| r[:field].to_s == ".01" && r[:value].to_s == DIVISION[:ien].to_s }
    assert site_rows.any? { |r| r[:field].to_s == ".04" && r[:value].to_s == "N" }
    site_tax = site_rows.find { |r| r[:field].to_s == ".05" }
    refute_nil site_tax
    pin_call = filer_calls.find { |c| c.kwargs[:iens].to_h[1].to_s == DIVISION[:ien].to_s }
    refute_nil pin_call, "the site entry is ADDed with the division ien pinned as DINUM"

    COMMUNITIES.each do |name|
      comm_call = filer_calls.find do |c|
        c.kwargs[:rows].any? do |r|
          r[:file].to_s == "9999999.05" && r[:field].to_s == ".01" && r[:value].to_s == name
        end
      end
      refute_nil comm_call, "expected an ADD filer call for community #{name}"
      comm_rows = comm_call.kwargs[:rows].select { |r| r[:file].to_s == "9999999.05" }
      assert_equal 5, comm_rows.size, "each community files five top-level fields for #{name}"
      assert_equal %w[.01 .02 .03 .07 .08], comm_rows.map { |r| r[:field].to_s }.sort
      assert comm_rows.all? { |r| r[:iens].to_s == "+1," }, "community ADD rows use +1, iens"
    end

    tax_ien = report[:taxonomy_ien]
    assert_equal "+1,", rows.find { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".01" }[:iens].to_s
    assert_equal fm_date.to_s, rows.find { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".09" }[:value].to_s
    assert_equal "9999999.05", rows.find { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".15" }[:value].to_s

    COMMUNITIES.each_with_index do |name, offset|
      member_iens = "+#{offset + 1},#{tax_ien},"
      member_rows = rows.select { |r| r[:file].to_s == "9002226.02101" && r[:value].to_s == name }
      assert_equal 2, member_rows.size
      assert member_rows.all? { |r| r[:iens].to_s == member_iens },
        "member #{name} rows use iens #{member_iens}"
    end

    assert_equal "+1,", site_rows.find { |r| r[:field].to_s == ".01" }[:iens].to_s
    assert_equal tax_ien.to_s, site_tax[:value].to_s, "site .05 must be the taxonomy ien from the report"

    assert_kind_of Hash, report
    filed_communities = COMMUNITIES + SETUP::OUTSIDE_COMMUNITIES
    assert_equal filed_communities.size, report[:community_iens].size
    assert report[:taxonomy_ien].to_i.positive?
    assert_equal DIVISION[:ien], report[:site_ien]
    assert_equal COMMUNITIES + SETUP::OUTSIDE_COMMUNITIES, report[:created][:communities]
    assert report[:created][:taxonomy]
    assert_equal COMMUNITIES, report[:created][:members]
    assert report[:created][:site]
    refute report[:created][:site_updated], "first run ADDs the site entry; nothing is EDIT-updated"
  end

  # -- idempotent second run -----------------------------------------------------

  def test_second_run_files_nothing_and_reports_unchanged_iens
    stubbed do
      first = setup_obj.run
      twin.calls.clear
      second = setup_obj.run

      assert_empty filer_calls, "a second run must send no DDR FILER calls"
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

  # -- partial state: only missing pieces filed ----------------------------------

  def test_partial_state_files_only_what_is_missing
    stubbed do |state|
      fm = state[:fileman]
      fm["9999999.05"]["20"] = { ".01" => "ZZROOKPARITY ALPHA", ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
                                 ".03" => fm.dig("9999999.05", UNKNOWN, ".03"), ".07" => "901", ".08" => "9999901" }
      fm["9002226"]["3"] = { ".01" => TAXONOMY_NAME, ".02" => "parity", ".05" => OPERATOR_DUZ.to_s, ".15" => "9999999.05" }
      fm["9002226.02101"]["1,3,"] = { ".01" => "ZZROOKPARITY ALPHA", ".02" => "ZZROOKPARITY ALPHA" }

      setup_obj.run
      names_filed = filer_rows.select { |r| r[:file].to_s == "9999999.05" && r[:field].to_s == ".01" }.map { |r| r[:value] }
      assert_equal [ "ZZROOKPARITY BRAVO", CHARLIE ], names_filed
      assert filer_rows.any? { |r| r[:file].to_s == "9002226.02101" && r[:value] == "ZZROOKPARITY BRAVO" }
      refute filer_rows.any? { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".01" },
        "the taxonomy already on file must not be filed again"
    end
  end

  # -- failures ------------------------------------------------------------------

  def test_a_refused_filer_raises_setup_failed_and_sends_nothing_after_it
    refusal = ->(**_) { { success: false, iens: {}, errors: [ "duplicate key" ] } }
    error = stubbed(filer: refusal) do
      assert_raises(FAILED) { setup_obj.run }
    end
    assert_match(/filer|refused|duplicate/i, error.message)
    assert_equal 1, filer_calls.size, "nothing is sent after the first refusal"
  end

  # Pre-flight refusals: each conflict below must be detected by reads before
  # any DDR FILER call — zero filer rows for the whole run.

  def test_an_existing_taxonomy_with_the_wrong_file_raises_and_files_nothing_more
    stubbed do |state|
      state[:fileman]["9002226"]["9"] = { ".01" => TAXONOMY_NAME, ".15" => "80" }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy|TAXONOMY|\.15|9999999\.05/i, error.message)
      assert_empty filer_calls, "a mismatched taxonomy .15 is refused from a read before any write"
      assert twin.calls.any? { |c| %i[list_all lister gets_entry].include?(c.api) && c.kwargs[:file].to_s == "9002226" },
        "the wrong .15 must be found by a taxonomy read"
    end
  end

  def test_an_existing_site_pointing_at_another_taxonomy_raises_and_is_not_edited
    stubbed do |state|
      fm = state[:fileman]
      fm["9002226"]["8"] = { ".01" => "OTHER TAXONOMY", ".15" => "9999999.05" }
      fm["9002226"]["9"] = { ".01" => TAXONOMY_NAME, ".15" => "9999999.05" }
      fm["90241.02"][DIVISION[:ien].to_s] = { ".01" => DIVISION[:ien].to_s, ".04" => "N", ".05" => "8" }
      COMMUNITIES.each_with_index do |name, i|
        fm["9999999.05"][(30 + i).to_s] = { ".01" => name }
      end
      fm["9002226.02101"]["1,9,"] = { ".01" => COMMUNITIES.first, ".02" => COMMUNITIES.first }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/site|taxonomy|90241/i, error.message)
      assert_empty filer_calls, "a site entry on another taxonomy is refused from a read before any write"
    end
  end

  def test_an_stctycom_index_already_held_raises_before_any_community_write
    stubbed do |state|
      fm = state[:fileman]
      fm["9999999.05"]["99"] = { ".01" => "SYNTHETIC OTHER PLACE", ".08" => "9999901" }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/9999901|stctycom|index|\.08/i, error.message)
      assert_empty filer_calls, "an .08 conflict on COMMUNITY must be found by read before any write"
      assert twin.calls.any? { |c| %i[list_all lister].include?(c.api) && c.kwargs[:file].to_s == "9999999.05" },
        "the .08 collision must be detected through COMMUNITY reads"
    end
  end

  def test_an_existing_site_without_taxonomy_or_eiss_fields_one_edit_filer_call
    stubbed do |state|
      fm = state[:fileman]
      COMMUNITIES.each_with_index do |name, i|
        code = (900 + i + 1).to_s
        fm["9999999.05"][(20 + i).to_s] = {
          ".01" => name,
          ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
          ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
          ".07" => code,
          ".08" => "9999#{code}"
        }
      end
      tax_ien = "4"
      fm["9002226"][tax_ien] = {
        ".01" => TAXONOMY_NAME, ".02" => "parity", ".05" => OPERATOR_DUZ.to_s, ".15" => "9999999.05"
      }
      COMMUNITIES.each_with_index do |name, i|
        fm["9002226.02101"]["#{i + 1},#{tax_ien},"] = { ".01" => name, ".02" => name }
      end
      fm["90241.02"][DIVISION[:ien].to_s] = { ".01" => DIVISION[:ien].to_s, ".04" => "" }

      report = setup_obj.run
      site_calls = filer_calls.select { |c| c.kwargs[:rows].any? { |r| r[:file].to_s == "90241.02" } }
      assert_equal 1, site_calls.size, "only the missing .04/.05 site values may be filed"
      call = site_calls.first
      assert_equal "EDIT", call.kwargs[:mode]
      call.kwargs[:rows].each do |row|
        assert_equal "#{DIVISION[:ien]},", row[:iens].to_s
        assert_equal "90241.02", row[:file].to_s
      end
      fields = call.kwargs[:rows].to_h { |r| [ r[:field].to_s, r[:value].to_s ] }
      assert_equal "N", fields[".04"]
      assert_equal tax_ien, fields[".05"]
      refute fields.key?(".01"), "an existing site entry must not be re-ADDed"
      refute report[:created][:site], "the site row already existed"
      assert report[:created][:site_updated], "missing .04/.05 are EDITed onto the existing site"
    end
  end

  # -- fail-closed site presence (DDR LISTER on #90241.02, not empty gets_entry) -

  def test_site_on_another_taxonomy_with_a_failed_gets_entry_refuses_before_any_write
    gets_base = {}
    broken_site_gets = lambda do |**kwargs|
      if kwargs[:file].to_s == "90241.02"
        { fields: {}, error: true, malformed: false }
      else
        gets_base.fetch(:gets).call(**kwargs)
      end
    end
    stubbed(gets_entry: broken_site_gets) do |state|
      gets_base[:gets] = ParityHarness::RpcDoubles.default_gets_entry(state[:fileman])
      fm = state[:fileman]
      fm["9002226"]["8"] = { ".01" => "OTHER TAXONOMY", ".15" => "9999999.05" }
      fm["9002226"]["9"] = { ".01" => TAXONOMY_NAME, ".15" => "9999999.05" }
      fm["90241.02"][DIVISION[:ien].to_s] = { ".01" => DIVISION[:ien].to_s, ".04" => "N", ".05" => "8" }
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

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/site|taxonomy|90241|OTHER TAXONOMY/i, error.message)
      assert_empty filer_calls
      assert_equal "8", site_entry(fm)[".05"], "the site entry on the double must stay unchanged"
      assert twin.calls.any? { |c| c.api == :list_all && c.kwargs[:file].to_s == "90241.02" },
        "site presence must be decided by DDR LISTER (list_all) on #90241.02"
    end
  end

  def test_a_failed_site_list_all_raises_with_no_filer_calls
    list_base = {}
    broken_site_list = lambda do |**kwargs|
      raise RpmsRpc::Client::RpcError, "DDR LISTER could not list #90241.02" if kwargs[:file].to_s == "90241.02"

      list_base.fetch(:list_all).call(**kwargs)
    end
    stubbed(list_all: broken_site_list) do |state|
      list_base[:list_all] = ParityHarness::RpcDoubles.default_list_all(state[:fileman])
      error = nil
      begin
        setup_obj.run
      rescue FAILED, RpmsRpc::Client::RpcError => caught
        error = caught
      end
      refute_nil error, "expected SetupFailed or RpcError when site list_all fails"
      assert_match(/site|90241|lister|list/i, error.message)
      assert_empty filer_calls
    end
  end

  # -- existing rows are validated by field value, not only by name ------------

  def test_an_existing_parity_community_with_the_wrong_county_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm["9999999.05"]["20"] = {
        ".01" => "ZZROOKPARITY ALPHA", ".02" => "WRONG", ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
        ".07" => "901", ".08" => "9999901"
      }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/ZZROOKPARITY ALPHA/i, error.message)
      assert_match(/\.02|county/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_an_existing_parity_community_with_the_wrong_stctycom_index_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm["9999999.05"]["20"] = {
        ".01" => "ZZROOKPARITY ALPHA",
        ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
        ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
        ".07" => "901",
        ".08" => "9999902"
      }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/ZZROOKPARITY ALPHA/i, error.message)
      assert_match(/\.08|index|stctycom/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_an_existing_parity_community_with_the_wrong_code_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm["9999999.05"]["20"] = {
        ".01" => "ZZROOKPARITY ALPHA",
        ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
        ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
        ".07" => "000", ".08" => "9999901"
      }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/ZZROOKPARITY ALPHA/i, error.message)
      assert_match(/\.07|code/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_an_existing_taxonomy_with_a_non_parity_member_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      COMMUNITIES.each_with_index do |name, i|
        code = (901 + i).to_s
        fm["9999999.05"][(20 + i).to_s] = {
          ".01" => name,
          ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
          ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
          ".07" => code,
          ".08" => "9999#{code}"
        }
      end
      tax_ien = "5"
      fm["9002226"][tax_ien] = { ".01" => TAXONOMY_NAME, ".02" => "parity", ".05" => OPERATOR_DUZ.to_s, ".15" => "9999999.05" }
      fm["9002226.02101"]["1,#{tax_ien},"] = { ".01" => COMMUNITIES.first, ".02" => COMMUNITIES.first }
      fm["9002226.02101"]["2,#{tax_ien},"] = { ".01" => COMMUNITIES.last, ".02" => COMMUNITIES.last }
      fm["9002226.02101"]["3,#{tax_ien},"] = { ".01" => "EXAMPLE TOWN", ".02" => "EXAMPLE TOWN" }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/EXAMPLE TOWN|member|taxonomy/i, error.message)
      assert_empty filer_calls, "a non-parity taxonomy member is refused before any write"
    end
  end

  def test_a_duplicate_parity_taxonomy_member_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      COMMUNITIES.each_with_index do |name, i|
        code = (901 + i).to_s
        fm["9999999.05"][(20 + i).to_s] = {
          ".01" => name,
          ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
          ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
          ".07" => code,
          ".08" => "9999#{code}"
        }
      end
      tax_ien = "5"
      fm["9002226"][tax_ien] = { ".01" => TAXONOMY_NAME, ".02" => "parity", ".05" => OPERATOR_DUZ.to_s, ".15" => "9999999.05" }
      fm["9002226.02101"]["1,#{tax_ien},"] = { ".01" => COMMUNITIES.first, ".02" => COMMUNITIES.first }
      fm["9002226.02101"]["2,#{tax_ien},"] = { ".01" => COMMUNITIES.first, ".02" => COMMUNITIES.first }
      fm["9002226.02101"]["3,#{tax_ien},"] = { ".01" => COMMUNITIES.last, ".02" => COMMUNITIES.last }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(COMMUNITIES.first)}|member|duplicate/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_two_community_entries_with_the_same_parity_name_raise_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm["9999999.05"]["20"] = {
        ".01" => "ZZROOKPARITY ALPHA",
        ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
        ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
        ".07" => "901", ".08" => "9999901"
      }
      fm["9999999.05"]["21"] = {
        ".01" => "ZZROOKPARITY ALPHA",
        ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
        ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
        ".07" => "902", ".08" => "9999902"
      }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/ZZROOKPARITY ALPHA|community|duplicate/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_two_taxonomy_entries_with_the_parity_name_raise_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm["9002226"]["8"] = { ".01" => TAXONOMY_NAME, ".15" => "9999999.05" }
      fm["9002226"]["9"] = { ".01" => TAXONOMY_NAME, ".15" => "9999999.05" }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy|#{Regexp.escape(TAXONOMY_NAME)}|duplicate/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_two_unknown_communities_on_the_b_index_raise_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm["9999999.05"]["99"] = {
        ".01" => "UNKNOWN",
        ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
        ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
        ".07" => "998", ".08" => "9999998"
      }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/UNKNOWN|community|duplicate/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_an_existing_taxonomy_member_whose_high_value_differs_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      COMMUNITIES.each_with_index do |name, i|
        code = (901 + i).to_s
        fm["9999999.05"][(20 + i).to_s] = {
          ".01" => name,
          ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
          ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
          ".07" => code,
          ".08" => "9999#{code}"
        }
      end
      tax_ien = "5"
      fm["9002226"][tax_ien] = { ".01" => TAXONOMY_NAME, ".15" => "9999999.05" }
      fm["9002226.02101"]["1,#{tax_ien},"] = { ".01" => COMMUNITIES.first, ".02" => "NOT THE NAME" }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/member|ZZROOKPARITY ALPHA|\.02/i, error.message)
      assert_empty filer_calls
    end
  end

  # -- read-back must show every field that was filed ---------------------------

  def test_a_community_filer_that_files_only_the_name_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      filer_without_rows(holder.fetch(:state)) { |r| r[:file].to_s == "9999999.05" && r[:field].to_s != ".01" }.call(**kwargs)
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/community|ZZROOKPARITY/i, error.message)
      refute_match(/read back on the B index/i, error.message)
    end
  end

  def test_a_taxonomy_filer_that_omits_the_file_pointer_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      filer_without_rows(holder.fetch(:state)) { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".15" }.call(**kwargs)
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy|\.15|9999999\.05/i, error.message)
    end
  end

  def test_a_taxonomy_filer_that_omits_the_brief_description_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      filer_without_rows(holder.fetch(:state)) { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".02" }.call(**kwargs)
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy|\.02|description/i, error.message)
    end
  end

  def test_a_taxonomy_filer_that_omits_the_creator_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      filer_without_rows(holder.fetch(:state)) { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".05" }.call(**kwargs)
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy|\.05|creator/i, error.message)
    end
  end

  def test_a_taxonomy_filer_that_omits_the_date_created_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      filer_without_rows(holder.fetch(:state)) { |r| r[:file].to_s == "9002226" && r[:field].to_s == ".09" }.call(**kwargs)
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy|\.09|date/i, error.message)
    end
  end

  def test_a_community_filer_that_files_a_wrong_name_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      base = ParityHarness::RpcDoubles.default_filer(holder.fetch(:state))
      rows = kwargs.fetch(:rows).map do |row|
        next row unless row[:file].to_s == "9999999.05" && row[:field].to_s == ".01"

        row.merge(value: "#{row[:value]}X")
      end
      base.call(**kwargs.merge(rows: rows))
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/community|\.01|ZZROOKPARITY/i, error.message)
      refute_match(/read back on the B index/i, error.message)
    end
  end

  def test_a_site_filer_that_omits_the_web_inclusion_field_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      filer_without_rows(holder.fetch(:state)) { |r| r[:file].to_s == "90241.02" && r[:field].to_s == ".04" }.call(**kwargs)
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/site|web inclusion|\.04/i, error.message)
    end
  end

  def test_a_filer_that_answers_nil_raises_setup_failed_mentioning_no_reply
    nil_filer = ->(**_) { nil }
    error = stubbed(filer: nil_filer) { assert_raises(FAILED) { setup_obj.run } }
    assert_match(/no reply/i, error.message)
    assert_equal 1, filer_calls.size
  end

  # -- DINUM site ADD must not clobber an existing entry ------------------------

  def test_adding_a_site_entry_onto_an_existing_division_ien_is_refused
    list_base = {}
    stale_site_list = lambda do |**kwargs|
      return [] if kwargs[:file].to_s == "90241.02"

      list_base.fetch(:list_all).call(**kwargs)
    end
    stubbed(list_all: stale_site_list) do |state|
      list_base[:list_all] = ParityHarness::RpcDoubles.default_list_all(state[:fileman])
      fm = state[:fileman]
      COMMUNITIES.each_with_index do |name, i|
        code = (901 + i).to_s
        fm["9999999.05"][(20 + i).to_s] = {
          ".01" => name,
          ".02" => fm.dig("9999999.05", UNKNOWN, ".02"),
          ".03" => fm.dig("9999999.05", UNKNOWN, ".03"),
          ".07" => code,
          ".08" => "9999#{code}"
        }
      end
      tax_ien = "6"
      fm["9002226"][tax_ien] = {
        ".01" => TAXONOMY_NAME, ".02" => "parity", ".05" => OPERATOR_DUZ.to_s,
        ".09" => fm_date.to_s, ".15" => "9999999.05"
      }
      COMMUNITIES.each_with_index do |name, i|
        fm["9002226.02101"]["#{i + 1},#{tax_ien},"] = { ".01" => name, ".02" => name }
      end
      fm["90241.02"][DIVISION[:ien].to_s] = { ".01" => DIVISION[:ien].to_s, ".04" => "Y", ".05" => "8" }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/site|filer|refused|existing|ADD/i, error.message)
      site_calls = filer_calls.select { |c| c.kwargs[:rows].any? { |r| r[:file].to_s == "90241.02" } }
      assert_equal 1, site_calls.size, "a stale site list must still reach one DINUM site ADD"
      assert_equal "ADD", site_calls.first.kwargs[:mode]
      assert_equal "Y", site_entry(fm)[".04"], "a refused DINUM ADD must leave the existing site row intact"
      assert_equal "8", site_entry(fm)[".05"]
    end
  end

  def test_first_run_files_charlie_as_a_community_not_a_taxonomy_member
    stubbed { setup_obj.run }

    charlie_call = filer_calls.find do |call|
      call.kwargs[:rows].any? do |row|
        row[:file].to_s == "9999999.05" && row[:field].to_s == ".01" && row[:value].to_s == CHARLIE
      end
    end
    refute_nil charlie_call, "expected an ADD filer call for #{CHARLIE}"
    charlie_rows = charlie_call.kwargs[:rows].select { |row| row[:file].to_s == "9999999.05" }
    assert_equal 5, charlie_rows.size, "CHARLIE files the five community fields"
    code_row = charlie_rows.find { |r| r[:field].to_s == ".07" }
    refute_nil code_row
    assert_equal "903", code_row[:value].to_s
    stcty_row = charlie_rows.find { |r| r[:field].to_s == ".08" }
    refute_nil stcty_row
    assert_equal "9999903", stcty_row[:value].to_s

    member_names = filer_rows.select { |r| r[:file].to_s == "9002226.02101" && r[:field].to_s == ".01" }
      .map { |r| r[:value].to_s }
    assert_equal COMMUNITIES.sort, member_names.sort, "taxonomy members stay ALPHA and BRAVO only"
    refute_includes member_names, CHARLIE
  end

  def test_charlie_already_a_gpra_taxonomy_member_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      tax_ien = "7"
      fm["9002226"][tax_ien] = { ".01" => TAXONOMY_NAME, ".15" => "9999999.05" }
      fm["9002226.02101"]["1,#{tax_ien},"] = { ".01" => COMMUNITIES.first, ".02" => COMMUNITIES.first }
      fm["9002226.02101"]["2,#{tax_ien},"] = { ".01" => COMMUNITIES.last, ".02" => COMMUNITIES.last }
      fm["9002226.02101"]["3,#{tax_ien},"] = { ".01" => CHARLIE, ".02" => CHARLIE }

      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(CHARLIE)}|member|taxonomy/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_second_run_with_charlie_on_file_files_nothing
    stubbed do
      first = setup_obj.run
      assert_includes first[:created][:communities], CHARLIE, "first run must file CHARLIE"
      twin.calls.clear
      second = setup_obj.run
      assert_empty filer_calls
      assert_empty second[:created][:communities]
    end
  end
end
