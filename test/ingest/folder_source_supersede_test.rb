# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require_relative "../support/folder_source_fixtures"

# rook#288: ledger files are verified before new files are judged, yet a new
# replace snapshot newer than the ledger snapshot still supersedes it, even
# when it restates that snapshot's visits. Synthetic rows only.
class Rook::Ingest::FolderSourceSupersedeTest < Minitest::Test
  F = FolderSourceFixtures
  P1 = "patients_2027-01-04.csv"
  P2 = "patients_2027-01-11.csv"

  def setup
    @dir = Dir.mktmpdir("folder_source_supersede")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.exist?(@dir)
  end

  def run_folder(ledger: Rook::Ingest::LoadLedger.new)
    mappings = [ F.mapping("patients", load_mode: "replace") ]
    Rook::Ingest::FolderSource.new(folder: @dir, mappings: mappings, source: F::SOURCE, ledger: ledger).run
  end

  def test_a_newer_cumulative_snapshot_supersedes_the_ledger_snapshot_it_restates
    F.write_week(@dir, P1, "2027-01-04", patients: %w[pt-0001])
    first = run_folder
    F.write_file(@dir, P2, F.csv_text([ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "2027-01-11") ]))
    second = run_folder(ledger: first.ledger)

    p1 = F.log_entry(second.log, P1)
    assert_equal :skipped, p1.status
    assert_includes p1.reason, "superseded by #{P2}"
    assert_equal :loaded, F.log_entry(second.log, P2).status
    assert_equal [ P2 ], second.log.active("patients")
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-11" ] ],
      F.encounter_visits(second.each_resource.to_a)
  end
end
