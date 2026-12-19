# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require_relative "../support/folder_source_fixtures"

# rook#288, PR #292: every ledger-verified file and held snapshot claims its
# visits before any newer snapshot is chosen, a chosen snapshot claims its
# own for the mappings after it, and a refused pair's visits stay blocked for
# the run. The outcome does not depend on name order or on the previous run.
# Synthetic rows only.
class Rook::Ingest::FolderSourceRefuseClaimsTest < Minitest::Test
  F = FolderSourceFixtures
  W1 = "2027-01-04"
  W2 = "2027-01-11"

  def setup
    @dir = Dir.mktmpdir("folder_source_refuse_claims")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.exist?(@dir)
  end

  def run_folder(mappings, ledger: Rook::Ingest::LoadLedger.new)
    run = Rook::Ingest::FolderSource.new(folder: @dir, mappings: mappings, source: F::SOURCE, ledger: ledger).run
    run.log.entries.each do |entry|
      refute_match(/pt-|Patient\//, entry.reason.to_s, "#{entry.file} names a patient")
    end
    run
  end

  def assert_refused(log, file, other)
    entry = F.log_entry(log, file)
    assert_equal :failed, entry.status, "#{file}: #{entry.reason}"
    assert_equal "refused: shares 1 visit with #{other}; neither file loads", entry.reason
  end

  def assert_restates(log, file, reason)
    entry = F.log_entry(log, file)
    assert_equal :failed, entry.status, "#{file}: #{entry.reason}"
    assert_equal "restates a visit #{reason}", entry.reason
  end

  # Loads +restored+ alone, then (with it gone) +held+, then puts +restored+
  # back. Returns the ledger after the second run.
  def restore_beside(mappings, restored, restored_patients, held, held_patients)
    path = F.write_week(@dir, restored, W1, patients: restored_patients)
    first = run_folder(mappings)
    assert_equal :loaded, F.log_entry(first.log, restored).status
    bytes = File.binread(path)
    File.delete(path)
    F.write_week(@dir, held, W1, patients: held_patients)
    second = run_folder(mappings, ledger: first.ledger)
    assert_equal :loaded, F.log_entry(second.log, held).status
    File.binwrite(path, bytes)
    second.ledger
  end

  def assert_newer_snapshot_restating_a_claim_refuses_both(visits:, pats:)
    mappings = [ F.mapping(visits), F.mapping(pats, load_mode: "replace") ]
    visits_file = "#{visits}_#{W1}.csv"
    held_file = "#{pats}_#{W1}.csv"
    newer_file = "#{pats}_#{W2}.csv"
    ledger = restore_beside(mappings, visits_file, %w[pt-0001], held_file, %w[pt-0001 pt-0002])
    F.write_file(@dir, newer_file, F.csv_text([ F.row("pt-0001", W1), F.row("pt-0002", W1), F.row("pt-0003", W2) ]))

    third = run_folder(mappings, ledger: ledger)
    fourth = run_folder(mappings, ledger: third.ledger)
    [ third, fourth ].each do |run|
      assert_restates(run.log, newer_file, "already loaded from #{visits_file}")
      assert_refused(run.log, visits_file, held_file)
      assert_refused(run.log, held_file, visits_file)
      assert_equal [], run.log.active(visits)
      assert_equal [], run.log.active(pats)
      assert_equal [], run.each_resource.to_a
      assert_equal ledger.entries, run.ledger.entries
    end
  end

  def test_a_newer_snapshot_restating_an_append_ledger_visit_fails_and_both_are_refused
    assert_newer_snapshot_restating_a_claim_refuses_both(visits: "avisits", pats: "bpats")
  end

  def test_a_newer_snapshot_restating_an_append_ledger_visit_fails_when_its_mapping_sorts_first
    assert_newer_snapshot_restating_a_claim_refuses_both(visits: "bvisits", pats: "apats")
  end

  def assert_two_held_snapshots_are_refused(first:, second:)
    mappings = [ F.mapping(first, load_mode: "replace"), F.mapping(second, load_mode: "replace") ]
    first_file = "#{first}_#{W1}.csv"
    second_file = "#{second}_#{W1}.csv"
    newer_file = "#{first}_#{W2}.csv"
    ledger = restore_beside(mappings, first_file, %w[pt-0001], second_file, %w[pt-0001 pt-0002])
    F.write_file(@dir, newer_file, F.csv_text([ F.row("pt-0001", W1), F.row("pt-0003", W2) ]))

    third = run_folder(mappings, ledger: ledger)
    fourth = run_folder(mappings, ledger: third.ledger)
    [ third, fourth ].each do |run|
      assert_restates(run.log, newer_file, "already loaded from #{second_file}")
      assert_refused(run.log, first_file, second_file)
      assert_refused(run.log, second_file, first_file)
      assert_equal [], run.log.active(first)
      assert_equal [], run.log.active(second)
      assert_equal [], run.each_resource.to_a
      assert_equal ledger.entries, run.ledger.entries
    end
  end

  def test_a_newer_snapshot_restating_another_held_snapshot_fails_and_both_held_are_refused
    assert_two_held_snapshots_are_refused(first: "apats", second: "bpats")
  end

  def test_both_held_are_refused_when_the_mapping_with_the_newer_snapshot_sorts_second
    assert_two_held_snapshots_are_refused(first: "bpats", second: "apats")
  end

  # +contested+ holds a snapshot sharing pt-0001 with the restored +visits+
  # file; +other+ holds an unrelated one. Both get a newer snapshot carrying
  # pt-0009 on W2, so the one sorting first is chosen and the other restates it.
  def run_two_newer_snapshots(visits:, other:, contested:)
    mappings = [ F.mapping(visits), F.mapping(other, load_mode: "replace"), F.mapping(contested, load_mode: "replace") ]
    path = F.write_week(@dir, "#{visits}_#{W1}.csv", W1, patients: %w[pt-0001])
    F.write_week(@dir, "#{other}_#{W1}.csv", W1, patients: %w[pt-0003])
    first = run_folder(mappings)
    bytes = File.binread(path)
    File.delete(path)
    F.write_week(@dir, "#{contested}_#{W1}.csv", W1, patients: %w[pt-0001 pt-0002])
    second = run_folder(mappings, ledger: first.ledger)
    File.binwrite(path, bytes)
    F.write_week(@dir, "#{other}_#{W2}.csv", W2, patients: %w[pt-0009])
    F.write_week(@dir, "#{contested}_#{W2}.csv", W2, patients: %w[pt-0009])
    run_folder(mappings, ledger: second.ledger)
  end

  def test_a_newer_snapshot_restating_an_earlier_chosen_one_leaves_its_held_snapshot_a_claimant
    third = run_two_newer_snapshots(visits: "cvisits", other: "apats", contested: "bpats")

    assert_equal :loaded, F.log_entry(third.log, "apats_#{W2}.csv").status
    assert_restates(third.log, "bpats_#{W2}.csv", "already loaded from apats_#{W2}.csv")
    assert_refused(third.log, "bpats_#{W1}.csv", "cvisits_#{W1}.csv")
    assert_refused(third.log, "cvisits_#{W1}.csv", "bpats_#{W1}.csv")
    assert_equal [ "apats_#{W2}.csv" ], third.log.active("apats")
    assert_equal [], third.log.active("bpats")
    assert_equal [], third.log.active("cvisits")
    assert_equal [ [ "Patient/pt-0009", W2 ] ], F.encounter_visits(third.each_resource.to_a)
  end

  def test_the_chosen_snapshot_of_the_contested_mapping_supersedes_its_held_one_when_it_sorts_first
    third = run_two_newer_snapshots(visits: "cvisits", other: "bpats", contested: "apats")

    assert_equal :loaded, F.log_entry(third.log, "apats_#{W2}.csv").status
    assert_equal "superseded by apats_#{W2}.csv", F.log_entry(third.log, "apats_#{W1}.csv").reason
    assert_restates(third.log, "bpats_#{W2}.csv", "already loaded from apats_#{W2}.csv")
    assert_equal "already loaded", F.log_entry(third.log, "bpats_#{W1}.csv").reason
    assert_equal "already loaded", F.log_entry(third.log, "cvisits_#{W1}.csv").reason
    assert_equal [ "apats_#{W2}.csv" ], third.log.active("apats")
    assert_equal [ "bpats_#{W1}.csv" ], third.log.active("bpats")
    assert_equal [ "cvisits_#{W1}.csv" ], third.log.active("cvisits")
  end

  def assert_a_refused_visit_is_blocked_for_a_third_mapping(visits:, pats:, third_mapping:)
    mappings = [ F.mapping(visits), F.mapping(pats, load_mode: "replace"), F.mapping(third_mapping) ]
    visits_file = "#{visits}_#{W1}.csv"
    held_file = "#{pats}_#{W1}.csv"
    new_file = "#{third_mapping}_#{W1}.csv"
    ledger = restore_beside(mappings, visits_file, %w[pt-0001], held_file, %w[pt-0001 pt-0002])
    F.write_week(@dir, new_file, W1, patients: %w[pt-0001 pt-0009])
    claimant = [ visits_file, held_file ].min

    third = run_folder(mappings, ledger: ledger)
    fourth = run_folder(mappings, ledger: third.ledger)
    [ third, fourth ].each do |run|
      assert_restates(run.log, new_file, "claimed by #{claimant}, refused this run")
      assert_refused(run.log, visits_file, held_file)
      assert_refused(run.log, held_file, visits_file)
      assert_equal [], run.log.active(third_mapping)
      assert_equal [], run.each_resource.to_a
      assert_equal ledger.entries, run.ledger.entries
    end
  end

  def test_a_new_file_of_a_third_mapping_restating_a_refused_visit_fails
    assert_a_refused_visit_is_blocked_for_a_third_mapping(visits: "avisits", pats: "bpats", third_mapping: "cvisits")
  end

  def test_a_refused_visit_is_blocked_when_the_third_mapping_sorts_first
    assert_a_refused_visit_is_blocked_for_a_third_mapping(visits: "cvisits", pats: "bpats", third_mapping: "avisits")
  end
end
