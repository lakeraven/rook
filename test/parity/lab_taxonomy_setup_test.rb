# frozen_string_literal: true

require "test_helper"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/lab_taxonomy_setup"

# ParityHarness::LabTaxonomySetup (rook#189) files the parity A1c laboratory
# test and a member of the site's DM AUDIT HGB A1C TAX taxonomy on the twin
# through DDR FILER only, as the operator persona.
class LabTaxonomySetupTest < Minitest::Test
  include ParityHarness::RpcDoubles

  SUPPORT_DIR = File.expand_path("../../features/parity/support", __dir__)
  SETUP = ParityHarness::LabTaxonomySetup
  FAILED = SETUP::SetupFailed
  TEST_NAME = SETUP::TEST_NAME
  PRINT_NAME = SETUP::PRINT_NAME
  TAXONOMY_NAME = SETUP::TAXONOMY_NAME
  LOINC = SETUP::LOINC
  M_SIGNS = [ /yottadb/i, /\^DIE\b/, /\^DIC\b/, /\^DIQ\b/, /\^XLFDT/, /\^BGPXDU/, /IO\.popen/, /\bHALT\b/, /ydb_gbldir/ ].freeze
  LAB_FILE = "60"
  TAXONOMY_FILE = "9002228"
  MEMBER_FILE = "9002228.02101"
  LOINC_FILE = "95.3"

  def twin = (@twin ||= FakeTwin.new)
  def setup_obj = (@setup_obj ||= SETUP.new(twin))
  def stubbed(answers = {}, &) = ParityHarness::RpcDoubles.with_rpc_stubs(twin, answers, &)

  def filer_calls = twin.calls_to(:filer)

  def filer_rows
    filer_calls.flat_map { |c| c.kwargs.fetch(:rows) }
  end

  def filer_without_rows(state, &drop)
    base = ParityHarness::RpcDoubles.default_filer(state)
    lambda do |**kwargs|
      rows = kwargs.fetch(:rows).reject { |row| drop.call(row) }
      base.call(**kwargs.merge(rows: rows))
    end
  end

  def stock_taxonomy_member_key = "1,#{LAB_TAXONOMY_IEN},"

  def harness_taxonomy_members(fm, test_ien)
    parent = ",#{LAB_TAXONOMY_IEN},"
    fm[MEMBER_FILE].select do |k, v|
      k.end_with?(parent) && v[".01"].to_s == test_ien.to_s
    end
  end

  def harness_test_field_bundle(loinc_ien = LOINC_4548_IEN)
    {
      ".01" => TEST_NAME, "3" => "I", "17" => ROUTINE_URGENCY_IEN, "4" => "CH",
      "51" => PRINT_NAME, "999999902" => loinc_ien
    }
  end

  # -- constants ----------------------------------------------------------------

  def test_parity_lab_constants
    assert_equal "ZZROOKPARITY HGB A1C", TEST_NAME
    assert_equal "ZZROOKPARITY A1C", PRINT_NAME
    assert_operator PRINT_NAME.length, :<=, 16
    assert_equal "DM AUDIT HGB A1C TAX", TAXONOMY_NAME
    assert_equal "4548-4", LOINC
  end

  def test_lab_taxonomy_setup_carries_no_direct_mode_m
    path = File.join(SUPPORT_DIR, "lab_taxonomy_setup.rb")
    assert_path_exists path
    source = File.read(path).gsub(/^\s*#.*$/, "")
    M_SIGNS.each do |sign|
      refute_match sign, source, "lab_taxonomy_setup.rb carries direct-mode M (#{sign.source})"
    end
  end

  # -- first run ----------------------------------------------------------------

  def test_first_run_files_the_laboratory_test_and_one_taxonomy_member_as_the_operator
    report = stubbed { @report = setup_obj.run }

    tax_lookup = twin.calls.find do |c|
      %i[list_all lister].include?(c.api) && c.kwargs[:file].to_s == TAXONOMY_FILE &&
        c.kwargs[:xref].to_s == "B" && c.kwargs[:part].to_s == TAXONOMY_NAME
    end
    refute_nil tax_lookup, "exact-name LAB TAXONOMY B lookup"
    loinc_lookup = twin.calls.find do |c|
      %i[list_all lister gets_entry].include?(c.api) && c.kwargs[:file].to_s == LOINC_FILE
    end
    refute_nil loinc_lookup, "LOINC file 95.3 must be read before any write"
    first_filer_at = twin.calls.index { |c| c.api == :filer }
    refute_nil first_filer_at
    assert_operator first_filer_at, :>, twin.calls.index(tax_lookup)
    assert_operator first_filer_at, :>, twin.calls.index(loinc_lookup)
    assert twin.calls.all? { |c| c.api == :filer || c.persona == :operator }
    assert filer_calls.all? { |c| c.persona == :operator }

    rows = filer_rows
    test_row = rows.find { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == ".01" }
    refute_nil test_row
    assert_equal TEST_NAME, test_row[:value]
    assert_equal LOINC_4548_IEN,
                 rows.find { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == "999999902" }[:value]
    assert_equal "I", rows.find { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == "3" }[:value]
    assert_equal ROUTINE_URGENCY_IEN, rows.find { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == "17" }[:value]
    assert_equal "CH", rows.find { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == "4" }[:value]
    assert_equal PRINT_NAME, rows.find { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == "51" }[:value]

    member = rows.select { |r| r[:file].to_s == MEMBER_FILE }
    assert_equal 1, member.size, "exactly one taxonomy member row"
    assert_equal ".01", member.first[:field].to_s
    assert_equal report[:test_ien].to_s, member.first[:value]

    assert_kind_of Hash, report
    assert report[:test_ien].to_i.positive?
    assert_equal LAB_TAXONOMY_IEN.to_i, report[:taxonomy_ien].to_i
    assert report[:created][:test]
    assert report[:created][:member]
  end

  def test_first_run_with_stock_taxonomy_member_files_harness_member_and_leaves_stock_untouched
    stubbed do |state|
      fm = state[:fileman]
      stock = fm[MEMBER_FILE][stock_taxonomy_member_key]
      refute_nil stock, "double must preload a stock taxonomy member"
      assert_equal STOCK_TAXONOMY_MEMBER_TEST_IEN, stock[".01"].to_s

      report = setup_obj.run

      assert report[:created][:member]
      member_rows = filer_rows.select { |r| r[:file].to_s == MEMBER_FILE }
      assert_equal 1, member_rows.size
      assert_equal report[:test_ien].to_s, member_rows.first[:value]
      assert_equal STOCK_TAXONOMY_MEMBER_TEST_IEN, fm[MEMBER_FILE][stock_taxonomy_member_key][".01"].to_s
      assert_equal 1, harness_taxonomy_members(fm, report[:test_ien]).size
    end
  end

  # -- idempotent second run ----------------------------------------------------

  def test_second_run_files_nothing_and_reports_unchanged_test_ien
    stubbed do
      first = setup_obj.run
      twin.calls.clear
      second = setup_obj.run

      assert_empty filer_calls
      refute second[:created][:test]
      refute second[:created][:member]
      assert_equal first[:test_ien], second[:test_ien]
      assert_equal first[:taxonomy_ien], second[:taxonomy_ien]
    end
  end

  def test_second_run_with_stock_taxonomy_member_files_nothing
    stubbed do |state|
      fm = state[:fileman]
      first = setup_obj.run
      assert_equal STOCK_TAXONOMY_MEMBER_TEST_IEN, fm[MEMBER_FILE][stock_taxonomy_member_key][".01"].to_s
      twin.calls.clear
      second = setup_obj.run

      assert_empty filer_calls
      refute second[:created][:test]
      refute second[:created][:member]
      assert_equal first[:test_ien], second[:test_ien]
    end
  end

  # -- failures -----------------------------------------------------------------

  def test_a_missing_site_lab_taxonomy_raises_setup_failed_and_files_nothing
    stubbed do |state|
      state[:fileman][TAXONOMY_FILE].delete(LAB_TAXONOMY_IEN)
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy|DM AUDIT HGB A1C TAX/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_a_missing_loinc_for_4548_4_raises_before_any_write
    stubbed do |state|
      state[:fileman][LOINC_FILE].delete(LOINC_4548_IEN)
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/loinc|4548|95\.3/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_an_existing_harness_test_with_the_wrong_ihs_loinc_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm[LAB_FILE]["50"] = {
        ".01" => TEST_NAME, "3" => "I", "17" => ROUTINE_URGENCY_IEN, "4" => "CH",
        "51" => PRINT_NAME, "999999902" => "8002"
      }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(TEST_NAME)}|loinc|999999902/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_an_existing_laboratory_test_with_the_harness_print_name_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm[LAB_FILE]["99"] = {
        ".01" => "OTHER SYNTHETIC A1C", "3" => "I", "17" => ROUTINE_URGENCY_IEN, "4" => "CH",
        "51" => PRINT_NAME, "999999902" => "8001"
      }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(PRINT_NAME)}|print/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_two_laboratory_tests_with_the_harness_name_raise_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm[LAB_FILE]["50"] = harness_test_field_bundle.merge("51" => "ZZROOKPARITY A1C ALT")
      fm[LAB_FILE]["51"] = harness_test_field_bundle
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/duplicate/i, error.message)
      assert_match(/#{Regexp.escape(TEST_NAME)}/, error.message)
      assert_empty filer_calls
    end
  end

  def test_two_lab_taxonomy_entries_with_the_harness_name_raise_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm[TAXONOMY_FILE]["8"] = { ".01" => TAXONOMY_NAME }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/duplicate/i, error.message)
      assert_match(/#{Regexp.escape(TAXONOMY_NAME)}/, error.message)
      assert_empty filer_calls
    end
  end

  def test_a_refused_filer_raises_setup_failed
    refusal = ->(**_) { { success: false, iens: {}, errors: [ "duplicate key" ] } }
    error = stubbed(filer: refusal) { assert_raises(FAILED) { setup_obj.run } }
    assert_match(/filer|refused|duplicate/i, error.message)
    assert_equal 1, filer_calls.size
  end

  def test_a_laboratory_test_filer_that_omits_the_ihs_loinc_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      filer_without_rows(holder.fetch(:state)) { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == "999999902" }.call(**kwargs)
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(TEST_NAME)}|loinc|999999902/i, error.message)
    end
  end

  def test_a_member_filer_that_omits_the_taxonomy_member_row_raises_on_read_back
    holder = {}
    filer = lambda do |**kwargs|
      filer_without_rows(holder.fetch(:state)) { |r| r[:file].to_s == MEMBER_FILE }.call(**kwargs)
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy member|#{Regexp.escape(TEST_NAME)}|member/i, error.message)
    end
  end

  def test_two_taxonomy_members_pointing_at_the_harness_test_raise_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      test_ien = "50"
      fm[LAB_FILE][test_ien] = {
        ".01" => TEST_NAME, "3" => "I", "17" => ROUTINE_URGENCY_IEN, "4" => "CH",
        "51" => PRINT_NAME, "999999902" => LOINC_4548_IEN
      }
      parent = ",#{LAB_TAXONOMY_IEN},"
      fm[MEMBER_FILE]["1#{parent}"] = { ".01" => test_ien }
      fm[MEMBER_FILE]["2#{parent}"] = { ".01" => test_ien }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(TEST_NAME)}|duplicate|member/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_when_the_4548_test_is_on_file_the_other_tests_and_the_member_are_filed
    stubbed do |state|
      fm = state[:fileman]
      test_ien = "50"
      fm[LAB_FILE][test_ien] = harness_test_field_bundle
      refute_nil fm[MEMBER_FILE][stock_taxonomy_member_key], "stock taxonomy member must remain on file"
      report = setup_obj.run

      lab_names = filer_rows.select { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == ".01" }.map { |r| r[:value].to_s }
      assert_equal [ "ZZROOKPARITY HGB A1C 17856", "ZZROOKPARITY HGB A1C MMOL" ], lab_names
      member_rows = filer_rows.select { |r| r[:file].to_s == MEMBER_FILE }
      assert_equal 1, member_rows.size
      assert_equal test_ien, member_rows.first[:value].to_s
      refute report[:created][:test]
      assert report[:created][:member]
      assert_equal test_ien.to_i, report[:test_ien]
      assert_equal STOCK_TAXONOMY_MEMBER_TEST_IEN, fm[MEMBER_FILE][stock_taxonomy_member_key][".01"].to_s
    end
  end

  def test_prefix_trap_entries_do_not_disturb_exact_lab_taxonomy_lookups
    stubbed do |state|
      fm = state[:fileman]
      refute fm[LOINC_FILE].key?("4548").nil?
      refute fm[LOINC_FILE].key?("45481").nil?, "95.3 prefix trap for LOINC 4548"
      refute fm[LAB_FILE].values.none? { |r| r[".01"] == "ZZROOKPARITY HGB A1C EXTRA" }
      refute fm[TAXONOMY_FILE].values.none? { |r| r[".01"] == "DM AUDIT HGB A1C TAX OLD" }
      twin.calls.clear
      report = setup_obj.run
      assert report[:test_ien].to_i.positive?
      assert_equal LAB_TAXONOMY_IEN.to_i, report[:taxonomy_ien].to_i
    end
  end

  def test_member_read_back_with_wrong_lab_test_pointer_raises_setup_failed_naming_the_member
    holder = {}
    filer = lambda do |**kwargs|
      base = ParityHarness::RpcDoubles.default_filer(holder.fetch(:state))
      rows = kwargs.fetch(:rows).map do |row|
        if row[:file].to_s == MEMBER_FILE && row[:field].to_s == ".01"
          row.merge(value: "10")
        else
          row
        end
      end
      base.call(**kwargs.merge(rows: rows))
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/taxonomy member|#{Regexp.escape(TEST_NAME)}|member/i, error.message)
    end
  end

  def test_laboratory_test_read_back_with_error_true_raises_setup_failed
    holder = {}
    gets_entry = lambda do |file:, **kwargs|
      if file.to_s == LAB_FILE
        { fields: {}, error: true, malformed: false }
      else
        ParityHarness::RpcDoubles.default_gets_entry(holder.fetch(:state).fetch(:fileman), holder[:state])
          .call(file: file, **kwargs)
      end
    end
    stubbed(gets_entry: gets_entry) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(TEST_NAME)}|laboratory/i, error.message)
    end
  end

  def test_laboratory_test_filer_success_with_no_resolved_ien_raises_setup_failed
    holder = {}
    filer = lambda do |**kwargs|
      base = ParityHarness::RpcDoubles.default_filer(holder.fetch(:state))
      if kwargs.fetch(:rows).any? { |r| r[:file].to_s == LAB_FILE }
        base.call(**kwargs).merge(success: true, iens: {})
      else
        base.call(**kwargs)
      end
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(TEST_NAME)}|laboratory/i, error.message)
    end
  end

  def test_member_filer_success_with_no_resolved_ien_still_reads_back_the_member
    holder = {}
    filer = lambda do |**kwargs|
      base = ParityHarness::RpcDoubles.default_filer(holder.fetch(:state))
      if kwargs.fetch(:rows).any? { |r| r[:file].to_s == MEMBER_FILE }
        base.call(**kwargs).merge(success: true, iens: {})
      else
        base.call(**kwargs)
      end
    end
    stubbed(filer: filer) do |state|
      holder[:state] = state
      fm = state[:fileman]
      test_ien = "50"
      fm[LAB_FILE][test_ien] = harness_test_field_bundle
      refute_nil fm[MEMBER_FILE][stock_taxonomy_member_key]
      report = setup_obj.run
      assert report[:created][:member]
      members = harness_taxonomy_members(fm, test_ien)
      assert_equal 1, members.size
      stock_key = stock_taxonomy_member_key
      refute members.key?(stock_key), "member lister fallback must resolve the harness member, not the stock one"
    end
  end

  # -- multi-LOINC table (rook#215 slice 2) -------------------------------------

  EXPECTED_LOINC_TESTS = {
    "4548-4" => {
      test_name: "ZZROOKPARITY HGB A1C",
      print_name: "ZZROOKPARITY A1C",
      loinc_ien: LOINC_4548_IEN,
      taxonomy_member: true
    },
    "17856-6" => {
      test_name: "ZZROOKPARITY HGB A1C 17856",
      print_name: "ZZROOK A1C 17856",
      loinc_ien: LOINC_17856_IEN,
      taxonomy_member: false
    },
    "59261-8" => {
      test_name: "ZZROOKPARITY HGB A1C MMOL",
      print_name: "ZZROOK A1C MMOL",
      loinc_ien: LOINC_59261_IEN,
      taxonomy_member: false
    }
  }.freeze

  def loinc_tests_table
    assert SETUP.const_defined?(:TESTS), "LabTaxonomySetup must define TESTS keyed by LOINC"
    SETUP.const_get(:TESTS)
  end

  def test_loinc_tests_table_pins_three_harness_laboratory_tests
    table = loinc_tests_table
    assert table.frozen?
    assert_equal EXPECTED_LOINC_TESTS.keys.sort, table.keys.map(&:to_s).sort
    EXPECTED_LOINC_TESTS.each do |loinc, expected|
      row = table.fetch(loinc)
      assert_equal expected.fetch(:test_name), row.fetch(:test_name)
      assert_equal expected.fetch(:print_name), row.fetch(:print_name)
      assert_operator row.fetch(:print_name).length, :<=, 16
      assert_equal expected.fetch(:loinc_ien), row.fetch(:loinc_ien)
      assert_equal expected.fetch(:taxonomy_member), row.fetch(:taxonomy_member)
    end
  end

  def test_first_run_files_each_loinc_test_and_only_4548_4_is_a_taxonomy_member
    report = stubbed { @report = setup_obj.run }

    test_rows = filer_rows.select { |r| r[:file].to_s == LAB_FILE && r[:field].to_s == ".01" }
    assert_equal EXPECTED_LOINC_TESTS.size, test_rows.map { |r| r[:value].to_s }.uniq.size
    EXPECTED_LOINC_TESTS.each_value do |expected|
      assert test_rows.any? { |r| r[:value].to_s == expected.fetch(:test_name) },
             "expected a laboratory test named #{expected.fetch(:test_name)}"
    end

    member_rows = filer_rows.select { |r| r[:file].to_s == MEMBER_FILE && r[:field].to_s == ".01" }
    assert_equal 1, member_rows.size, "exactly one DM AUDIT HGB A1C TAX member"
    assert_equal report[:test_ien].to_s, member_rows.first[:value].to_s
  end

  def test_missing_loinc_17856_in_file_95_3_raises_before_any_write
    stubbed do |state|
      state[:fileman][LOINC_FILE].delete(LOINC_17856_IEN)
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/17856|loinc|95\.3/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_loinc_17856_b_index_at_wrong_ien_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      row = fm[LOINC_FILE].delete(LOINC_17856_IEN)
      fm[LOINC_FILE]["917856"] = row
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/17856-6|LOINC 17856/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_missing_loinc_59261_in_file_95_3_raises_before_any_write
    stubbed do |state|
      state[:fileman][LOINC_FILE].delete(LOINC_59261_IEN)
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/59261|loinc|95\.3/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_a_non_member_harness_test_on_dm_audit_hgb_a1c_tax_raises_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      test_name = EXPECTED_LOINC_TESTS.fetch("17856-6").fetch(:test_name)
      test_ien = "52"
      fm[LAB_FILE][test_ien] = harness_test_field_bundle(LOINC_17856_IEN).merge(".01" => test_name, "51" => "ZZROOK A1C 17856")
      parent = ",#{LAB_TAXONOMY_IEN},"
      fm[MEMBER_FILE]["9#{parent}"] = { ".01" => test_ien }
      error = assert_raises(FAILED) { setup_obj.run }
      assert_match(/#{Regexp.escape(test_name)}|taxonomy|member|DM AUDIT HGB A1C TAX/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_second_run_with_three_loinc_tests_files_nothing
    stubbed do
      setup_obj.run
      twin.calls.clear
      second = setup_obj.run
      assert_empty filer_calls
      refute second[:created][:test]
      refute second[:created][:member]
    end
  end
end
