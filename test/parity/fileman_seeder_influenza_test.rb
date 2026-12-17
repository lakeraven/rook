# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/fileman_seeder"

# FilemanSeeder influenza writers (rook#257).
class FilemanSeederInfluenzaTest < Minitest::Test
  include ParityHarness::RpcDoubles

  SEEDER = ParityHarness::FilemanSeeder
  REJECTED = SEEDER::SeedRejected
  IMMUNIZATION_FILE = "9999999.14"
  V_IMMUNIZATION_FILE = "9000010.11"
  CONTRAINDICATION_FILE = "9002084.11"
  CONTRA_REASON_FILE = "9002084.81"
  REFUSAL_FILE = "9000022"
  REFUSAL_TYPE_FILE = "9999999.73"

  # CVX on field .03; 1500 is a prefix trap for 150.
  VACCINE_ROWS = {
    "40" => { ".01" => "SYNTH FLU 150", ".03" => "150" },
    "41" => { ".01" => "SYNTH FLU 141", ".03" => "141" },
    "42" => { ".01" => "SYNTH TRAP", ".03" => "1500" },
    "43" => { ".01" => "SYNTH DUP A", ".03" => "88" },
    "44" => { ".01" => "SYNTH DUP B", ".03" => "88" }
  }.freeze
  CONTRA_REASON_ROWS = {
    "7" => { ".01" => "Anaphylaxis" },
    "8" => { ".01" => "Other" }
  }.freeze
  REFUSAL_TYPE_ROWS = {
    "3" => { ".01" => "IMMUNIZATION" },
    "4" => { ".01" => "IMMUNIZATION COPY" }
  }.freeze

  def twin = (@twin ||= FakeTwin.new)
  def seeder = (@seeder ||= SEEDER.new(twin))
  def filer_calls = twin.calls_to(:filer)
  def filer_rows = filer_calls.flat_map { |c| c.kwargs.fetch(:rows) }

  def test_file_constants_are_pinned
    assert_equal IMMUNIZATION_FILE, SEEDER::IMMUNIZATION_FILE
    assert_equal V_IMMUNIZATION_FILE, SEEDER::V_IMMUNIZATION_FILE
    assert_equal CONTRAINDICATION_FILE, SEEDER::CONTRAINDICATION_FILE
    assert_equal CONTRA_REASON_FILE, SEEDER::CONTRA_REASON_FILE
    assert_equal REFUSAL_FILE, SEEDER::REFUSAL_FILE
    assert_equal REFUSAL_TYPE_FILE, SEEDER::REFUSAL_TYPE_FILE
  end

  def test_seed_immunization_files_v_immunization_and_read_back
    with_patient_and_visit do |_state, dfn, visit|
      ien = seeder.seed_immunization(visit_ien: visit, dfn: dfn, cvx: "150")
      assert_kind_of Integer, ien
      assert_equal 1, filer_calls.size
      rows = filer_rows
      assert rows.all? { |row| row[:file].to_s == V_IMMUNIZATION_FILE }
      by_field = rows.to_h { |row| [ row[:field].to_s, row[:value].to_s ] }
      assert_equal({ ".01" => "40", ".02" => dfn.to_s, ".03" => visit.to_s }, by_field)
    end
  end

  def test_seed_immunization_unknown_cvx_raises_before_any_write
    with_patient_and_visit do |_state, dfn, visit|
      error = assert_raises(REJECTED) { seeder.seed_immunization(visit_ien: visit, dfn: dfn, cvx: "999") }
      assert_includes error.message, "999"
      assert_empty filer_calls
    end
  end

  def test_seed_immunization_ambiguous_cvx_raises_before_any_write
    with_patient_and_visit do |_state, dfn, visit|
      error = assert_raises(REJECTED) { seeder.seed_immunization(visit_ien: visit, dfn: dfn, cvx: "88") }
      assert_includes error.message, "88"
      assert_empty filer_calls
    end
  end

  def test_seed_immunization_on_unknown_visit_raises
    with_patient_and_visit do |_state, dfn, _visit|
      assert_raises(REJECTED) { seeder.seed_immunization(visit_ien: 4242, dfn: dfn, cvx: "150") }
      assert_empty filer_calls
    end
  end

  def test_seed_contraindication_rejects_non_date_before_rpc
    with_patient_and_visit do |_state, dfn, _visit|
      assert_raises(ArgumentError) { seeder.seed_contraindication(dfn: dfn, cvx: "150", reason: "Anaphylaxis", date: "2020-01-01") }
      assert_empty filer_calls
    end
  end

  def test_seed_contraindication_files_and_read_back
    with_patient_and_visit do |state, dfn, _visit|
      date = Date.new(2019, 3, 1)
      ien = seeder.seed_contraindication(dfn: dfn, cvx: "150", reason: "Anaphylaxis", date: date)
      assert_kind_of Integer, ien
      entry = state[:fileman].fetch(CONTRAINDICATION_FILE).fetch(ien.to_s)
      assert_equal dfn.to_s, entry.fetch(".01")
      assert_equal "40", entry.fetch(".02")
      assert_equal "7", entry.fetch(".03")
      assert entry.fetch(".04").to_s.include?("3190301"), entry.fetch(".04")
    end
  end

  def test_seed_contraindication_unknown_reason_raises_before_write
    with_patient_and_visit do |_state, dfn, _visit|
      error = assert_raises(REJECTED) {
        seeder.seed_contraindication(dfn: dfn, cvx: "150", reason: "NoSuch", date: Date.new(2019, 3, 1))
      }
      assert_includes error.message, "NoSuch"
      assert_empty filer_calls
    end
  end

  def test_seed_refusal_rejects_bad_reason_and_non_date_before_rpc
    with_patient_and_visit do |_state, dfn, _visit|
      assert_raises(ArgumentError) { seeder.seed_refusal(dfn: dfn, cvx: "150", reason: "Q", date: Date.new(2025, 10, 1)) }
      assert_raises(ArgumentError) { seeder.seed_refusal(dfn: dfn, cvx: "150", reason: "N", date: "2025-10-01") }
      assert_empty filer_calls
    end
  end

  def test_seed_refusal_files_pointer_fields_and_read_back
    with_patient_and_visit do |state, dfn, _visit|
      date = Date.new(2025, 10, 1)
      ien = seeder.seed_refusal(dfn: dfn, cvx: "150", reason: "N", date: date)
      assert_kind_of Integer, ien
      entry = state[:fileman].fetch(REFUSAL_FILE).fetch(ien.to_s)
      assert_equal "3", entry.fetch(".01")
      assert_equal dfn.to_s, entry.fetch(".02")
      assert entry.fetch(".03").to_s.include?("3251001"), entry.fetch(".03")
      assert_equal IMMUNIZATION_FILE, entry.fetch(".05")
      assert_equal "40", entry.fetch(".06")
      assert_equal "N", entry.fetch(".07")
    end
  end

  def test_seed_refusal_missing_immunization_type_raises_before_write
    with_patient_and_visit do |state, dfn, _visit|
      state[:fileman][REFUSAL_TYPE_FILE] = {}
      error = assert_raises(REJECTED) { seeder.seed_refusal(dfn: dfn, cvx: "150", reason: "N", date: Date.new(2025, 10, 1)) }
      assert_match(/IMMUNIZATION/i, error.message)
      assert_empty filer_calls
    end
  end

  private

  def with_patient_and_visit
    ParityHarness::RpcDoubles.with_rpc_stubs(twin, {}) do |state|
      fm = state[:fileman]
      fm[IMMUNIZATION_FILE] = Marshal.load(Marshal.dump(VACCINE_ROWS))
      fm[CONTRA_REASON_FILE] = Marshal.load(Marshal.dump(CONTRA_REASON_ROWS))
      fm[REFUSAL_TYPE_FILE] = { "3" => { ".01" => "IMMUNIZATION" } }
      fm[V_IMMUNIZATION_FILE] = {}
      fm[CONTRAINDICATION_FILE] = {}
      fm[REFUSAL_FILE] = {}
      dfn = seeder.seed_patient(id: "FLU1", sex: "F", dob: Date.new(2015, 9, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 10, 15), clinic: "01")
      twin.calls.clear
      yield state, dfn, visit
    end
  end
end
