# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require_relative "../support/folder_source_fixtures"

# rook#288, PR #292: an append ledger week that restates an earlier week of
# its own mapping fails before the refusal pass and claims nothing, so a new
# file of another mapping sharing its other visit loads and stays loaded.
# Synthetic rows only.
class Rook::Ingest::FolderSourceRefuseRound8Test < Minitest::Test
  F = FolderSourceFixtures
  W1 = "2027-01-04"
  W2 = "2027-01-11"

  def setup
    @dir = Dir.mktmpdir("folder_source_refuse_round8")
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

  # +own+ week 2 loads while week 1 is gone, fails once week 1 is restored,
  # and then +other+'s new file carrying week 2's other visit is added.
  def assert_failed_week_claims_nothing(own:, other:, other_mode:)
    mappings = [ F.mapping(own), F.mapping(other, load_mode: other_mode) ]
    week1 = "#{own}_#{W1}.csv"
    week2 = "#{own}_#{W2}.csv"
    rival = "#{other}_#{W2}.csv"

    path = F.write_week(@dir, week1, W1, patients: %w[pt-0001])
    first = run_folder(mappings)
    bytes = File.binread(path)
    File.delete(path)
    F.write_file(@dir, week2, F.csv_text([ F.row("pt-0001", W1), F.row("pt-0002", W2) ]))
    second = run_folder(mappings, ledger: first.ledger)
    File.binwrite(path, bytes)
    third = run_folder(mappings, ledger: second.ledger)
    F.write_week(@dir, rival, W2, patients: %w[pt-0002])
    fourth = run_folder(mappings, ledger: third.ledger)
    fifth = run_folder(mappings, ledger: fourth.ledger)
    sixth = run_folder(mappings, ledger: fifth.ledger)

    assert_status(fourth.log, rival, :loaded, "new file for period #{W2}")
    [ fifth, sixth ].each { |run| assert_status(run.log, rival, :skipped, "already loaded") }
    [ fourth, fifth, sixth ].each do |run|
      assert_status(run.log, week1, :skipped, "already loaded")
      assert_status(run.log, week2, :failed, "restates a visit already loaded from #{week1}")
      assert_equal [ week1 ], run.log.active(own)
      assert_equal [ rival ], run.log.active(other)
      expected = [ [ "Patient/pt-0001", W1 ], [ "Patient/pt-0002", W2 ] ]
      assert_equal expected, F.encounter_visits(run.each_resource.to_a)
      assert_equal [ week1, week2, rival ].sort, run.ledger.entries.map(&:file).sort
    end
    assert_equal fifth.log.entries.map(&:to_h), sixth.log.entries.map(&:to_h)
  end

  def test_a_failed_week_does_not_refuse_a_later_append_mappings_new_file
    assert_failed_week_claims_nothing(own: "apats", other: "bpats", other_mode: "append")
  end

  def test_a_failed_week_does_not_refuse_an_earlier_append_mappings_new_file
    assert_failed_week_claims_nothing(own: "bpats", other: "apats", other_mode: "append")
  end

  def test_a_failed_week_does_not_refuse_a_later_replace_mappings_new_snapshot
    assert_failed_week_claims_nothing(own: "apats", other: "bpats", other_mode: "replace")
  end

  def test_a_failed_week_does_not_refuse_an_earlier_replace_mappings_new_snapshot
    assert_failed_week_claims_nothing(own: "bpats", other: "apats", other_mode: "replace")
  end
end
