# frozen_string_literal: true

require "test_helper"
require "time"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/fileman_seeder"
require_relative "../../features/parity/support/lab_taxonomy_setup"

# FilemanSeeder#seed_lab (rook#189) files a V LAB result on a visit through
# DDR FILER as the provider persona, after lab taxonomy setup has placed the
# parity A1c test on the twin.
class FilemanSeederLabTest < Minitest::Test
  include ParityHarness::RpcDoubles

  SEEDER = ParityHarness::FilemanSeeder
  REJECTED = SEEDER::SeedRejected
  SETUP = ParityHarness::LabTaxonomySetup
  TEST_NAME = SETUP::TEST_NAME
  LOINC = SETUP::LOINC
  LOINC_17856 = "17856-6"
  LOINC_59261 = "59261-8"
  V_LAB_FILE = "9000010.09"

  RESULTED = Time.new(2025, 5, 1, 9, 0, 0)
  FM_RESULTED = "3250501.09"
  SEED_VALUE = "10"

  def twin = (@twin ||= FakeTwin.new)
  def seeder = (@seeder ||= SEEDER.new(twin))
  def stubbed(answers = {}, &) = ParityHarness::RpcDoubles.with_rpc_stubs(twin, answers, &)

  def filer_calls = twin.calls_to(:filer)
  def filer_rows = filer_calls.flat_map { |c| c.kwargs.fetch(:rows) }

  def with_lab_patient_and_visit
    stubbed do |state|
      report = SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LAB1", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      yield state, dfn, visit, report
    end
  end

  def test_seed_lab_files_one_v_lab_add_as_the_provider_with_the_expected_fields
    with_lab_patient_and_visit do |_state, dfn, visit, report|
      twin.calls.clear
      ien = seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)

      assert ien.to_i.positive?
      assert_equal 1, filer_calls.size
      assert_equal :provider, filer_calls.first.persona
      rows = filer_rows
      by_field = rows.to_h { |r| [ r[:field].to_s, r[:value].to_s ] }
      assert_equal report[:test_ien].to_s, by_field[".01"]
      assert_equal dfn.to_s, by_field[".02"]
      assert_equal visit.to_s, by_field[".03"]
      assert_equal SEED_VALUE, by_field[".04"]
      assert_equal FM_RESULTED, by_field["1201"]
      assert_equal LOINC_4548_IEN, by_field["1113"]
      assert rows.all? { |r| r[:file].to_s == V_LAB_FILE }
    end
  end

  def test_seed_lab_reads_back_the_entry_and_returns_its_ien
    with_lab_patient_and_visit do |_state, dfn, visit, _report|
      twin.calls.clear
      ien = seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      gets = twin.calls_to(:gets_entry).select { |c| c.kwargs[:file].to_s == V_LAB_FILE }
      refute_empty gets
      assert gets.any? { |c| c.kwargs[:iens].to_s.start_with?("#{ien},") }
    end
  end

  def test_a_read_back_whose_result_differs_raises_seed_rejected_naming_the_lab
    with_lab_patient_and_visit do |state, dfn, visit, _report|
      ParityHarness::RpcDoubles.spoof_vlab_results!(state, "9")
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
    end
  end

  def test_a_read_back_whose_collection_date_and_time_differs_raises_seed_rejected_naming_the_lab
    with_lab_patient_and_visit do |state, dfn, visit, _report|
      ParityHarness::RpcDoubles.spoof_vlab_collected!(state, "3250501.10")
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
    end
  end

  def test_a_visit_not_seeded_by_this_seeder_raises_and_sends_nothing
    stubbed do |_state|
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LAB2", sex: "F", dob: Date.new(1975, 7, 1))
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: 4242, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/visit|4242/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_a_visit_for_another_patient_raises_and_sends_nothing
    stubbed do |_state|
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LAB3", sex: "F", dob: Date.new(1975, 7, 1))
      other = seeder.seed_patient(id: "LAB4", sex: "M", dob: Date.new(1970, 1, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: other, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/visit|patient/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_an_unknown_loinc_raises_before_any_write
    with_lab_patient_and_visit do |_state, dfn, visit, _report|
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: "2345-7", value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/2345-7|loinc/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_loinc_17856_b_index_at_wrong_ien_raises_before_any_v_lab_filer_call
    with_lab_patient_and_visit do |state, dfn, visit, _report|
      row = state[:fileman]["95.3"].delete(LOINC_17856_IEN)
      state[:fileman]["95.3"]["917856"] = row
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC_17856, value: "7.2", resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(LOINC_17856)}/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_a_missing_loinc_row_after_setup_raises_before_any_v_lab_filer_call
    stubbed do |state|
      SETUP.new(twin).run
      state[:fileman]["95.3"].delete(LOINC_4548_IEN)
      dfn = seeder.seed_patient(id: "LAB5B", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(LOINC)}|loinc/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_a_missing_harness_laboratory_test_raises_before_any_write
    stubbed do |_state|
      dfn = seeder.seed_patient(id: "LAB5", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|laboratory|setup/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_resulted_on_a_different_calendar_day_than_the_visit_raises_and_sends_nothing
    stubbed do |_state|
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LAB7", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2024, 12, 20), clinic: "01")
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(
          visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE,
          resulted: Time.new(2025, 5, 1, 9, 0, 0)
        )
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
      assert_match(/2024-12-20|3241220/i, error.message)
      assert_match(/2025-05-01|3250501/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_resulted_on_the_visit_calendar_day_late_in_the_evening_is_accepted
    stubbed do |_state|
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LAB8", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      twin.calls.clear
      ien = seeder.seed_lab(
        visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE,
        resulted: Time.new(2025, 5, 1, 23, 30, 0)
      )
      assert ien.to_i.positive?
      assert_equal 1, filer_calls.size
    end
  end

  def test_two_harness_laboratory_tests_raise_before_any_write
    stubbed do |state|
      fm = state[:fileman]
      fm["60"]["50"] = { ".01" => TEST_NAME, "999999902" => LOINC_4548_IEN }
      fm["60"]["51"] = { ".01" => TEST_NAME, "999999902" => LOINC_4548_IEN }
      dfn = seeder.seed_patient(id: "LAB9", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|duplicate/i, error.message)
      assert_empty filer_calls
    end
  end

  %w[.01 .02 .03 1113].each do |field|
    define_method("test_read_back_mismatch_on_v_lab_field_#{field.tr('.', 'd')}_raises_seed_rejected_naming_the_lab_and_field") do
      stored = case field
      when ".01" then "99"
      when ".02" then "88"
      when ".03" then "77"
      when "1113" then "8002"
      end
      with_lab_patient_and_visit do |state, dfn, visit, _report|
        ParityHarness::RpcDoubles.spoof_vlab_field!(state, field, stored)
        twin.calls.clear
        error = assert_raises(REJECTED) do
          seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
        end
        assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
        assert_match(/field #{Regexp.escape(field)}/i, error.message)
      end
    end
  end

  def test_fileman_time_on_1201_for_ten_oclock
    assert_1201_sent(Time.new(2025, 5, 1, 10, 0, 0), "3250501.1")
  end

  def test_fileman_time_on_1201_for_nine_five_thirty
    assert_1201_sent(Time.new(2025, 5, 1, 9, 5, 30), "3250501.09053")
  end

  def test_fileman_time_on_1201_at_midnight_is_date_alone
    assert_1201_sent(Time.new(2025, 5, 1, 0, 0, 0), "3250501")
  end

  def assert_1201_sent(resulted, expected_1201)
    stubbed do |_state|
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LABT", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      twin.calls.clear
      seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: resulted)
      collected = filer_rows.find { |r| r[:field].to_s == "1201" }
      refute_nil collected
      assert_equal expected_1201, collected[:value].to_s
    end
  end

  [
    [ "", "empty" ],
    [ "   \t  ", "whitespace_only" ],
    [ "  10", "leading_whitespace_in_value" ],
    [ "10  ", "trailing_whitespace_in_value" ],
    [ "^", "caret_only" ],
    [ "9^1", "caret_in_value" ]
  ].each do |value, label|
    define_method("test_seed_lab_with_#{label}_value_raises_seed_rejected_before_any_filer_call") do
      with_lab_patient_and_visit do |_state, dfn, visit, _report|
        twin.calls.clear
        error = assert_raises(REJECTED) do
          seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: value, resulted: RESULTED)
        end
        assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
        assert_empty filer_calls
        assert_empty twin.calls, "value guard must run before any RPC"
      end
    end
  end

  def test_seed_lab_with_date_resulted_raises_seed_rejected_before_any_rpc
    with_lab_patient_and_visit do |_state, dfn, visit, _report|
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: Date.new(2025, 5, 1))
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_seed_lab_with_string_resulted_raises_seed_rejected_before_any_rpc
    with_lab_patient_and_visit do |_state, dfn, visit, _report|
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(
          visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: "2025-05-01T09:00:00Z"
        )
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_seed_lab_with_nil_value_raises_when_v_lab_read_back_omits_results_field_key
    with_lab_patient_and_visit do |state, dfn, visit, _report|
      ParityHarness::RpcDoubles.spoof_vlab_missing_gets_field!(state, ".04")
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: nil, resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
    end
  end

  def test_v_lab_read_back_with_empty_results_field_raises_seed_rejected_naming_the_lab_and_field
    with_lab_patient_and_visit do |state, dfn, visit, _report|
      ParityHarness::RpcDoubles.spoof_vlab_gets!(state, ".04", "")
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
      assert_match(/field #{Regexp.escape('.04')}/i, error.message)
    end
  end

  def test_v_lab_read_back_with_nil_reply_raises_seed_rejected_naming_the_lab
    holder = {}
    gets_entry = lambda do |file:, **kwargs|
      if file.to_s == V_LAB_FILE
        nil
      else
        ParityHarness::RpcDoubles.default_gets_entry(holder.fetch(:state).fetch(:fileman), holder[:state])
          .call(file: file, **kwargs)
      end
    end
    error = stubbed(gets_entry: gets_entry) do |state|
      holder[:state] = state
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LABR", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
    end
    assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
  end

  def test_v_lab_read_back_with_error_true_raises_seed_rejected_naming_the_lab
    holder = {}
    gets_entry = lambda do |file:, **kwargs|
      if file.to_s == V_LAB_FILE
        { fields: {}, error: true, malformed: false }
      else
        ParityHarness::RpcDoubles.default_gets_entry(holder.fetch(:state).fetch(:fileman), holder[:state])
          .call(file: file, **kwargs)
      end
    end
    error = stubbed(gets_entry: gets_entry) do |state|
      holder[:state] = state
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LABE", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
    end
    assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
  end

  def test_v_lab_filer_success_with_no_resolved_ien_raises_seed_rejected_naming_the_lab
    holder = {}
    filer = lambda do |**kwargs|
      base = ParityHarness::RpcDoubles.default_filer(holder.fetch(:state))
      if kwargs.fetch(:rows).any? { |r| r[:file].to_s == V_LAB_FILE }
        base.call(**kwargs).merge(success: true, iens: {})
      else
        base.call(**kwargs)
      end
    end
    error = stubbed(filer: filer) do |state|
      holder[:state] = state
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LABI", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
    end
    assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
  end

  def test_seed_lab_with_nil_value_files_v_lab_without_result_field
    with_lab_patient_and_visit do |_state, dfn, visit, report|
      twin.calls.clear
      ien = seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: nil, resulted: RESULTED)

      assert ien.to_i.positive?
      rows = filer_rows
      refute rows.any? { |r| r[:field].to_s == ".04" }, "a blank result must not file V LAB .04"
      by_field = rows.to_h { |r| [ r[:field].to_s, r[:value].to_s ] }
      assert_equal report[:test_ien].to_s, by_field[".01"]
      assert_equal LOINC_4548_IEN, by_field["1113"]
      gets = twin.calls_to(:gets_entry).select { |c| c.kwargs[:file].to_s == V_LAB_FILE }
      refute_empty gets
    end
  end

  def test_seed_lab_with_nil_value_rejects_read_back_with_nonempty_result
    with_lab_patient_and_visit do |state, dfn, visit, _report|
      ParityHarness::RpcDoubles.spoof_vlab_results!(state, "9")
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: nil, resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(TEST_NAME)}|#{Regexp.escape(LOINC)}/i, error.message)
    end
  end

  def test_seed_lab_17856_6_uses_its_harness_test_and_loinc_ien
    with_lab_patient_and_visit do |state, dfn, visit, report|
      twin.calls.clear
      ien = seeder.seed_lab(
        visit_ien: visit, dfn: dfn, loinc: LOINC_17856, value: "7.2", resulted: RESULTED
      )
      assert ien.to_i.positive?
      by_field = filer_rows.to_h { |r| [ r[:field].to_s, r[:value].to_s ] }
      assert_equal LOINC_17856_IEN, by_field["1113"]
      assert_equal "7.2", by_field[".04"]
      test_name = SETUP::TESTS.fetch(LOINC_17856).fetch(:test_name)
      loinc_test_ien, = state[:fileman]["60"].find { |_, row| row[".01"] == test_name }
      assert_equal loinc_test_ien.to_s, by_field[".01"]
      refute_equal report[:test_ien].to_s, by_field[".01"],
                   "17856-6 must use its own laboratory test, not the 4548-4 harness test"
    end
  end

  def test_seed_lab_59261_8_uses_its_harness_test_and_loinc_ien
    with_lab_patient_and_visit do |state, dfn, visit, report|
      twin.calls.clear
      ien = seeder.seed_lab(
        visit_ien: visit, dfn: dfn, loinc: LOINC_59261, value: "64", resulted: RESULTED
      )
      assert ien.to_i.positive?
      by_field = filer_rows.to_h { |r| [ r[:field].to_s, r[:value].to_s ] }
      assert_equal LOINC_59261_IEN, by_field["1113"]
      assert_equal "64", by_field[".04"]
      test_name = SETUP::TESTS.fetch(LOINC_59261).fetch(:test_name)
      loinc_test_ien, = state[:fileman]["60"].find { |_, row| row[".01"] == test_name }
      assert_equal loinc_test_ien.to_s, by_field[".01"]
      refute_equal report[:test_ien].to_s, by_field[".01"],
                   "59261-8 must use its own laboratory test, not the 4548-4 harness test"
    end
  end

  def test_seed_lab_17856_6_error_names_that_loinc_test
    with_lab_patient_and_visit do |state, dfn, visit, _report|
      name = "ZZROOKPARITY HGB A1C 17856"
      state[:fileman]["60"].delete_if { |_, row| row[".01"] == name }
      twin.calls.clear
      error = assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC_17856, value: "7.2", resulted: RESULTED)
      end
      assert_match(/#{Regexp.escape(name)}|#{Regexp.escape(LOINC_17856)}/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_a_filer_refusal_raises_seed_rejected
    holder = {}
    filer = lambda do |**kwargs|
      if kwargs.fetch(:rows).any? { |r| r[:file].to_s == V_LAB_FILE }
        { success: false, iens: {}, errors: [ "locked" ] }
      else
        ParityHarness::RpcDoubles.default_filer(holder.fetch(:state)).call(**kwargs)
      end
    end
    error = stubbed(filer: filer) do |state|
      holder[:state] = state
      SETUP.new(twin).run
      dfn = seeder.seed_patient(id: "LAB6", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 1), clinic: "01")
      assert_raises(REJECTED) do
        seeder.seed_lab(visit_ien: visit, dfn: dfn, loinc: LOINC, value: SEED_VALUE, resulted: RESULTED)
      end
    end
    assert_match(/lab|#{Regexp.escape(LOINC)}|filer|refused|locked/i, error.message)
  end
end
