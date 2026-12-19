# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require_relative "../support/folder_source_fixtures"

# rook#288, PR #292: the ledger is keyed by mapping. A file matched to one
# mapping never evicts, replaces or touches another mapping's verified
# replace snapshot; each mapping keeps its last verified snapshot until a
# newer snapshot of that same mapping verifies. A file two mappings claim
# is refused. Synthetic rows only.
class Rook::Ingest::FolderSourceMappingKeyedTest < Minitest::Test
  F = FolderSourceFixtures
  RESTATES = "restates a visit already loaded from"

  def setup
    @dir = Dir.mktmpdir("folder_source_mapping_keyed")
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

  # --- the PR's repro ----------------------------------------------------

  # Run 1 loads the replace snapshot; run 2 adds its newer snapshot, which
  # restates one of its visits, and an append file restating that visit.
  def assert_snapshot_protected_from_append(append_name, replace_name)
    mappings = [ F.mapping(append_name), F.mapping(replace_name, load_mode: "replace") ]
    old_snapshot = "#{replace_name}_2027-01-04.csv"
    new_snapshot = "#{replace_name}_2027-01-11.csv"
    append_file = "#{append_name}_2027-01-04.csv"
    F.write_week(@dir, old_snapshot, "2027-01-04", patients: %w[pt-0001 pt-0003])
    first = run_folder(mappings)
    assert_status(first.log, old_snapshot, :loaded)

    F.write_file(@dir, new_snapshot,
      F.csv_text([ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "2027-01-11") ]))
    F.write_week(@dir, append_file, "2027-01-04", patients: %w[pt-0001])
    second = run_folder(mappings, ledger: first.ledger)

    assert_status(second.log, new_snapshot, :loaded)
    assert_status(second.log, old_snapshot, :skipped, "superseded by #{new_snapshot}")
    assert_equal [ new_snapshot ], second.log.active(replace_name)
    assert_status(second.log, append_file, :failed, "#{RESTATES} #{replace_name}_")
    assert_nil second.ledger.entry(append_name, append_file)
    assert_equal [], second.log.active(append_name)
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-11" ] ],
      F.encounter_visits(second.each_resource.to_a)

    third = run_folder(mappings, ledger: second.ledger)
    assert_status(third.log, new_snapshot, :skipped, "already loaded")
    assert_equal [ new_snapshot ], third.log.active(replace_name)
    assert_status(third.log, append_file, :failed, "#{RESTATES} #{replace_name}_")
    assert_nil third.ledger.entry(append_name, append_file)
    assert_equal [], third.log.active(append_name)
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-11" ] ],
      F.encounter_visits(third.each_resource.to_a)
  end

  def test_an_append_file_never_displaces_a_replace_snapshot_superseded_by_its_own_newer_snapshot
    assert_snapshot_protected_from_append("avisits", "bpats")
  end

  # --- a: the outcome does not depend on mapping name order ---------------

  def test_the_snapshot_is_protected_when_the_replace_mapping_sorts_after_the_append_one
    assert_snapshot_protected_from_append("avisits", "zpats")
  end

  def test_the_snapshot_is_protected_when_the_replace_mapping_sorts_before_the_append_one
    assert_snapshot_protected_from_append("bvisits", "apats")
  end

  # --- b: the held snapshot survives when its successor fails --------------

  def test_a_held_snapshot_stays_active_against_an_append_file_when_its_successor_fails
    mappings = [ F.mapping("avisits"), F.mapping("bpats", load_mode: "replace") ]
    F.write_week(@dir, "bpats_2027-01-04.csv", "2027-01-04", patients: %w[pt-0001 pt-0003])
    first = run_folder(mappings)
    assert_status(first.log, "bpats_2027-01-04.csv", :loaded)

    F.write_file(@dir, "bpats_2027-01-11.csv", F.csv_text([ F.row("pt-0002", "not-a-date") ]))
    F.write_week(@dir, "avisits_2027-01-04.csv", "2027-01-04", patients: %w[pt-0001])
    second = run_folder(mappings, ledger: first.ledger)

    assert_status(second.log, "bpats_2027-01-11.csv", :failed)
    assert_status(second.log, "bpats_2027-01-04.csv", :skipped, "already loaded")
    assert_equal [ "bpats_2027-01-04.csv" ], second.log.active("bpats")
    assert_status(second.log, "avisits_2027-01-04.csv", :failed, "#{RESTATES} bpats_2027-01-04.csv")
    assert_nil second.ledger.entry("avisits", "avisits_2027-01-04.csv")
    assert_equal [], second.log.active("avisits")
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0003", "2027-01-04" ] ],
      F.encounter_visits(second.each_resource.to_a)
  end

  # --- c: two replace mappings each holding a verified snapshot ------------

  def test_a_replace_snapshot_never_displaces_another_replace_mappings_verified_snapshot
    mappings = [ F.mapping("apats", load_mode: "replace"), F.mapping("bpats", load_mode: "replace") ]
    F.write_week(@dir, "apats_2027-01-04.csv", "2027-01-04", patients: %w[pt-0001])
    F.write_week(@dir, "bpats_2027-01-04.csv", "2027-01-04", patients: %w[pt-0002])
    first = run_folder(mappings)
    assert_status(first.log, "apats_2027-01-04.csv", :loaded)
    assert_status(first.log, "bpats_2027-01-04.csv", :loaded)

    F.write_file(@dir, "apats_2027-01-11.csv",
      F.csv_text([ F.row("pt-0002", "2027-01-04"), F.row("pt-0004", "2027-01-11") ]))
    second = run_folder(mappings, ledger: first.ledger)

    assert_equal [ "bpats_2027-01-04.csv" ], second.log.active("bpats")
    assert_status(second.log, "apats_2027-01-11.csv", :failed, "#{RESTATES} bpats_2027-01-04.csv")
    assert_nil second.ledger.entry("apats", "apats_2027-01-11.csv")
    assert_status(second.log, "apats_2027-01-04.csv", :skipped, "already loaded")
    assert_equal [ "apats_2027-01-04.csv" ], second.log.active("apats")
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-04" ] ],
      F.encounter_visits(second.each_resource.to_a)
  end

  # --- d: two mappings claiming one file through the ledger ----------------

  def test_a_file_the_ledger_lists_under_two_run_mappings_is_refused_naming_the_other
    file = "avisits_2027-01-04.csv"
    F.write_week(@dir, file, "2027-01-04", patients: %w[pt-0001])
    ledger = F.ledger_of(
      F.ledger_entry(@dir, "avisits", file, "2027-01-04"),
      F.ledger_entry(@dir, "bvisits", file, "2027-01-04")
    )
    run = run_folder([ F.mapping("avisits"), F.mapping("bvisits") ], ledger: ledger)

    assert_status(run.log, file, :failed, "bvisits")
    assert(run.log.entries.select { |entry| entry.file == file }.all? { |entry| entry.status == :failed })
    assert_equal [], run.log.active("avisits")
    assert_equal [], run.log.active("bvisits")
    assert_equal [], run.each_resource.to_a
    assert_equal ledger.to_h, run.ledger.to_h
  end
end
