# frozen_string_literal: true

require "test_helper"
require "date"
require "time"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/fileman_seeder"

class FilemanSeederDeathTest < Minitest::Test
  include ParityHarness::RpcDoubles

  SEEDER = ParityHarness::FilemanSeeder
  REJECTED = ParityHarness::FilemanSeeder::SeedRejected
  PATIENT_FILE = "2"
  DEATH_FIELD = ".351"
  NON_PARITY_DFN = 888

  def twin = (@twin ||= FakeTwin.new)
  def seeder = (@seeder ||= SEEDER.new(twin))

  def stubbed(answers = {}, &) = ParityHarness::RpcDoubles.with_rpc_stubs(twin, answers, &)

  def death_filers = twin.calls_to(:filer)

  def patient_gets_with_death
    twin.calls.select do |c|
      c.api == :gets_entry && c.kwargs[:file].to_s == PATIENT_FILE &&
        c.kwargs[:fields].to_s.include?(DEATH_FIELD)
    end
  end

  def assert_no_new_twin_calls_since(before)
    assert_equal before, twin.calls.size, "seed_death must not call the twin"
  end

  def pre_filer_patient_gets_stub(state_holder, filer_seen, &alter)
    lambda do |**kwargs|
      result = ParityHarness::RpcDoubles.default_gets_entry(state_holder[:state][:fileman]).call(**kwargs)
      if !filer_seen[0] && kwargs[:file].to_s == PATIENT_FILE
        alter.call(result)
      else
        result
      end
    end
  end

  def seed_patient(dob: Date.new(1975, 7, 1), id: "D1")
    seeder.seed_patient(id: id, sex: "F", dob: dob)
  end

  # -- happy path --------------------------------------------------------------

  def test_seed_death_files_date_of_death_through_ddr_filer_as_registration_and_returns_date
    death = Date.new(2025, 6, 1)
    filed = stubbed do
      dfn = seed_patient
      seeder.seed_death(dfn: dfn, date: death)
    end

    assert_equal death, filed
    assert_equal 1, death_filers.size
    filer = death_filers.first
    assert_equal :registration, filer.persona
    assert_equal "EDIT", filer.kwargs[:mode]
    row = filer.kwargs[:rows].first
    assert_equal PATIENT_FILE, row[:file].to_s
    assert_equal DEATH_FIELD, row[:field].to_s
    assert_equal "#{FIRST_DFN},", row[:iens].to_s
    assert_equal seeder.fm_date(death).to_s, row[:value].to_s
    readbacks = patient_gets_with_death
    refute_empty readbacks, "read-back goes through DDR GETS on PATIENT .351"
    assert readbacks.any? { |c| c.kwargs[:flags].to_s == "I" }, "read-back uses internal flags"
  end

  def test_seed_death_accepts_dfn_as_an_integer_string
    death = Date.new(2025, 6, 1)
    stubbed do
      dfn = seed_patient
      assert_equal death, seeder.seed_death(dfn: dfn.to_s, date: death)
    end
    assert_equal 1, death_filers.size
  end

  def test_dg_patient_select_date_of_death_reads_filed_value_independently
    death = Date.new(2025, 6, 1)
    stubbed do
      dfn = seed_patient
      seeder.seed_death(dfn: dfn, date: death)
      read = twin.as_registration { RpmsRpc::DgPatientSelect.date_of_death(dfn) }
      assert_equal death, read
    end
  end

  # -- argument validation -----------------------------------------------------

  def test_seed_death_requires_a_date_not_datetime_or_other_types
    bad_values = [ DateTime.new(2025, 6, 1), Time.new(2025, 6, 1), "2025-06-01", nil ]
    stubbed do
      dfn = seed_patient
      bad_values.each do |bad|
        error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: bad) }
        assert_match(/date/i, error.message)
        assert_includes error.message, bad.inspect
      end
    end
    assert_empty death_filers
  end

  def test_seed_death_requires_a_positive_integer_dfn
    stubbed do
      [ 0, -1, "abc", nil ].each do |bad_dfn|
        error = assert_raises(REJECTED) { seeder.seed_death(dfn: bad_dfn, date: Date.new(2025, 6, 1)) }
        assert_match(/dfn/i, error.message)
      end
    end
    assert_empty death_filers
  end

  def test_seed_death_rejects_dfn_strings_that_are_not_plain_digits_without_leading_zero
    bad_dfns = [ "1_01", "+101", " 101", "101 ", "0101" ]
    stubbed do
      bad_dfns.each do |bad_dfn|
        before = twin.calls.size
        error = assert_raises(REJECTED) { seeder.seed_death(dfn: bad_dfn, date: Date.new(2025, 6, 1)) }
        assert_match(/dfn/i, error.message)
        assert_no_new_twin_calls_since(before)
      end
    end
    assert_empty death_filers
  end

  def test_seed_death_accepts_dfn_as_integer
    death = Date.new(2025, 6, 1)
    stubbed do
      dfn = seed_patient
      assert_equal death, seeder.seed_death(dfn: 101, date: death)
    end
    assert_equal 1, death_filers.size
  end

  def test_seed_death_rejects_a_date_of_death_after_today
    stubbed do
      dfn = seed_patient
      future = Date.today + 1
      before = twin.calls.size
      error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: future) }
      assert_match(/date/i, error.message)
      assert_includes error.message, future.inspect
      assert_no_new_twin_calls_since(before)
    end
    assert_empty death_filers
  end

  # -- disposable twin guard ---------------------------------------------------

  def test_seed_death_refuses_when_patient_name_does_not_carry_the_harness_prefix
    stubbed do |state|
      state[:fileman][PATIENT_FILE][NON_PARITY_DFN.to_s] = {
        ".01" => "OTHER,PERSON", ".02" => "M", ".03" => "2600101"
      }
      error = assert_raises(REJECTED) {
        seeder.seed_death(dfn: NON_PARITY_DFN, date: Date.new(2025, 6, 1))
      }
      assert_match(/#{NON_PARITY_DFN}/, error.message)
      assert_match(/ZZROOKPARITY|prefix/i, error.message)
    end
    assert_empty death_filers
  end

  def test_seed_death_refuses_when_patient_read_fails_before_filing
    stubbed(gets_entry: ->(**_) { { fields: {}, error: true, malformed: false } }) do
      dfn = seed_patient
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_empty death_filers
  end

  def test_preflight_refuses_when_death_field_key_is_missing_from_gets_reply
    state_holder = { state: nil }
    filer_seen = [ false ]
    filer = lambda do |**kwargs|
      filer_seen[0] = true
      ParityHarness::RpcDoubles.default_filer(state_holder[:state]).call(**kwargs)
    end
    gets = pre_filer_patient_gets_stub(state_holder, filer_seen) do |result|
      fields = result[:fields].dup
      fields.delete(DEATH_FIELD)
      result.merge(fields: fields)
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_holder[:state] = state
      dfn = seed_patient
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_empty death_filers
  end

  def test_preflight_refuses_when_dob_field_key_is_missing_from_gets_reply
    state_holder = { state: nil }
    filer_seen = [ false ]
    filer = lambda do |**kwargs|
      filer_seen[0] = true
      ParityHarness::RpcDoubles.default_filer(state_holder[:state]).call(**kwargs)
    end
    gets = pre_filer_patient_gets_stub(state_holder, filer_seen) do |result|
      fields = result[:fields].dup
      fields.delete(".03")
      result.merge(fields: fields)
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_holder[:state] = state
      dfn = seed_patient
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_empty death_filers
  end

  def test_preflight_refuses_when_dob_internal_is_empty
    state_holder = { state: nil }
    filer_seen = [ false ]
    filer = lambda do |**kwargs|
      filer_seen[0] = true
      ParityHarness::RpcDoubles.default_filer(state_holder[:state]).call(**kwargs)
    end
    gets = pre_filer_patient_gets_stub(state_holder, filer_seen) do |result|
      fields = result[:fields].dup
      fields[".03"] = { internal: "", external: "" }
      result.merge(fields: fields)
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_holder[:state] = state
      dfn = seed_patient
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_empty death_filers
  end

  def test_preflight_refuses_when_gets_reply_has_stray_true
    state_holder = { state: nil }
    filer_seen = [ false ]
    filer = lambda do |**kwargs|
      filer_seen[0] = true
      ParityHarness::RpcDoubles.default_filer(state_holder[:state]).call(**kwargs)
    end
    gets = pre_filer_patient_gets_stub(state_holder, filer_seen) { |result| result.merge(stray: true) }
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_holder[:state] = state
      dfn = seed_patient
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_empty death_filers
  end

  def test_preflight_refuses_when_gets_reply_has_altered_true
    state_holder = { state: nil }
    filer_seen = [ false ]
    filer = lambda do |**kwargs|
      filer_seen[0] = true
      ParityHarness::RpcDoubles.default_filer(state_holder[:state]).call(**kwargs)
    end
    gets = pre_filer_patient_gets_stub(state_holder, filer_seen) { |result| result.merge(altered: true) }
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_holder[:state] = state
      dfn = seed_patient
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_empty death_filers
  end

  def test_preflight_refuses_when_dob_on_file_is_not_a_valid_date
    stubbed do |state|
      dfn = seed_patient
      state[:fileman][PATIENT_FILE][dfn.to_s][".03"] = "2750000"
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_empty death_filers
  end

  def test_seed_death_refuses_when_a_date_of_death_is_already_on_file
    stubbed do |state|
      dfn = seed_patient
      state[:fileman][PATIENT_FILE][dfn.to_s][DEATH_FIELD] = seeder.fm_date(Date.new(2025, 5, 1)).to_s
      error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
      assert_match(/#{dfn}/, error.message)
      assert_match(/death|\.351|already/i, error.message)
    end
    assert_empty death_filers
  end

  def test_seed_death_refuses_a_date_before_the_patients_dob
    stubbed do
      dfn = seed_patient(dob: Date.new(2025, 7, 1))
      error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
      assert_match(/dob|before/i, error.message)
    end
    assert_empty death_filers
  end

  # -- refused filer -----------------------------------------------------------

  def test_a_refused_filer_raises_seed_rejected_with_no_read_back
    errors = [ "refused by DDR FILER" ]
    error = stubbed(filer: ->(**_) { { success: false, iens: {}, errors: errors } }) do
      dfn = seed_patient
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_match(/refused by DDR FILER/, error.message)
    assert_equal 1, death_filers.size
    filer_index = twin.calls.index(death_filers.first)
    post_filer_gets = twin.calls[(filer_index + 1)..].select do |c|
      c.api == :gets_entry && c.kwargs[:file].to_s == PATIENT_FILE
    end
    assert_empty post_filer_gets, "a refused filer must not run the post-filer read-back GETS"
  end

  def test_no_filer_reply_raises_seed_rejected_with_no_read_back
    stubbed(filer: ->(**_) { }) do
      dfn = seed_patient
      assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
    end
    assert_equal 1, death_filers.size
    filer_index = twin.calls.index(death_filers.first)
    post_filer_gets = twin.calls[(filer_index + 1)..].select do |c|
      c.api == :gets_entry && c.kwargs[:file].to_s == PATIENT_FILE
    end
    assert_empty post_filer_gets, "no filer reply must not run the post-filer read-back GETS"
  end

  # -- read-back ---------------------------------------------------------------

  def test_read_back_internal_mismatch_raises_seed_rejected
    state_ref = nil
    filer_ran = [ false ]
    filer = lambda do |**kwargs|
      filer_ran[0] = true
      ParityHarness::RpcDoubles.default_filer(state_ref).call(**kwargs)
    end
    gets = lambda do |**kwargs|
      result = ParityHarness::RpcDoubles.default_gets_entry(state_ref[:fileman]).call(**kwargs)
      if filer_ran[0] && kwargs[:file].to_s == PATIENT_FILE
        fields = result[:fields].dup
        fields[DEATH_FIELD] = { internal: "3250602", external: "JUN 02, 2025" }
        result = result.merge(fields: fields)
      end
      result
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_ref = state
      dfn = seed_patient
      error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
      assert_match(/3250601|\.351|death/i, error.message)
      assert_match(/filed/i, error.message)
    end
    assert_equal 1, death_filers.size
  end

  def test_read_back_error_raises_seed_rejected
    state_ref = nil
    filer_ran = [ false ]
    filer = lambda do |**kwargs|
      filer_ran[0] = true
      ParityHarness::RpcDoubles.default_filer(state_ref).call(**kwargs)
    end
    gets = lambda do |**kwargs|
      return { fields: {}, error: true, malformed: false } if filer_ran[0] && kwargs[:file].to_s == PATIENT_FILE

      ParityHarness::RpcDoubles.default_gets_entry(state_ref[:fileman]).call(**kwargs)
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_ref = state
      dfn = seed_patient
      error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
      assert_match(/filed/i, error.message)
    end
    assert_equal 1, death_filers.size
  end

  def test_read_back_nil_raises_seed_rejected
    state_ref = nil
    filer_ran = [ false ]
    filer = lambda do |**kwargs|
      filer_ran[0] = true
      ParityHarness::RpcDoubles.default_filer(state_ref).call(**kwargs)
    end
    gets = lambda do |**kwargs|
      return if filer_ran[0] && kwargs[:file].to_s == PATIENT_FILE

      ParityHarness::RpcDoubles.default_gets_entry(state_ref[:fileman]).call(**kwargs)
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_ref = state
      dfn = seed_patient
      error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
      assert_match(/filed/i, error.message)
    end
    assert_equal 1, death_filers.size
  end

  def test_read_back_missing_field_raises_seed_rejected
    state_ref = nil
    filer_ran = [ false ]
    filer = lambda do |**kwargs|
      filer_ran[0] = true
      ParityHarness::RpcDoubles.default_filer(state_ref).call(**kwargs)
    end
    gets = lambda do |**kwargs|
      if filer_ran[0] && kwargs[:file].to_s == PATIENT_FILE
        result = ParityHarness::RpcDoubles.default_gets_entry(state_ref[:fileman]).call(**kwargs)
        name = result.dig(:fields, ".01") || { internal: "ZZROOKPARITY,D1", external: "ZZROOKPARITY,D1" }
        return { fields: { ".01" => name }, error: false, malformed: false }
      end

      ParityHarness::RpcDoubles.default_gets_entry(state_ref[:fileman]).call(**kwargs)
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_ref = state
      dfn = seed_patient
      error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
      assert_match(/filed/i, error.message)
    end
    assert_equal 1, death_filers.size
  end

  def test_read_back_eight_digit_prefix_matching_seven_sent_digits_raises_seed_rejected
    state_ref = nil
    filer_ran = [ false ]
    filer = lambda do |**kwargs|
      filer_ran[0] = true
      ParityHarness::RpcDoubles.default_filer(state_ref).call(**kwargs)
    end
    gets = lambda do |**kwargs|
      result = ParityHarness::RpcDoubles.default_gets_entry(state_ref[:fileman]).call(**kwargs)
      if filer_ran[0] && kwargs[:file].to_s == PATIENT_FILE
        fields = result[:fields].dup
        fields[DEATH_FIELD] = { internal: "32506011", external: "JUN 01, 2025X" }
        result = result.merge(fields: fields)
      end
      result
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_ref = state
      dfn = seed_patient
      error = assert_raises(REJECTED) { seeder.seed_death(dfn: dfn, date: Date.new(2025, 6, 1)) }
      assert_match(/3250601|\.351|death/i, error.message)
      assert_match(/filed/i, error.message)
    end
    assert_equal 1, death_filers.size
  end

  def test_read_back_accepts_fileman_date_time_suffix_after_sent_date
    state_ref = nil
    filer_ran = [ false ]
    death = Date.new(2025, 6, 1)
    filer = lambda do |**kwargs|
      filer_ran[0] = true
      ParityHarness::RpcDoubles.default_filer(state_ref).call(**kwargs)
    end
    gets = lambda do |**kwargs|
      result = ParityHarness::RpcDoubles.default_gets_entry(state_ref[:fileman]).call(**kwargs)
      if filer_ran[0] && kwargs[:file].to_s == PATIENT_FILE
        fields = result[:fields].dup
        fields[DEATH_FIELD] = { internal: "#{seeder.fm_date(death)}.12", external: "JUN 01, 2025" }
        result = result.merge(fields: fields)
      end
      result
    end
    stubbed(gets_entry: gets, filer: filer) do |state|
      state_ref = state
      dfn = seed_patient
      assert_equal death, seeder.seed_death(dfn: dfn, date: death)
    end
    assert_equal 1, death_filers.size
  end
end
