# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require_relative "../support/folder_source_fixtures"

# rook#288, PR #292: a held replace snapshot takes part in the refuse-both
# check unless a newer snapshot of its mapping is chosen to supersede it. A
# newer snapshot that fails leaves the held one a claimant, so a restored
# append ledger file sharing its visit refuses both. Synthetic rows only.
class Rook::Ingest::FolderSourceRefuseHeldTest < Minitest::Test
  F = FolderSourceFixtures
  PERIOD = "2027-01-04"

  def setup
    @dir = Dir.mktmpdir("folder_source_refuse_held")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.exist?(@dir)
  end

  def run_folder(mappings, ledger: Rook::Ingest::LoadLedger.new)
    Rook::Ingest::FolderSource.new(folder: @dir, mappings: mappings, source: F::SOURCE, ledger: ledger).run
  end

  def assert_refused_by_failing_newer_snapshot(visits:, pats:)
    mappings = [ F.mapping(visits), F.mapping(pats, load_mode: "replace") ]
    visits_file = "#{visits}_#{PERIOD}.csv"
    held_file = "#{pats}_#{PERIOD}.csv"
    newer_file = "#{pats}_2027-01-11.csv"

    path = F.write_week(@dir, visits_file, PERIOD, patients: %w[pt-0001])
    first = run_folder(mappings)
    assert_equal :loaded, F.log_entry(first.log, visits_file).status

    bytes = File.binread(path)
    File.delete(path)
    F.write_week(@dir, held_file, PERIOD, patients: %w[pt-0001 pt-0002])
    second = run_folder(mappings, ledger: first.ledger)
    assert_equal :loaded, F.log_entry(second.log, held_file).status

    File.binwrite(path, bytes)
    F.write_file(@dir, newer_file, F.csv_text([ F.row("pt-0002", "not-a-date") ]))
    third = run_folder(mappings, ledger: second.ledger)

    [ [ visits_file, held_file ], [ held_file, visits_file ] ].each do |file, other|
      entry = F.log_entry(third.log, file)
      assert_equal :failed, entry.status, "#{file}: #{entry.reason}"
      assert_equal "refused: shares 1 visit with #{other}; neither file loads", entry.reason
    end
    assert_equal :failed, F.log_entry(third.log, newer_file).status
    assert_equal [], third.log.active(visits)
    assert_equal [], third.log.active(pats)
    assert_equal [], third.each_resource.to_a
  end

  def test_a_held_snapshot_whose_newer_snapshot_fails_is_refused_with_the_restored_append_file
    assert_refused_by_failing_newer_snapshot(visits: "avisits", pats: "bpats")
  end

  def test_both_are_refused_when_the_replace_mapping_sorts_before_the_append_one
    assert_refused_by_failing_newer_snapshot(visits: "bvisits", pats: "apats")
  end
end
