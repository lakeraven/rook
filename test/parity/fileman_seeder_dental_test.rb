# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/fileman_seeder"

# FilemanSeeder#seed_dental and #seed_exam (rook#150). No stock RPC files
# V DENTAL or V EXAM, so each is one DDR FILER ADD (same posture as
# seed_lab), read back on .01/.02/.03:
#
#   seed_dental -> V DENTAL (#9000010.05): .01 the ADA (#9999999.31) entry
#                  whose .01 is exactly the code, .02 patient, .03 visit
#   seed_exam   -> V EXAM (#9000010.13):   .01 the EXAM (#9999999.15) entry
#                  whose CODE (.02) is exactly the code, .02 patient, .03 visit
#
# SeedRejected before any write when the visit was not seeded by this seeder
# or belongs to another patient, or when the code is not exactly one entry on
# the twin (the message names the code); after the write when the read-back
# does not match. Returns the new Integer IEN.
class FilemanSeederDentalTest < Minitest::Test
  include ParityHarness::RpcDoubles

  SEEDER = ParityHarness::FilemanSeeder
  REJECTED = SEEDER::SeedRejected
  V_DENTAL_FILE = "9000010.05"
  V_EXAM_FILE = "9000010.13"
  ADA_FILE = "9999999.31"
  EXAM_FILE = "9999999.15"

  # Synthetic ADA and EXAM rows. 01800 is a trap for a prefix match on 0180;
  # 0120 is on the file twice; 300 is a trap for a prefix match on exam 30.
  ADA_ROWS = {
    "18" => { ".01" => "0180", ".02" => "SYNTHETIC PERIO EVAL" },
    "19" => { ".01" => "01800", ".02" => "SYNTHETIC TRAP" },
    "21" => { ".01" => "0120", ".02" => "SYNTHETIC PERIODIC EVAL" },
    "22" => { ".01" => "0120", ".02" => "SYNTHETIC PERIODIC EVAL COPY" }
  }.freeze
  EXAM_ROWS = {
    "5" => { ".01" => "SYNTHETIC DENTAL EXAM", ".02" => "30" },
    "6" => { ".01" => "SYNTHETIC TRAP EXAM", ".02" => "300" },
    "7" => { ".01" => "SYNTHETIC TWIN EXAM A", ".02" => "31" },
    "8" => { ".01" => "SYNTHETIC TWIN EXAM B", ".02" => "31" }
  }.freeze

  def twin = (@twin ||= FakeTwin.new)
  def seeder = (@seeder ||= SEEDER.new(twin))
  def filer_calls = twin.calls_to(:filer)
  def filer_rows = filer_calls.flat_map { |c| c.kwargs.fetch(:rows) }

  def test_file_constants_are_pinned
    assert_equal V_DENTAL_FILE, SEEDER::V_DENTAL_FILE
    assert_equal V_EXAM_FILE, SEEDER::V_EXAM_FILE
    assert_equal ADA_FILE, SEEDER::ADA_FILE
    assert_equal EXAM_FILE, SEEDER::EXAM_FILE
  end

  # -- seed_dental -----------------------------------------------------------------

  def test_seed_dental_files_one_v_dental_add_with_ada_patient_and_visit
    with_patient_and_visit do |_state, dfn, visit|
      ien = seeder.seed_dental(visit_ien: visit, dfn: dfn, code: "0180")

      assert_kind_of Integer, ien
      assert ien.positive?
      assert_equal 1, filer_calls.size
      assert_equal "ADD", filer_calls.first.kwargs.fetch(:mode).to_s.upcase
      assert_equal :provider, filer_calls.first.persona
      rows = filer_rows
      assert rows.all? { |row| row[:file].to_s == V_DENTAL_FILE }, rows.inspect
      by_field = rows.to_h { |row| [ row[:field].to_s, row[:value].to_s ] }
      assert_equal({ ".01" => "18", ".02" => dfn.to_s, ".03" => visit.to_s }, by_field)
    end
  end

  def test_seed_dental_entry_lands_on_the_twin_and_is_read_back
    with_patient_and_visit do |state, dfn, visit|
      ien = seeder.seed_dental(visit_ien: visit, dfn: dfn, code: "0180")

      entry = state[:fileman].fetch(V_DENTAL_FILE).fetch(ien.to_s)
      assert_equal({ ".01" => "18", ".02" => dfn.to_s, ".03" => visit.to_s }, entry.slice(".01", ".02", ".03"))
      gets = twin.calls_to(:gets_entry).select { |c| c.kwargs[:file].to_s == V_DENTAL_FILE }
      assert gets.any? { |c| c.kwargs[:iens].to_s.start_with?("#{ien},") }, "V DENTAL #{ien} must be read back"
    end
  end

  def test_seed_dental_on_a_visit_not_seeded_by_this_seeder_raises_and_sends_nothing
    with_patient_and_visit do |_state, dfn, _visit|
      error = assert_raises(REJECTED) { seeder.seed_dental(visit_ien: 4242, dfn: dfn, code: "0180") }
      assert_match(/4242/, error.message)
      assert_empty filer_calls
    end
  end

  def test_seed_dental_on_another_patients_visit_raises_and_sends_nothing
    with_patient_and_visit do |_state, _dfn, visit|
      other = seeder.seed_patient(id: "DENT2", sex: "M", dob: Date.new(1988, 7, 1))
      twin.calls.clear
      error = assert_raises(REJECTED) { seeder.seed_dental(visit_ien: visit, dfn: other, code: "0180") }
      assert_match(/visit|patient/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_seed_dental_code_missing_from_the_ada_file_raises_naming_the_code_and_sends_nothing
    with_patient_and_visit do |_state, dfn, visit|
      error = assert_raises(REJECTED) { seeder.seed_dental(visit_ien: visit, dfn: dfn, code: "1351") }
      assert_includes error.message, "1351"
      assert_empty filer_calls
    end
  end

  def test_seed_dental_code_only_prefix_matching_an_ada_entry_raises
    with_patient_and_visit do |state, dfn, visit|
      state[:fileman][ADA_FILE].delete("18")
      error = assert_raises(REJECTED) { seeder.seed_dental(visit_ien: visit, dfn: dfn, code: "0180") }
      assert_includes error.message, "0180"
      assert_empty filer_calls
    end
  end

  def test_seed_dental_code_on_the_ada_file_twice_raises_naming_the_code
    with_patient_and_visit do |_state, dfn, visit|
      error = assert_raises(REJECTED) { seeder.seed_dental(visit_ien: visit, dfn: dfn, code: "0120") }
      assert_includes error.message, "0120"
      assert_empty filer_calls
    end
  end

  %w[.01 .02 .03].each do |field|
    define_method("test_seed_dental_read_back_mismatch_on_#{field.tr('.', 'd')}_raises_seed_rejected") do
      with_patient_and_visit(spoof: [ V_DENTAL_FILE, field, "999" ]) do |_state, dfn, visit|
        error = assert_raises(REJECTED) { seeder.seed_dental(visit_ien: visit, dfn: dfn, code: "0180") }
        assert_equal 1, filer_calls.size, "the refusal comes after the write"
        assert_match(/0180|field #{Regexp.escape(field)}/, error.message)
      end
    end
  end

  # -- seed_exam -------------------------------------------------------------------

  def test_seed_exam_files_one_v_exam_add_with_exam_patient_and_visit
    with_patient_and_visit do |_state, dfn, visit|
      ien = seeder.seed_exam(visit_ien: visit, dfn: dfn, code: "30")

      assert_kind_of Integer, ien
      assert ien.positive?
      assert_equal 1, filer_calls.size
      assert_equal "ADD", filer_calls.first.kwargs.fetch(:mode).to_s.upcase
      assert_equal :provider, filer_calls.first.persona
      rows = filer_rows
      assert rows.all? { |row| row[:file].to_s == V_EXAM_FILE }, rows.inspect
      by_field = rows.to_h { |row| [ row[:field].to_s, row[:value].to_s ] }
      assert_equal({ ".01" => "5", ".02" => dfn.to_s, ".03" => visit.to_s }, by_field)
    end
  end

  def test_seed_exam_entry_lands_on_the_twin_and_is_read_back
    with_patient_and_visit do |state, dfn, visit|
      ien = seeder.seed_exam(visit_ien: visit, dfn: dfn, code: "30")

      entry = state[:fileman].fetch(V_EXAM_FILE).fetch(ien.to_s)
      assert_equal({ ".01" => "5", ".02" => dfn.to_s, ".03" => visit.to_s }, entry.slice(".01", ".02", ".03"))
      gets = twin.calls_to(:gets_entry).select { |c| c.kwargs[:file].to_s == V_EXAM_FILE }
      assert gets.any? { |c| c.kwargs[:iens].to_s.start_with?("#{ien},") }, "V EXAM #{ien} must be read back"
    end
  end

  def test_seed_exam_on_a_visit_not_seeded_by_this_seeder_raises_and_sends_nothing
    with_patient_and_visit do |_state, dfn, _visit|
      error = assert_raises(REJECTED) { seeder.seed_exam(visit_ien: 4242, dfn: dfn, code: "30") }
      assert_match(/4242/, error.message)
      assert_empty filer_calls
    end
  end

  def test_seed_exam_on_another_patients_visit_raises_and_sends_nothing
    with_patient_and_visit do |_state, _dfn, visit|
      other = seeder.seed_patient(id: "DENT3", sex: "M", dob: Date.new(1988, 7, 1))
      twin.calls.clear
      error = assert_raises(REJECTED) { seeder.seed_exam(visit_ien: visit, dfn: other, code: "30") }
      assert_match(/visit|patient/i, error.message)
      assert_empty filer_calls
    end
  end

  def test_seed_exam_code_missing_from_the_exam_file_raises_naming_the_code_and_sends_nothing
    with_patient_and_visit do |_state, dfn, visit|
      error = assert_raises(REJECTED) { seeder.seed_exam(visit_ien: visit, dfn: dfn, code: "99") }
      assert_match(/\b99\b/, error.message)
      assert_empty filer_calls
    end
  end

  def test_seed_exam_code_only_prefix_matching_an_exam_entry_raises
    with_patient_and_visit do |state, dfn, visit|
      state[:fileman][EXAM_FILE].delete("5")
      error = assert_raises(REJECTED) { seeder.seed_exam(visit_ien: visit, dfn: dfn, code: "30") }
      assert_match(/\b30\b/, error.message)
      assert_empty filer_calls
    end
  end

  def test_seed_exam_code_on_the_exam_file_twice_raises_naming_the_code
    with_patient_and_visit do |_state, dfn, visit|
      error = assert_raises(REJECTED) { seeder.seed_exam(visit_ien: visit, dfn: dfn, code: "31") }
      assert_match(/\b31\b/, error.message)
      assert_empty filer_calls
    end
  end

  %w[.01 .02 .03].each do |field|
    define_method("test_seed_exam_read_back_mismatch_on_#{field.tr('.', 'd')}_raises_seed_rejected") do
      with_patient_and_visit(spoof: [ V_EXAM_FILE, field, "999" ]) do |_state, dfn, visit|
        error = assert_raises(REJECTED) { seeder.seed_exam(visit_ien: visit, dfn: dfn, code: "30") }
        assert_equal 1, filer_calls.size, "the refusal comes after the write"
        assert_match(/\b30\b|field #{Regexp.escape(field)}/, error.message)
      end
    end
  end

  private

  # A patient and a clinic 01 visit on the fake twin, which also holds the
  # synthetic ADA and EXAM files. The call log is cleared before the block.
  # spoof: [file, field, value] makes DDR GETS ENTRY on that file answer
  # value for that field, as if the twin had filed something else.
  def with_patient_and_visit(spoof: nil)
    holder = {}
    gets = lambda do |**kwargs|
      reply = holder.fetch(:gets).call(**kwargs)
      next reply if spoof.nil? || kwargs[:file].to_s != spoof[0] || !reply.is_a?(Hash) || reply[:fields].nil?

      reply.merge(fields: reply[:fields].merge(spoof[1] => { internal: spoof[2], external: spoof[2] }))
    end
    ParityHarness::RpcDoubles.with_rpc_stubs(twin, { gets_entry: gets }) do |state|
      fm = state[:fileman]
      holder[:gets] = ParityHarness::RpcDoubles.default_gets_entry(fm, state)
      fm[ADA_FILE] = Marshal.load(Marshal.dump(ADA_ROWS))
      fm[EXAM_FILE] = Marshal.load(Marshal.dump(EXAM_ROWS))
      fm[V_DENTAL_FILE] = {}
      fm[V_EXAM_FILE] = {}
      dfn = seeder.seed_patient(id: "DENT1", sex: "F", dob: Date.new(2015, 6, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 5, 20), clinic: "01")
      twin.calls.clear
      yield state, dfn, visit
    end
  end
end
