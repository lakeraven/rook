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

  # --- log text cannot be forged -------------------------------------------

  FORGED = "x\nloaded appointments_2027-02-01.csv: new file for period 2027-02-01"

  def test_a_file_name_with_a_newline_is_written_inspected
    F.write_week(@dir, W1, "2027-01-04")
    F.write_file(@dir, FORGED, "weekly notes\n")
    log = Rook::Ingest::FolderSource.new(folder: @dir, mappings: [ appointments ], source: F::SOURCE).run.log
    lines = log.to_s.lines.map(&:chomp)

    assert_equal 1 + log.entries.size + log.missing_periods.size, lines.size
    assert_includes lines, "skipped #{FORGED.inspect}: matches no mapping"
    assert_equal [ "loaded #{W1}: new file for period 2027-01-04" ], lines.grep(/\Aloaded /)
  end

  def test_every_control_or_format_character_in_a_name_is_inspected
    names = [ "a\tb.csv", "a\rb.csv", "a\u0085b.csv", "a\u200Bb.csv", "a\u202Eb.csv", "a\u0000b.csv", "a\e[2Kb.csv" ]
    entries = names.map { |name| Rook::Ingest::RunLog::Entry.new(file: name, mapping: nil, status: :skipped, reason: "matches no mapping") }
    log = Rook::Ingest::RunLog.new(folder: @dir, found: names, entries: entries, active: {}, missing_periods: [])
    lines = log.to_s.lines.map(&:chomp)

    assert_equal 1 + names.size, lines.size
    names.each_with_index do |name, index|
      assert_equal "skipped #{name.inspect}: matches no mapping", lines[index + 1]
    end
  end

  def test_a_name_without_control_characters_prints_as_is
    names = [ "café notes.txt", "notes \"quoted\".txt" ]
    entries = names.map { |name| Rook::Ingest::RunLog::Entry.new(file: name, mapping: nil, status: :skipped, reason: "matches no mapping") }
    log = Rook::Ingest::RunLog.new(folder: @dir, found: names, entries: entries, active: {}, missing_periods: [])

    assert_equal [ "skipped café notes.txt: matches no mapping", "skipped notes \"quoted\".txt: matches no mapping" ],
      log.to_s.lines.map(&:chomp).drop(1)
  end

  def test_a_file_name_with_invalid_utf8_is_skipped_and_written_inspected
    F.write_week(@dir, W1, "2027-01-04")
    raw = "notes\xFF.txt".b
    File.binwrite(File.join(@dir.b, raw), "weekly notes\n")
    name = raw.dup.force_encoding(Encoding::UTF_8)
    run = Rook::Ingest::FolderSource.new(folder: @dir, mappings: [ appointments ], source: F::SOURCE).run
    log = run.log

    entry = log.entries.find { |candidate| candidate.file.b == raw }
    refute_nil entry, log.entries.map(&:file).inspect
    assert_equal :skipped, entry.status
    assert_includes entry.reason, "matches no mapping"
    lines = log.to_s.lines.map(&:chomp)
    assert_includes lines, "skipped #{name.inspect}: matches no mapping"
    assert_equal [ "loaded #{W1}: new file for period 2027-01-04" ], lines.grep(/\Aloaded /)

    path = File.join(@outside, "run.log")
    log.write(path)
    assert_equal log.to_s, File.read(path)
  end

  def test_a_name_with_a_line_or_paragraph_separator_cannot_forge_a_line
    forged = "loaded appointments_2027-02-01.csv: new file for period 2027-02-01"
    names = [ "x\u2028#{forged}", "x\u2029#{forged}" ]
    entries = names.map { |name| Rook::Ingest::RunLog::Entry.new(file: name, mapping: nil, status: :skipped, reason: "matches no mapping") }
    log = Rook::Ingest::RunLog.new(folder: @dir, found: names, entries: entries, active: {}, missing_periods: [])
    text = log.to_s

    refute_includes text, "\u2028"
    refute_includes text, "\u2029"
    text.split(/\n|\u2028|\u2029/).each { |line| refute_match(/\Aloaded /, line) }
    assert_equal 1 + names.size, text.lines.size
  end

  # --- write targets ----------------------------------------------------------

  def test_write_replaces_an_existing_regular_file_outside_the_folder
    log = mixed_run.log
    path = F.write_file(@outside, "run.log", "previous run\n")
    log.write(path)

    assert_equal log.to_s, File.read(path)
  end

  def test_write_refuses_a_hard_link_to_a_folder_file
    log = mixed_run.log
    folder_file = File.join(@dir, W1)
    before = File.binread(folder_file)
    link = File.join(@outside, "run.log")
    File.link(folder_file, link)

    assert_raises(ArgumentError) { log.write(link) }
    assert_equal before, File.binread(folder_file)
    assert_equal before, File.binread(link)
  end

  def test_write_refuses_any_target_with_more_than_one_link
    log = mixed_run.log
    original = F.write_file(@outside, "kept.log", "kept\n")
    link = File.join(@outside, "run.log")
    File.link(original, link)

    assert_raises(ArgumentError) { log.write(link) }
    assert_equal "kept\n", File.read(original)
  end

  def test_write_refuses_a_target_that_is_a_directory
    log = mixed_run.log
    target = File.join(@outside, "run.log")
    FileUtils.mkdir_p(target)

    assert_raises(ArgumentError) { log.write(target) }
    assert File.directory?(target)
    assert_equal [], Dir.children(target)
  end

  def test_write_never_follows_a_symlink_at_the_final_component
    log = mixed_run.log
    real = F.write_file(@outside, "real.log", "kept\n")
    link = File.join(@outside, "run.log")
    File.symlink(real, link)

    assert_raises(ArgumentError) { log.write(link) }
    assert_equal "kept\n", File.read(real)
    assert File.symlink?(link)
  end

  def test_write_never_follows_a_dangling_symlink_at_the_final_component
    log = mixed_run.log
    absent = File.join(@outside, "absent.log")
    link = File.join(@outside, "run.log")
    File.symlink(absent, link)

    assert_raises(ArgumentError) { log.write(link) }
    refute File.exist?(absent)
  end
end
