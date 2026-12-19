# frozen_string_literal: true

require "test_helper"
require "date"
require "fileutils"
require "tmpdir"
require_relative "../support/folder_source_fixtures"

# rook#288: each folder run reports what it found, loaded, skipped and
# failed, with reasons, and never echoes a data cell. Synthetic rows only.
class Rook::Ingest::RunLogTest < Minitest::Test
  F = FolderSourceFixtures
  W1 = "appointments_2027-01-04.csv"
  W2 = "appointments_2027-01-11.csv"
  W4 = "appointments_2027-01-25.csv"

  def setup
    @dir = Dir.mktmpdir("run_log_folder")
    @outside = Dir.mktmpdir("run_log_outside")
  end

  def teardown
    [ @dir, @outside ].each { |dir| FileUtils.remove_entry(dir) if dir && File.exist?(dir) }
  end

  def appointments
    @appointments ||= F.mapping("appointments", load_mode: "append")
  end

  # W1 and W4 load (W2 and W3 missing), W2 is present but lacks a column,
  # and notes.txt matches nothing. Cells carry markers that must never
  # reach the log.
  def mixed_run
    F.write_week(@dir, W1, "2027-01-04", patients: %w[pt-0417])
    F.write_file(@dir, W2, F.csv_text([ [ "pt-0418", "SITE-07", "Z00.00", "ICD-10-CM" ] ],
                                      header: F::HEADER - [ "visit_date" ]))
    F.write_file(@dir, W4, F.csv_text([ F.row("pt-0419", "2027-01-25", department_code: "SITE-08", dx_code: "J45.909") ]))
    F.write_file(@dir, "notes.txt", "weekly notes\n")
    Rook::Ingest::FolderSource.new(folder: @dir, mappings: [ appointments ], source: F::SOURCE).run
  end

  def test_entry_is_a_data_value_with_the_declared_members
    assert_operator Rook::Ingest::RunLog::Entry, :<, Data
    assert_equal %i[file mapping status reason], Rook::Ingest::RunLog::Entry.members
  end

  def test_a_run_log_is_a_run_log
    assert_instance_of Rook::Ingest::RunLog, mixed_run.log
  end

  def test_entries_are_frozen_with_one_entry_per_file
    log = mixed_run.log

    assert_predicate log.entries, :frozen?
    log.entries.each { |entry| assert_instance_of Rook::Ingest::RunLog::Entry, entry }
    assert_equal [ W1, W2, W4, "notes.txt" ].sort, log.entries.map(&:file).sort
    by_file = log.entries.to_h { |entry| [ entry.file, entry ] }
    assert_equal :loaded, by_file.fetch(W1).status
    assert_equal :failed, by_file.fetch(W2).status
    assert_equal :loaded, by_file.fetch(W4).status
    assert_equal :skipped, by_file.fetch("notes.txt").status
    assert_equal "appointments", by_file.fetch(W1).mapping
    assert_nil by_file.fetch("notes.txt").mapping
    assert_includes by_file.fetch("notes.txt").reason, "matches no mapping"
    assert_includes by_file.fetch(W2).reason, "visit_date"
    log.entries.each { |entry| assert_kind_of String, entry.reason }
  end

  def test_found_loaded_skipped_and_failed_list_basenames
    log = mixed_run.log

    assert_equal [ W1, W2, W4, "notes.txt" ].sort, log.found.sort
    assert_equal [ W1, W4 ], log.loaded.sort
    assert_equal [ "notes.txt" ], log.skipped
    assert_equal [ W2 ], log.failed
  end

  def test_missing_periods_are_frozen_mapping_and_date_pairs
    log = mixed_run.log

    assert_predicate log.missing_periods, :frozen?
    assert_equal(
      [ { mapping: "appointments", period: Date.new(2027, 1, 11) },
        { mapping: "appointments", period: Date.new(2027, 1, 18) } ],
      log.missing_periods
    )
  end

  def test_active_lists_the_sorted_active_files_of_a_mapping
    log = mixed_run.log

    assert_equal [ W1, W4 ], log.active("appointments")
  end

  def test_to_s_starts_with_the_counts
    assert_equal "found 4, loaded 2, skipped 1, failed 1", mixed_run.log.to_s.lines.first.chomp
  end

  def test_to_s_has_one_line_per_entry_then_the_missing_weeks
    log = mixed_run.log
    lines = log.to_s.lines.map(&:chomp)

    entry_lines = lines[1, log.entries.size]
    log.entries.zip(entry_lines).each do |entry, line|
      assert_equal "#{entry.status} #{entry.file}: #{entry.reason}", line
    end
    assert_includes lines, "missing week 2027-01-11 (appointments)"
    assert_includes lines, "missing week 2027-01-18 (appointments)"
    assert_equal [ "missing week 2027-01-11 (appointments)", "missing week 2027-01-18 (appointments)" ],
      lines.last(2)
    assert_equal 1 + log.entries.size + 2, lines.size
  end

  def test_to_s_never_contains_a_data_cell
    text = mixed_run.log.to_s

    %w[pt-0417 pt-0418 pt-0419 SITE-01 SITE-07 SITE-08 E11.9 Z00.00 J45.909 ICD-10-CM].each do |cell|
      refute_includes text, cell
    end
  end

  def test_write_puts_the_text_outside_the_folder
    run = mixed_run
    path = File.join(@outside, "run.log")
    run.log.write(path)

    assert_equal run.log.to_s, File.read(path)
  end

  def test_write_refuses_a_path_inside_the_folder
    log = mixed_run.log
    before = Dir.children(@dir).sort
    FileUtils.mkdir_p(File.join(@outside, "nested"))

    [
      File.join(@dir, "run.log"),
      File.join(@dir, W1),
      File.join(@outside, "nested", "..", "..", File.basename(@dir), "run.log")
    ].each do |path|
      assert_raises(ArgumentError, "#{path} is inside the folder") { log.write(path) }
    end
    assert_equal before, Dir.children(@dir).sort
    assert_equal F.csv_text([ F.row("pt-0417", "2027-01-04") ]), File.read(File.join(@dir, W1))
  end

  def test_write_refuses_a_path_in_a_subfolder_of_the_folder
    FileUtils.mkdir_p(File.join(@dir, "logs"))
    log = mixed_run.log

    assert_raises(ArgumentError) { log.write(File.join(@dir, "logs", "run.log")) }
    assert_equal [], Dir.children(File.join(@dir, "logs"))
  end

  def test_write_refuses_a_path_that_resolves_into_the_folder_through_a_symlink
    link = File.join(@outside, "link")
    File.symlink(@dir, link)
    log = mixed_run.log
    before = Dir.children(@dir).sort

    assert_raises(ArgumentError) { log.write(File.join(link, "run.log")) }
    assert_equal before, Dir.children(@dir).sort
  end
end
