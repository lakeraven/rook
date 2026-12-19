# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require_relative "../support/folder_source_fixtures"

# rook#288, PR #292: a ledger file removed for one run and then restored can
# meet a ledger file of another mapping that loaded while it was gone, both
# claiming one visit. Neither wins: both fail for the run, each naming the
# other file and the shared visit count (never a patient), and the ledger
# is left as it was. Synthetic rows only.
class Rook::Ingest::FolderSourceRestoreTest < Minitest::Test
  F = FolderSourceFixtures
  PERIOD = "2027-01-04"
  BYSTANDER = "cvisits_2027-01-04.csv"

  def setup
    @dir = Dir.mktmpdir("folder_source_restore")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.exist?(@dir)
  end

  def run_folder(mappings, ledger: Rook::Ingest::LoadLedger.new)
    Rook::Ingest::FolderSource.new(folder: @dir, mappings: mappings, source: F::SOURCE, ledger: ledger).run
  end

  def assert_status(log, file, status, reason = nil)
    entry = F.log_entry(log, file)
    refute_nil entry, "no log entry for #{file}"
    assert_equal status, entry.status, "#{file}: #{entry.reason}"
    assert_includes entry.reason, reason if reason
    entry
  end

  def visits_pattern(count)
    /\b#{count} #{count == 1 ? 'visit' : 'visits'}\b/
  end

  def assert_refused(log, file, other, count)
    entries = log.entries.select { |entry| entry.file == file }
    refute_empty entries, "no log entry for #{file}"
    entries.each do |entry|
      assert_equal :failed, entry.status, "#{file}: #{entry.status} #{entry.reason}"
      assert_includes entry.reason, other, "#{file} should name #{other}"
      assert_match visits_pattern(count), entry.reason, "#{file} should give the shared visit count"
    end
  end

  def refute_patient_in_reasons(log)
    log.entries.each do |entry|
      refute_match(/pt-\d+|Patient\//, entry.reason.to_s, "#{entry.file} reason names a patient")
    end
  end

  # Run 1 loads +restored+; run 2 it is gone and +other+ loads as new; run 3
  # it comes back with the same bytes. Runs 3 and 4 refuse both files.
  def assert_restore_refuses_both(restored:, other:, count:, bystander: false)
    restored_name, restored_mode, restored_patients = restored
    other_name, other_mode, other_patients = other
    mappings = [
      F.mapping(restored_name, load_mode: restored_mode),
      F.mapping(other_name, load_mode: other_mode)
    ]
    mappings << F.mapping("cvisits") if bystander
    restored_file = "#{restored_name}_#{PERIOD}.csv"
    other_file = "#{other_name}_#{PERIOD}.csv"

    path = F.write_week(@dir, restored_file, PERIOD, patients: restored_patients)
    F.write_week(@dir, BYSTANDER, PERIOD, patients: %w[pt-0003]) if bystander
    first = run_folder(mappings)
    assert_status(first.log, restored_file, :loaded)
    assert_status(first.log, BYSTANDER, :loaded) if bystander

    bytes = File.binread(path)
    File.delete(path)
    F.write_week(@dir, other_file, PERIOD, patients: other_patients)
    second = run_folder(mappings, ledger: first.ledger)
    assert_status(second.log, restored_file, :failed, "no longer in the folder")
    assert_status(second.log, other_file, :loaded)
    assert_equal [ other_file ], second.log.active(other_name)
    refute_nil second.ledger.entry(restored_name, restored_file)
    refute_nil second.ledger.entry(other_name, other_file)
    assert_status(second.log, BYSTANDER, :skipped, "already loaded") if bystander

    File.binwrite(path, bytes)
    [ run_folder(mappings, ledger: second.ledger) ].tap do |runs|
      runs << run_folder(mappings, ledger: runs.first.ledger)
    end.each do |run|
      assert_refused(run.log, restored_file, other_file, count)
      assert_refused(run.log, other_file, restored_file, count)
      refute_patient_in_reasons(run.log)
      assert_equal [], run.log.active(restored_name)
      assert_equal [], run.log.active(other_name)
      assert_equal second.ledger.to_h, run.ledger.to_h
      resources = run.each_resource.to_a
      if bystander
        assert_status(run.log, BYSTANDER, :skipped, "already loaded")
        assert_equal [ BYSTANDER ], run.log.active("cvisits")
        assert_equal [ [ "Patient/pt-0003", PERIOD ] ], F.encounter_visits(resources)
      else
        assert_equal [], resources
      end
    end
  end

  def test_a_restored_append_file_and_the_replace_snapshot_loaded_while_it_was_gone_are_both_refused
    assert_restore_refuses_both(
      restored: [ "avisits", "append", %w[pt-0001] ],
      other: [ "bpats", "replace", %w[pt-0001 pt-0002] ],
      count: 1
    )
  end

  def test_both_are_refused_when_the_replace_mapping_sorts_before_the_append_one
    assert_restore_refuses_both(
      restored: [ "bvisits", "append", %w[pt-0001] ],
      other: [ "apats", "replace", %w[pt-0001 pt-0002] ],
      count: 1
    )
  end

  def test_a_restored_replace_snapshot_and_the_append_file_loaded_while_it_was_gone_are_both_refused
    assert_restore_refuses_both(
      restored: [ "bpats", "replace", %w[pt-0001 pt-0002] ],
      other: [ "avisits", "append", %w[pt-0001 pt-0002] ],
      count: 2
    )
  end

  def test_a_restored_replace_snapshot_and_another_replace_mappings_snapshot_are_both_refused
    assert_restore_refuses_both(
      restored: [ "apats", "replace", %w[pt-0001] ],
      other: [ "bpats", "replace", %w[pt-0001 pt-0002] ],
      count: 1
    )
  end

  def test_a_restored_append_file_and_another_append_mappings_file_are_both_refused
    assert_restore_refuses_both(
      restored: [ "avisits", "append", %w[pt-0001] ],
      other: [ "bvisits", "append", %w[pt-0001 pt-0002] ],
      count: 1
    )
  end

  def test_a_bystander_mapping_stays_loaded_while_the_restored_pair_is_refused
    assert_restore_refuses_both(
      restored: [ "avisits", "append", %w[pt-0001] ],
      other: [ "bpats", "replace", %w[pt-0001 pt-0002] ],
      count: 1,
      bystander: true
    )
  end
end
