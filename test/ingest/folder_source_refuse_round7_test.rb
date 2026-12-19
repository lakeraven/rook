# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require_relative "../support/folder_source_fixtures"

# rook#288, PR #292: a held replace snapshot that a chosen newer snapshot
# will supersede reserves nothing, so another mapping's held snapshot sharing
# its visit stays active; and a refused file's visits block new files of its
# own mapping too. Synthetic rows only.
class Rook::Ingest::FolderSourceRefuseRound7Test < Minitest::Test
  F = FolderSourceFixtures
  W1 = "2027-01-04"
  W2 = "2027-01-11"

  def setup
    @dir = Dir.mktmpdir("folder_source_refuse_round7")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.exist?(@dir)
  end

  def run_folder(mappings, ledger: Rook::Ingest::LoadLedger.new)
    Rook::Ingest::FolderSource.new(folder: @dir, mappings: mappings, source: F::SOURCE, ledger: ledger).run
  end

  def assert_status(log, file, status, reason)
    entry = F.log_entry(log, file)
    assert_equal status, entry.status, "#{file}: #{entry.reason}"
    assert_equal reason, entry.reason
  end

  # +newer+'s ledger snapshot is removed for a run while +still+'s snapshot
  # sharing its visit loads, then restored beside a newer +newer+ snapshot
  # that does not share it.
  def assert_rival_held_snapshot_stays(still:, newer:)
    mappings = [ F.mapping(still, load_mode: "replace"), F.mapping(newer, load_mode: "replace") ]
    still_file = "#{still}_#{W1}.csv"
    held_file = "#{newer}_#{W1}.csv"
    newer_file = "#{newer}_#{W2}.csv"

    path = F.write_week(@dir, held_file, W1, patients: %w[pt-0001])
    first = run_folder(mappings)
    bytes = File.binread(path)
    File.delete(path)
    F.write_week(@dir, still_file, W1, patients: %w[pt-0001 pt-0002])
    second = run_folder(mappings, ledger: first.ledger)
    assert_equal :loaded, F.log_entry(second.log, still_file).status

    File.binwrite(path, bytes)
    F.write_week(@dir, newer_file, W2, patients: %w[pt-0003])
    third = run_folder(mappings, ledger: second.ledger)
    fourth = run_folder(mappings, ledger: third.ledger)

    assert_status(third.log, newer_file, :loaded, "new file for period #{W2}")
    [ third, fourth ].each do |run|
      assert_status(run.log, still_file, :skipped, "already loaded")
      assert_status(run.log, held_file, :skipped, "superseded by #{newer_file}")
      assert_equal [ still_file ], run.log.active(still)
      assert_equal [ newer_file ], run.log.active(newer)
      expected = [ [ "Patient/pt-0001", W1 ], [ "Patient/pt-0002", W1 ], [ "Patient/pt-0003", W2 ] ]
      assert_equal expected, F.encounter_visits(run.each_resource.to_a)
    end
    assert_equal [ still_file, held_file, newer_file ].sort, third.ledger.entries.map(&:file).sort
  end

  def test_a_superseded_held_snapshot_does_not_displace_an_earlier_mappings_held_snapshot
    assert_rival_held_snapshot_stays(still: "apats", newer: "bpats")
  end

  def test_a_superseded_held_snapshot_does_not_displace_a_later_mappings_held_snapshot
    assert_rival_held_snapshot_stays(still: "bpats", newer: "apats")
  end

  def test_a_new_file_of_a_refused_files_own_mapping_restating_its_visit_fails
    mappings = [ F.mapping("apats"), F.mapping("bpats", load_mode: "replace") ]
    refused_file = "apats_#{W1}.csv"
    rival_file = "bpats_#{W1}.csv"
    new_file = "apats_#{W2}.csv"

    path = F.write_week(@dir, refused_file, W1, patients: %w[pt-0001 pt-0009])
    first = run_folder(mappings)
    bytes = File.binread(path)
    File.delete(path)
    F.write_week(@dir, rival_file, W1, patients: %w[pt-0001 pt-0002])
    second = run_folder(mappings, ledger: first.ledger)

    File.binwrite(path, bytes)
    F.write_file(@dir, new_file, F.csv_text([ F.row("pt-0009", W1), F.row("pt-0004", W2) ]))
    third = run_folder(mappings, ledger: second.ledger)

    assert_status(third.log, refused_file, :failed, "refused: shares 1 visit with #{rival_file}; neither file loads")
    assert_status(third.log, new_file, :failed, "restates a visit claimed by #{refused_file}, refused this run")
    assert_equal [], third.log.active("apats")
    assert_equal [], third.each_resource.to_a
    assert_equal [ refused_file, rival_file ].sort, third.ledger.entries.map(&:file).sort

    F.write_week(@dir, "bpats_#{W2}.csv", W2, patients: %w[pt-0003])
    fourth = run_folder(mappings, ledger: third.ledger)

    assert_status(fourth.log, refused_file, :skipped, "already loaded")
    assert_status(fourth.log, new_file, :failed, "restates a visit already loaded from #{refused_file}")
    assert_equal [ refused_file ], fourth.log.active("apats")
    refute_includes fourth.ledger.entries.map(&:file), new_file
  end
end
