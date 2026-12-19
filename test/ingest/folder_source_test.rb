# frozen_string_literal: true

require "test_helper"
require "date"
require "fileutils"
require "find"
require "minitest/mock"
require "pathname"
require "tmpdir"
require_relative "../support/folder_source_fixtures"
require_relative "../support/xlsx_builder"

# rook#288: a folder of weekly report files is a declared, read-only source.
# Files match mappings by pattern, load by mode (append or replace), are
# loaded once (ledger), and fail closed per file. Synthetic rows only.
class Rook::Ingest::FolderSourceTest < Minitest::Test
  F = FolderSourceFixtures
  W1 = "appointments_2027-01-04.csv"
  W2 = "appointments_2027-01-11.csv"
  W3 = "appointments_2027-01-18.csv"
  W4 = "appointments_2027-01-25.csv"
  P1 = "patients_2027-01-04.csv"
  P2 = "patients_2027-01-11.csv"

  def setup
    @dir = Dir.mktmpdir("folder_source")
  end

  def teardown
    return unless @dir && File.exist?(@dir)

    # Symlinks may dangle once a test removes their target; chmod would stat through them.
    Find.find(@dir) { |path| FileUtils.chmod("u+rwx", path) unless File.lstat(path).symlink? }
    FileUtils.remove_entry(@dir)
  end

  def appointments
    @appointments ||= F.mapping("appointments", load_mode: "append")
  end

  def patients
    @patients ||= F.mapping("patients", load_mode: "replace")
  end

  def folder(mappings: [ appointments ], ledger: nil, dir: @dir, source: F::SOURCE)
    options = { folder: dir, mappings: mappings, source: source }
    options[:ledger] = ledger if ledger
    Rook::Ingest::FolderSource.new(**options)
  end

  def run_folder(**options)
    folder(**options).run
  end

  def week(name, period, patients: [ "pt-0001" ], **options)
    F.write_week(@dir, name, period, patients: patients, **options)
  end

  def missing_column_file(name, period)
    header = F::HEADER - [ "visit_date" ]
    F.write_file(@dir, name, F.csv_text([ [ "pt-0009", "SITE-01", "E11.9", "ICD-10-CM" ] ], header: header))
  end

  def assert_status(log, file, status, reason = nil)
    entry = F.log_entry(log, file)
    refute_nil entry, "expected a log entry for #{file}; got #{log.entries.map(&:file).inspect}"
    assert_equal status, entry.status, "status of #{file}: #{entry.reason}"
    assert_includes entry.reason, reason if reason
    entry
  end

  def ledger_files(ledger)
    ledger.entries.map { |entry| [ entry.mapping, entry.file ] }.sort
  end

  # --- constructor ------------------------------------------------------

  def test_rejects_a_folder_that_does_not_exist
    assert_raises(ArgumentError) { folder(dir: File.join(@dir, "absent")) }
  end

  def test_rejects_a_folder_that_is_a_file
    path = week(W1, "2027-01-04")
    assert_raises(ArgumentError) { folder(dir: path) }
  end

  def test_accepts_a_pathname
    week(W1, "2027-01-04")
    run = run_folder(dir: Pathname.new(@dir))
    assert_equal [ W1 ], run.log.loaded
  end

  def test_rejects_empty_mappings
    assert_raises(ArgumentError) { folder(mappings: []) }
  end

  def test_rejects_a_mapping_without_load_mode_and_file_pattern
    plain = F.mapping("appointments", load_mode: :absent, file_pattern: :absent)
    assert_raises(ArgumentError) { folder(mappings: [ plain ]) }
  end

  def test_rejects_two_mappings_with_one_name
    other = F.mapping("appointments", load_mode: "replace", file_pattern: "appts_{period}.csv")
    assert_raises(ArgumentError) { folder(mappings: [ appointments, other ]) }
  end

  def test_rejects_a_source_not_on_the_report_extract_channel
    error = assert_raises(ArgumentError) { folder(source: F::PRIMARY_SOURCE) }
    assert_match(/report_extract/, error.message)
  end

  def test_ledger_defaults_to_empty
    week(W1, "2027-01-04")
    run = run_folder

    assert_equal [ [ "appointments", W1 ] ], ledger_files(run.ledger)
    assert_status(run.log, W1, :loaded)
  end

  # --- run basics -------------------------------------------------------

  def test_an_empty_folder_runs_and_finds_nothing
    run = run_folder

    assert_equal [], run.log.found
    assert_equal [], run.log.entries
    assert_equal [], run.each_resource.to_a
    assert_equal [], run.ledger.entries
    assert_equal "found 0, loaded 0, skipped 0, failed 0", run.log.to_s.lines.first.chomp
  end

  def test_run_exposes_its_source
    assert_equal F::SOURCE, run_folder.source
  end

  def test_new_weekly_files_load_and_enter_the_ledger
    path1 = week(W1, "2027-01-04", patients: %w[pt-0001 pt-0002])
    path2 = week(W2, "2027-01-11", patients: %w[pt-0003])
    run = run_folder

    assert_equal [ W1, W2 ], run.log.loaded.sort
    assert_equal [ W1, W2 ], run.log.active("appointments")
    assert_equal(
      [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-04" ], [ "Patient/pt-0003", "2027-01-11" ] ],
      F.encounter_visits(run.each_resource.to_a)
    )

    entries = run.ledger.entries.sort_by(&:file)
    assert_equal [ W1, W2 ], entries.map(&:file)
    assert_equal %w[appointments appointments], entries.map(&:mapping)
    assert_equal [ File.size(path1), File.size(path2) ], entries.map(&:size)
    assert_equal [ F.sha256(path1), F.sha256(path2) ], entries.map(&:sha256)
    assert_equal [ Date.new(2027, 1, 4), Date.new(2027, 1, 11) ], entries.map(&:period)
  end

  def test_each_resource_without_a_block_is_an_enumerator
    week(W1, "2027-01-04")
    run = run_folder

    assert_kind_of Enumerator, run.each_resource
    yielded = []
    run.each_resource { |resource| yielded << resource }
    assert_equal run.each_resource.to_a, yielded
    assert_equal [ W1 ], F.extracts(yielded)
  end

  def test_resources_carry_the_source_and_each_files_lineage
    week(W1, "2027-01-04")
    week(W2, "2027-01-11")
    resources = run_folder.each_resource.to_a

    assert_equal [ W1, W2 ], F.extracts(resources)
    resources.each do |resource|
      assert_equal "urn:lakeraven:source:folder-reports-a", resource.dig("meta", "source")
      assert_equal "appointments", Rook::Ingest::TabularFeed.lineage(resource)[:mapping]
    end
  end

  def test_the_preamble_rows_of_a_mapping_apply_to_its_files
    banner_mapping = F.mapping("encounters", load_mode: "append", preamble_rows: 1)
    F.write_week(@dir, "encounters_2027-01-04.csv", "2027-01-04", patients: %w[pt-0001], banner: [ [ "Weekly report" ] ])
    run = run_folder(mappings: [ banner_mapping ])

    assert_status(run.log, "encounters_2027-01-04.csv", :loaded)
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ] ], F.encounter_visits(run.each_resource.to_a)
  end

  def test_files_are_read_directly_in_the_folder_without_recursion
    FileUtils.mkdir_p(File.join(@dir, "archive"))
    F.write_week(File.join(@dir, "archive"), W1, "2027-01-04")
    run = run_folder

    assert_equal [], run.log.loaded
    assert_equal [], run.each_resource.to_a
    refute_includes run.log.found, W1
  end

  # --- matching ---------------------------------------------------------

  def test_an_entry_matching_no_mapping_is_skipped
    week(W1, "2027-01-04")
    F.write_file(@dir, "notes.txt", "weekly notes\n")
    F.write_file(@dir, ".DS_Store", "x")
    F.write_file(@dir, "appointments_2027-02-30.csv", F.csv_text([ F.row("pt-0001", "2027-02-01") ]))
    F.write_file(@dir, "Appointments_2027-01-11.csv", F.csv_text([ F.row("pt-0001", "2027-01-11") ]))
    run = run_folder

    %w[notes.txt .DS_Store appointments_2027-02-30.csv Appointments_2027-01-11.csv].each do |name|
      entry = assert_status(run.log, name, :skipped, "matches no mapping")
      assert_nil entry.mapping
    end
    assert_equal [ W1 ], run.log.loaded
    assert_equal [ W1 ], F.extracts(run.each_resource.to_a)
  end

  def test_an_entry_matching_two_mappings_fails
    first = F.mapping("site_a", load_mode: "append", file_pattern: "report_{period}.csv")
    second = F.mapping("site_b", load_mode: "append", file_pattern: "report_{period}.csv")
    F.write_week(@dir, "report_2027-01-04.csv", "2027-01-04")
    run = run_folder(mappings: [ first, second ])

    assert_status(run.log, "report_2027-01-04.csv", :failed, "more than one mapping")
    assert_equal [], run.each_resource.to_a
    assert_equal [], run.ledger.entries
  end

  def test_a_matching_directory_is_not_a_regular_file
    week(W1, "2027-01-04")
    FileUtils.mkdir_p(File.join(@dir, W2))
    run = run_folder

    entry = assert_status(run.log, W2, :failed, "not a regular file")
    assert_equal "appointments", entry.mapping
    assert_equal [ [ "appointments", W1 ] ], ledger_files(run.ledger)
    assert_equal [ W1 ], F.extracts(run.each_resource.to_a)
  end

  def test_a_matching_symlink_is_never_followed
    Dir.mktmpdir("folder_source_outside") do |outside|
      target = F.write_week(outside, "target.csv", "2027-01-11", patients: %w[pt-0042])
      File.symlink(target, File.join(@dir, W2))
      File.symlink(outside, File.join(@dir, W3))
      run = run_folder

      assert_status(run.log, W2, :failed, "not a regular file")
      assert_status(run.log, W3, :failed, "not a regular file")
      assert_equal [], run.each_resource.to_a
      assert_equal [], run.ledger.entries
    end
  end

  # --- idempotence ------------------------------------------------------

  def test_a_file_already_loaded_is_skipped_but_stays_active
    week(W1, "2027-01-04", patients: %w[pt-0001 pt-0002])
    first = run_folder
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :skipped, "already loaded")
    assert_equal [], second.log.loaded
    assert_equal [ W1 ], second.log.active("appointments")
    assert_equal first.ledger.to_h, second.ledger.to_h
    assert_equal F.encounter_visits(first.each_resource.to_a), F.encounter_visits(second.each_resource.to_a)
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-04" ] ],
      F.encounter_visits(second.each_resource.to_a)
  end

  def test_a_file_changed_after_it_loaded_fails_and_keeps_its_ledger_entry
    path = week(W1, "2027-01-04", patients: %w[pt-0001])
    week(W2, "2027-01-11", patients: %w[pt-0003])
    first = run_folder
    original = first.ledger.entries.find { |entry| entry.file == W1 }
    File.binwrite(path, File.binread(path).sub("pt-0001", "pt-0002"))
    assert_equal original.size, File.size(path)

    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :failed, "changed after it loaded")
    assert_equal [ W2 ], F.extracts(second.each_resource.to_a)
    patients = F.encounter_visits(second.each_resource.to_a).map(&:first)
    refute_includes patients, "Patient/pt-0001"
    refute_includes patients, "Patient/pt-0002"
    assert_equal original, second.ledger.entries.find { |entry| entry.file == W1 }
    assert_equal first.ledger.to_h, second.ledger.to_h
    refute_includes second.log.active("appointments"), W1
  end

  def test_a_file_whose_size_changed_after_it_loaded_fails
    path = week(W1, "2027-01-04")
    first = run_folder
    File.binwrite(path, F.csv_text([ F.row("pt-0001", "2027-01-04"), F.row("pt-0005", "2027-01-04") ]))
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :failed, "changed after it loaded")
    assert_equal [], second.each_resource.to_a
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_a_ledger_file_no_longer_in_the_folder_fails_and_keeps_its_entry
    path = week(W1, "2027-01-04")
    first = run_folder
    File.delete(path)
    week(W2, "2027-01-11", patients: %w[pt-0003])
    second = run_folder(ledger: first.ledger)

    entry = assert_status(second.log, W1, :failed, "no longer in the folder")
    assert_equal "appointments", entry.mapping
    assert_status(second.log, W2, :loaded)
    assert_equal [ W2 ], F.extracts(second.each_resource.to_a)
    assert_equal [ [ "appointments", W1 ], [ "appointments", W2 ] ], ledger_files(second.ledger)
  end

  # --- validation fails closed -------------------------------------------

  def test_a_file_that_fails_its_mapping_loads_nothing_and_names_the_column
    week(W1, "2027-01-04", patients: %w[pt-0001])
    missing_column_file(W2, "2027-01-11")
    run = run_folder

    entry = assert_status(run.log, W2, :failed)
    assert_includes entry.reason, W2
    assert_includes entry.reason, "visit_date"
    assert_includes entry.reason, "missing"
    refute_includes entry.reason, "pt-0009"
    assert_equal [ W1 ], F.extracts(run.each_resource.to_a)
    assert_equal [ [ "appointments", W1 ] ], ledger_files(run.ledger)
    refute_includes run.log.active("appointments"), W2
  end

  def test_a_rejected_cell_names_the_file_column_and_row
    F.write_file(@dir, W1, F.csv_text([ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "13/45/2027") ]))
    run = run_folder

    entry = assert_status(run.log, W1, :failed)
    assert_includes entry.reason, W1
    assert_includes entry.reason, "visit_date"
    assert_match(/\brow 2\b/, entry.reason)
    refute_includes entry.reason, "13/45/2027"
    assert_equal [], run.each_resource.to_a
    assert_equal [], run.ledger.entries
  end

  def test_an_unreadable_file_fails_as_could_not_read
    F.write_file(@dir, W1, F.csv_text([ F.row("pt-0001", "2027-01-04") ]).chomp)
    run = run_folder

    assert_status(run.log, W1, :failed, "could not read #{W1}")
    assert_equal [], run.each_resource.to_a
    assert_equal [], run.ledger.entries
  end

  def test_a_file_that_changes_while_loading_fails
    path = week(W1, "2027-01-04", patients: %w[pt-0001])
    original_new = Rook::Ingest::TabularFeed.method(:new)
    tamper = lambda do |**kwargs|
      File.binwrite(path, F.csv_text([ F.row("pt-0002", "2027-01-04"), F.row("pt-0003", "2027-01-04") ]))
      original_new.call(**kwargs)
    end
    run = Rook::Ingest::TabularFeed.stub(:new, tamper) { run_folder }

    assert_status(run.log, W1, :failed, "changed while loading")
    assert_equal [], run.each_resource.to_a
    assert_equal [], run.ledger.entries
  end

  def test_a_new_file_with_the_same_content_as_another_in_the_run_fails
    path = week(W1, "2027-01-04", patients: %w[pt-0001])
    F.write_file(@dir, W2, File.binread(path))
    run = run_folder

    assert_status(run.log, W1, :loaded)
    assert_status(run.log, W2, :failed, "same content as")
    assert_equal [ W1 ], F.extracts(run.each_resource.to_a)
    assert_equal [ [ "appointments", W1 ] ], ledger_files(run.ledger)
  end

  def test_a_new_file_with_the_same_content_as_a_ledger_file_fails
    path = week(W1, "2027-01-04", patients: %w[pt-0001])
    first = run_folder
    F.write_file(@dir, W2, File.binread(path))
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :skipped, "already loaded")
    assert_status(second.log, W2, :failed, "same content as")
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  # --- append mode ------------------------------------------------------

  def test_append_keeps_every_period_across_runs
    week(W1, "2027-01-04", patients: %w[pt-0001])
    first = run_folder
    week(W2, "2027-01-11", patients: %w[pt-0002])
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :skipped, "already loaded")
    assert_status(second.log, W2, :loaded)
    assert_equal [ W1, W2 ], second.log.active("appointments")
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-11" ] ],
      F.encounter_visits(second.each_resource.to_a)
    assert_equal [ [ "appointments", W1 ], [ "appointments", W2 ] ], ledger_files(second.ledger)
    assert_equal [], second.log.missing_periods
  end

  def test_a_period_that_overlaps_an_active_week_fails
    week(W1, "2027-01-04")
    first = run_folder
    week("appointments_2027-01-07.csv", "2027-01-07", patients: %w[pt-0002])
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, "appointments_2027-01-07.csv", :failed, "overlaps")
    assert_equal [ W1 ], F.extracts(second.each_resource.to_a)
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_an_overlapping_period_in_the_same_run_fails
    week(W1, "2027-01-04")
    week("appointments_2027-01-08.csv", "2027-01-08", patients: %w[pt-0002])
    run = run_folder

    assert_status(run.log, W1, :loaded)
    assert_status(run.log, "appointments_2027-01-08.csv", :failed, "overlaps")
    assert_equal [ [ "appointments", W1 ] ], ledger_files(run.ledger)
  end

  def test_a_gap_between_weeks_is_reported_as_missing
    week(W1, "2027-01-04")
    week(W4, "2027-01-25", patients: %w[pt-0002])
    run = run_folder

    assert_equal(
      [ { mapping: "appointments", period: Date.new(2027, 1, 11) },
        { mapping: "appointments", period: Date.new(2027, 1, 18) } ],
      run.log.missing_periods
    )
    assert_includes run.log.to_s, "missing week 2027-01-11"
    assert_includes run.log.to_s, "missing week 2027-01-18"
    refute_includes run.log.to_s, "missing week 2027-01-04"
    refute_includes run.log.to_s, "missing week 2027-01-25"
  end

  def test_a_failed_week_leaves_a_gap
    week(W1, "2027-01-04")
    missing_column_file(W2, "2027-01-11")
    week(W3, "2027-01-18", patients: %w[pt-0002])
    run = run_folder

    assert_status(run.log, W2, :failed)
    assert_equal [ { mapping: "appointments", period: Date.new(2027, 1, 11) } ], run.log.missing_periods
  end

  def test_a_ledger_week_no_longer_in_the_folder_leaves_a_gap
    week(W1, "2027-01-04")
    path = week(W2, "2027-01-11", patients: %w[pt-0002])
    week(W3, "2027-01-18", patients: %w[pt-0003])
    first = run_folder
    File.delete(path)
    second = run_folder(ledger: first.ledger)

    assert_equal [ { mapping: "appointments", period: Date.new(2027, 1, 11) } ], second.log.missing_periods
  end

  # --- replace mode -----------------------------------------------------

  def test_a_newer_snapshot_replaces_the_previous_one
    week(P1, "2027-01-04", patients: %w[pt-0001])
    first = run_folder(mappings: [ patients ])
    week(P2, "2027-01-11", patients: %w[pt-0002 pt-0003])
    second = run_folder(mappings: [ patients ], ledger: first.ledger)

    assert_status(second.log, P2, :loaded)
    assert_equal [ P2 ], second.log.active("patients")
    assert_equal [ [ "Patient/pt-0002", "2027-01-11" ], [ "Patient/pt-0003", "2027-01-11" ] ],
      F.encounter_visits(second.each_resource.to_a)
    assert_equal [ [ "patients", P1 ], [ "patients", P2 ] ], ledger_files(second.ledger)
    assert File.exist?(File.join(@dir, P1))
  end

  def test_two_new_snapshots_in_one_run_leave_only_the_newest_active
    week(P2, "2027-01-11", patients: %w[pt-0002])
    week(P1, "2027-01-04", patients: %w[pt-0001])
    run = run_folder(mappings: [ patients ])

    assert_equal [ P2 ], run.log.active("patients")
    assert_equal [ [ "Patient/pt-0002", "2027-01-11" ] ], F.encounter_visits(run.each_resource.to_a)
  end

  def test_an_older_snapshot_is_superseded_and_not_validated
    week(P2, "2027-01-11", patients: %w[pt-0002])
    first = run_folder(mappings: [ patients ])
    missing_column_file(P1, "2027-01-04")
    second = run_folder(mappings: [ patients ], ledger: first.ledger)

    assert_status(second.log, P1, :skipped, "superseded")
    assert_equal [ P2 ], second.log.active("patients")
    assert_equal [ P2 ], F.extracts(second.each_resource.to_a)
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_a_newer_snapshot_that_fails_leaves_the_previous_one_active
    week(P1, "2027-01-04", patients: %w[pt-0001])
    first = run_folder(mappings: [ patients ])
    missing_column_file(P2, "2027-01-11")
    second = run_folder(mappings: [ patients ], ledger: first.ledger)

    assert_status(second.log, P2, :failed, "visit_date")
    assert_equal [ P1 ], second.log.active("patients")
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ] ], F.encounter_visits(second.each_resource.to_a)
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_replace_mode_reports_no_missing_periods
    week(P1, "2027-01-04")
    first = run_folder(mappings: [ patients ])
    week("patients_2027-02-01.csv", "2027-02-01", patients: %w[pt-0002])
    second = run_folder(mappings: [ patients ], ledger: first.ledger)

    assert_equal [], second.log.missing_periods
    assert_equal [ "patients_2027-02-01.csv" ], second.log.active("patients")
  end

  # --- ledger immutability and order -------------------------------------

  def test_the_input_ledger_is_never_mutated
    week(W1, "2027-01-04")
    first = run_folder
    before = first.ledger.to_h
    week(W2, "2027-01-11", patients: %w[pt-0002])
    second = run_folder(ledger: first.ledger)

    assert_equal before, first.ledger.to_h
    refute_same first.ledger, second.ledger
    assert_equal [ [ "appointments", W1 ], [ "appointments", W2 ] ], ledger_files(second.ledger)
  end

  def test_processing_order_is_by_mapping_name_then_period
    week(P1, "2027-01-04", patients: %w[pt-0005])
    week(W2, "2027-01-11", patients: %w[pt-0002])
    week(W1, "2027-01-04", patients: %w[pt-0001])
    run = run_folder(mappings: [ patients, appointments ])

    matched = run.log.entries.reject { |entry| entry.mapping.nil? }.map(&:file)
    assert_equal [ W1, W2, P1 ], matched
    assert_equal run.log.to_s, run_folder(mappings: [ appointments, patients ]).log.to_s
  end

  # --- read-only --------------------------------------------------------

  def test_the_folder_is_never_changed
    week(W1, "2027-01-04")
    missing_column_file(W2, "2027-01-11")
    week(P1, "2027-01-04", patients: %w[pt-0005])
    F.write_file(@dir, "notes.txt", "weekly notes\n")
    F.write_file(@dir, ".hidden", "x")
    FileUtils.mkdir_p(File.join(@dir, "archive"))
    F.write_week(File.join(@dir, "archive"), W3, "2027-01-18")
    File.utime(Time.at(1_800_000_000), Time.at(1_800_000_000), File.join(@dir, W1))
    before = F.snapshot(@dir)

    run = run_folder(mappings: [ appointments, patients ])

    assert_equal before, F.snapshot(@dir)
    assert_equal [ W1, P1 ], run.log.loaded.sort
    assert_status(run.log, W2, :failed)
  end

  def test_a_read_only_folder_still_runs
    week(W1, "2027-01-04")
    week(W2, "2027-01-11", patients: %w[pt-0002])
    Dir.children(@dir).each { |name| File.chmod(0o444, File.join(@dir, name)) }
    File.chmod(0o555, @dir)
    before = F.snapshot(@dir)

    run = run_folder

    assert_equal [ W1, W2 ], run.log.loaded.sort
    assert_equal [ W1, W2 ], F.extracts(run.each_resource.to_a)
    assert_equal before, F.snapshot(@dir)
  end

  # --- end to end -------------------------------------------------------

  def test_a_run_is_a_feed_for_ingest_load
    week(W1, "2027-01-04", patients: %w[pt-0001 pt-0002])
    week(W2, "2027-01-11", patients: %w[pt-0003])
    week(P1, "2027-01-04", patients: %w[pt-0004])
    run = run_folder(mappings: [ appointments, patients ])

    resources = Rook::Ingest.load(run)

    assert_equal(
      [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-04" ],
        [ "Patient/pt-0003", "2027-01-11" ], [ "Patient/pt-0004", "2027-01-04" ] ],
      F.encounter_visits(resources)
    )
    assert_equal 4, resources.count { |resource| resource["resourceType"] == "Condition" }
    assert_equal [ W1, W2, P1 ], F.extracts(resources)
    resources.each { |resource| assert_equal "urn:lakeraven:source:folder-reports-a", resource.dig("meta", "source") }
    assert_equal resources.size, resources.map { |resource| [ resource["resourceType"], resource["id"] ] }.uniq.size
  end

  # --- weekly grid (append) ----------------------------------------------

  OFF_GRID = "overlaps or is off the weekly grid"

  def test_a_new_period_three_days_after_a_ledger_week_is_off_the_grid
    week(W1, "2027-01-04")
    first = run_folder
    week("appointments_2027-01-07.csv", "2027-01-07", patients: %w[pt-0002])
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, "appointments_2027-01-07.csv", :failed, OFF_GRID)
    assert_equal [ W1 ], F.extracts(second.each_resource.to_a)
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_a_period_eleven_days_after_another_in_one_run_is_off_the_grid
    week(W1, "2027-01-04")
    week("appointments_2027-01-15.csv", "2027-01-15", patients: %w[pt-0002])
    run = run_folder

    assert_status(run.log, W1, :loaded)
    assert_status(run.log, "appointments_2027-01-15.csv", :failed, OFF_GRID)
    assert_equal [ W1 ], F.extracts(run.each_resource.to_a)
    assert_equal [ [ "appointments", W1 ] ], ledger_files(run.ledger)
    assert_equal [ W1 ], run.log.active("appointments")
  end

  def test_a_period_thirteen_days_after_another_is_off_the_grid
    week(W1, "2027-01-04")
    week("appointments_2027-01-17.csv", "2027-01-17", patients: %w[pt-0002])
    run = run_folder

    assert_status(run.log, "appointments_2027-01-17.csv", :failed, OFF_GRID)
    assert_equal [ W1 ], F.extracts(run.each_resource.to_a)
  end

  def test_a_deleted_ledger_week_still_anchors_the_grid
    path = week(W1, "2027-01-04")
    first = run_folder
    File.delete(path)
    week("appointments_2027-01-07.csv", "2027-01-07", patients: %w[pt-0002])
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :failed, "no longer in the folder")
    assert_status(second.log, "appointments_2027-01-07.csv", :failed, OFF_GRID)
    assert_equal [], second.each_resource.to_a
    assert_equal first.ledger.to_h, second.ledger.to_h
    assert_equal [], second.log.active("appointments")
  end

  def test_a_changed_ledger_week_still_anchors_the_grid
    path = week(W1, "2027-01-04")
    first = run_folder
    File.binwrite(path, File.binread(path).sub("pt-0001", "pt-0003"))
    week("appointments_2027-01-06.csv", "2027-01-06", patients: %w[pt-0002])
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :failed, "changed after it loaded")
    assert_status(second.log, "appointments_2027-01-06.csv", :failed, OFF_GRID)
    assert_equal [], second.each_resource.to_a
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_an_unreadable_ledger_week_still_anchors_the_grid
    path = week(W1, "2027-01-04")
    first = run_folder
    File.delete(path)
    FileUtils.mkdir_p(path)
    week("appointments_2027-01-07.csv", "2027-01-07", patients: %w[pt-0002])
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :failed, "not a regular file")
    assert_status(second.log, "appointments_2027-01-07.csv", :failed, OFF_GRID)
    assert_equal [], second.each_resource.to_a
  end

  def test_a_ledger_holding_two_entries_off_each_others_grid_fails_the_later
    [ [ "appointments_2027-01-08.csv", "2027-01-08" ], [ "appointments_2027-01-15.csv", "2027-01-15" ] ].each do |later, period|
      FileUtils.rm_f(Dir.glob(File.join(@dir, "*")))
      week(W1, "2027-01-04")
      week(later, period, patients: %w[pt-0002])
      ledger = F.ledger_of(
        F.ledger_entry(@dir, "appointments", W1, "2027-01-04"),
        F.ledger_entry(@dir, "appointments", later, period)
      )
      run = run_folder(ledger: ledger)

      assert_status(run.log, W1, :skipped, "already loaded")
      assert_status(run.log, later, :failed, OFF_GRID)
      assert_equal [ W1 ], F.extracts(run.each_resource.to_a)
      assert_equal [ W1 ], run.log.active("appointments")
      assert_equal ledger.to_h, run.ledger.to_h
    end
  end

  def test_missing_weeks_are_every_grid_week_without_an_active_file
    week(W1, "2027-01-04")
    week("appointments_2027-01-15.csv", "2027-01-15", patients: %w[pt-0002])
    week(W4, "2027-01-25", patients: %w[pt-0003])
    run = run_folder

    assert_status(run.log, "appointments_2027-01-15.csv", :failed, OFF_GRID)
    assert_equal [ W1, W4 ], run.log.active("appointments")
    assert_equal(
      [ { mapping: "appointments", period: Date.new(2027, 1, 11) },
        { mapping: "appointments", period: Date.new(2027, 1, 18) } ],
      run.log.missing_periods
    )
  end

  # --- one visit counted once ----------------------------------------------

  RESTATES = "restates a visit already loaded from"

  def test_a_visit_in_two_mappings_is_counted_once
    week(W1, "2027-01-04", patients: %w[pt-0001])
    week(P1, "2027-01-04", patients: %w[pt-0001])
    run = run_folder(mappings: [ patients, appointments ])

    assert_status(run.log, W1, :loaded)
    entry = assert_status(run.log, P1, :failed, "#{RESTATES} #{W1}")
    refute_includes entry.reason, "pt-0001"
    assert_equal [ [ "appointments", W1 ] ], ledger_files(run.ledger)
    assert_equal [], run.log.active("patients")
    assert_equal [ W1 ], F.extracts(run.each_resource.to_a)

    resources = Rook::Ingest.load(run)
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ] ], F.encounter_visits(resources)
  end

  def test_a_later_week_restating_an_earlier_visit_fails
    week(W1, "2027-01-04", patients: %w[pt-0001])
    F.write_file(@dir, W2, F.csv_text([ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "2027-01-11") ]))
    run = run_folder

    assert_status(run.log, W1, :loaded)
    entry = assert_status(run.log, W2, :failed, "#{RESTATES} #{W1}")
    refute_includes entry.reason, "pt-0001"
    refute_includes entry.reason, "pt-0002"
    assert_equal [ [ "appointments", W1 ] ], ledger_files(run.ledger)
    assert_equal [ W1 ], run.log.active("appointments")
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ] ], F.encounter_visits(run.each_resource.to_a)

    resources = Rook::Ingest.load(run)
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ] ], F.encounter_visits(resources)
  end

  def test_a_new_week_restating_a_ledger_visit_fails
    week(W1, "2027-01-04", patients: %w[pt-0001])
    first = run_folder
    F.write_file(@dir, W2, F.csv_text([ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "2027-01-11") ]))
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W1, :skipped, "already loaded")
    assert_status(second.log, W2, :failed, "#{RESTATES} #{W1}")
    assert_equal first.ledger.to_h, second.ledger.to_h
    assert_equal [ W1 ], F.extracts(second.each_resource.to_a)
    Rook::Ingest.load(second)
  end

  # --- ledger files win over new files --------------------------------------

  def test_a_new_earlier_week_restating_a_ledger_visit_fails_and_the_ledger_week_stays
    week(W2, "2027-01-11", patients: %w[pt-0001 pt-0002])
    first = run_folder
    F.write_file(@dir, W1, F.csv_text([ F.row("pt-0001", "2027-01-11") ]))
    second = run_folder(ledger: first.ledger)

    entry = assert_status(second.log, W1, :failed, "#{RESTATES} #{W2}")
    refute_includes entry.reason, "pt-0001"
    assert_status(second.log, W2, :skipped, "already loaded")
    assert_equal [ W2 ], second.log.active("appointments")
    assert_equal [ [ "Patient/pt-0001", "2027-01-11" ], [ "Patient/pt-0002", "2027-01-11" ] ],
      F.encounter_visits(second.each_resource.to_a)
    assert_equal [ W2 ], F.extracts(second.each_resource.to_a)
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_a_new_file_of_an_earlier_mapping_restating_a_ledger_snapshot_fails
    week(P1, "2027-01-04", patients: %w[pt-0001 pt-0002 pt-0003])
    first = run_folder(mappings: [ patients, appointments ])
    week(W1, "2027-01-04", patients: %w[pt-0001])
    second = run_folder(mappings: [ patients, appointments ], ledger: first.ledger)

    assert_status(second.log, W1, :failed, "#{RESTATES} #{P1}")
    assert_status(second.log, P1, :skipped, "already loaded")
    assert_equal [ P1 ], second.log.active("patients")
    assert_equal [], second.log.active("appointments")
    assert_equal(
      [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-04" ], [ "Patient/pt-0003", "2027-01-04" ] ],
      F.encounter_visits(second.each_resource.to_a)
    )
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_a_backfilled_week_restating_a_later_ledger_visit_fails_and_leaves_its_gap
    week(W1, "2027-01-04", patients: %w[pt-0001])
    week(W3, "2027-01-18", patients: %w[pt-0003])
    first = run_folder
    F.write_file(@dir, W2, F.csv_text([ F.row("pt-0003", "2027-01-18") ]))
    second = run_folder(ledger: first.ledger)

    assert_status(second.log, W2, :failed, "#{RESTATES} #{W3}")
    assert_status(second.log, W1, :skipped, "already loaded")
    assert_status(second.log, W3, :skipped, "already loaded")
    assert_equal [ W1, W3 ], second.log.active("appointments")
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0003", "2027-01-18" ] ],
      F.encounter_visits(second.each_resource.to_a)
    assert_equal [ { mapping: "appointments", period: Date.new(2027, 1, 11) } ], second.log.missing_periods
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  # --- replace never rolls back --------------------------------------------

  P3 = "patients_2027-01-18.csv"

  def test_a_newest_ledger_snapshot_with_a_wrong_period_still_supersedes_older_ones
    week(P1, "2027-01-04", patients: %w[pt-0001])
    week(P2, "2027-01-11", patients: %w[pt-0002])
    ledger = F.ledger_of(
      F.ledger_entry(@dir, "patients", P1, "2027-01-04"),
      F.ledger_entry(@dir, "patients", P2, "2027-01-12")
    )
    run = run_folder(mappings: [ patients ], ledger: ledger)

    assert_status(run.log, P2, :failed, "ledger period does not match the file name")
    assert_status(run.log, P1, :skipped, "superseded")
    assert_equal [], run.log.active("patients")
    assert_equal [], run.each_resource.to_a
    assert_equal ledger.to_h, run.ledger.to_h
  end

  def pts_mapping
    F.mapping("patients", load_mode: "replace", file_pattern: "pts_{period}.csv")
  end

  def test_a_newest_ledger_snapshot_no_longer_matching_its_pattern_still_supersedes_older_files
    week(P2, "2027-01-11", patients: %w[pt-0002])
    first = run_folder(mappings: [ patients ])
    week("pts_2027-01-04.csv", "2027-01-04", patients: %w[pt-0001])
    second = run_folder(mappings: [ pts_mapping ], ledger: first.ledger)

    assert_status(second.log, P2, :failed, "no longer matches the file pattern")
    assert_status(second.log, "pts_2027-01-04.csv", :skipped, "superseded")
    assert_equal [], second.log.active("patients")
    assert_equal [], second.each_resource.to_a
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  def test_a_snapshot_newer_than_a_ledger_snapshot_no_longer_matching_its_pattern_loads
    week(P2, "2027-01-11", patients: %w[pt-0002])
    first = run_folder(mappings: [ patients ])
    week("pts_2027-01-18.csv", "2027-01-18", patients: %w[pt-0003])
    second = run_folder(mappings: [ pts_mapping ], ledger: first.ledger)

    assert_status(second.log, P2, :failed, "no longer matches the file pattern")
    assert_status(second.log, "pts_2027-01-18.csv", :loaded)
    assert_equal [ "pts_2027-01-18.csv" ], second.log.active("patients")
  end

  # P1 then P2 loaded in two runs; the ledger holds both.
  def two_replace_runs
    week(P1, "2027-01-04", patients: %w[pt-0001])
    first = run_folder(mappings: [ patients ])
    path = week(P2, "2027-01-11", patients: %w[pt-0002])
    second = run_folder(mappings: [ patients ], ledger: first.ledger)
    assert_equal [ P2 ], second.log.active("patients")
    [ second.ledger, path ]
  end

  def test_a_missing_newest_snapshot_does_not_roll_back_to_an_older_one
    ledger, path = two_replace_runs
    File.delete(path)
    run = run_folder(mappings: [ patients ], ledger: ledger)

    assert_status(run.log, P2, :failed, "no longer in the folder")
    assert_status(run.log, P1, :skipped, "superseded")
    assert_equal [], run.log.active("patients")
    assert_equal [], run.each_resource.to_a
    assert_equal ledger.to_h, run.ledger.to_h
  end

  def test_a_changed_newest_snapshot_does_not_roll_back_to_an_older_one
    ledger, path = two_replace_runs
    File.binwrite(path, File.binread(path).sub("pt-0002", "pt-0004"))
    run = run_folder(mappings: [ patients ], ledger: ledger)

    assert_status(run.log, P2, :failed, "changed after it loaded")
    assert_status(run.log, P1, :skipped, "superseded")
    assert_equal [], run.log.active("patients")
    assert_equal [], run.each_resource.to_a
  end

  def test_a_new_snapshot_newer_than_a_failed_one_still_becomes_active
    ledger, path = two_replace_runs
    File.delete(path)
    week(P3, "2027-01-18", patients: %w[pt-0003])
    run = run_folder(mappings: [ patients ], ledger: ledger)

    assert_status(run.log, P3, :loaded)
    assert_equal [ P3 ], run.log.active("patients")
    assert_equal [ [ "Patient/pt-0003", "2027-01-18" ] ], F.encounter_visits(run.each_resource.to_a)
  end

  def test_an_older_file_never_in_the_ledger_does_not_load_when_the_newest_fails
    path = week(P2, "2027-01-11", patients: %w[pt-0002])
    first = run_folder(mappings: [ patients ])
    File.delete(path)
    week(P1, "2027-01-04", patients: %w[pt-0001])
    second = run_folder(mappings: [ patients ], ledger: first.ledger)

    assert_status(second.log, P2, :failed, "no longer in the folder")
    assert_status(second.log, P1, :skipped, "superseded")
    assert_equal [], second.log.active("patients")
    assert_equal [], second.each_resource.to_a
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  # --- a ledger file that no longer matches its pattern ---------------------

  def test_a_ledger_file_no_longer_matching_its_pattern_fails_once
    week(W1, "2027-01-04")
    first = run_folder
    renamed = F.mapping("appointments", load_mode: "append", file_pattern: "appts_{period}.csv")
    second = run_folder(mappings: [ renamed ], ledger: first.ledger)

    entries = second.log.entries.select { |entry| entry.file == W1 }
    assert_equal 1, entries.size, entries.inspect
    entry = entries.first
    assert_equal :failed, entry.status
    assert_equal "appointments", entry.mapping
    assert_includes entry.reason, "no longer matches the file pattern"
    refute_includes entry.reason, "no longer in the folder"
    refute_includes entry.reason, "matches no mapping"
    assert_equal [], second.each_resource.to_a
    assert_equal first.ledger.to_h, second.ledger.to_h
  end

  # --- ledger period must match the file name -------------------------------

  def test_a_hand_edited_ledger_period_fails_and_anchors_nothing
    week(W1, "2027-01-04", patients: %w[pt-0001])
    week(W2, "2027-01-11", patients: %w[pt-0002])
    week(W4, "2027-01-25", patients: %w[pt-0003])
    ledger = F.ledger_of(F.ledger_entry(@dir, "appointments", W1, "2027-01-08"))
    run = run_folder(ledger: ledger)

    assert_status(run.log, W1, :failed, "ledger period does not match the file name")
    assert_status(run.log, W2, :loaded)
    assert_status(run.log, W4, :loaded)
    assert_equal [ W2, W4 ], run.log.active("appointments")
    assert_equal [ W2, W4 ], F.extracts(run.each_resource.to_a)
    assert_equal [ { mapping: "appointments", period: Date.new(2027, 1, 18) } ], run.log.missing_periods
  end

  # --- ledger keys ----------------------------------------------------------

  def test_from_h_rejects_mixed_string_and_symbol_keys
    week(W1, "2027-01-04")
    entry = F.ledger_entry(@dir, "appointments", W1, "2027-01-04")
    [
      { "version" => 1, entries: [] },
      { version: 1, entries: [] },
      { "version" => 1, "entries" => [ entry.transform_keys(&:to_sym) ] },
      { "version" => 1, "entries" => [ entry.merge(file: W1).except("file") ] }
    ].each do |data|
      assert_raises(Rook::Ingest::InvalidLedgerError, data.inspect) { Rook::Ingest::LoadLedger.from_h(data) }
    end
  end

  # --- xlsx formula messages --------------------------------------------------

  def xlsx_formula_error(sheet_rows, preamble_rows)
    mapping = F.mapping("encounters", load_mode: :absent, file_pattern: :absent, preamble_rows: preamble_rows)
    path = File.join(@dir, "encounters.xlsx")
    File.binwrite(path, XlsxBuilder.workbook(sheets: [ XlsxBuilder.sheet("Report", sheet_rows) ]))
    yielded = []
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: F::SOURCE).each_resource { |r| yielded << r }
    end
    assert_empty yielded
    error
  end

  def test_an_xlsx_formula_under_a_data_cell_does_not_echo_it
    formula_row = [ XlsxBuilder.formula("\"pt-0002\"", cached: "pt-0002", type: "str"), "2027-01-04", "SITE-01", "E11.9", "ICD-10-CM" ]
    error = xlsx_formula_error([ F::HEADER, F.row("pt-0001", "2027-01-04"), formula_row ], 1)

    assert_equal "encounters.xlsx: row 1 holds a formula", error.message
    assert_nil error.column
    assert_equal 1, error.row
    refute_includes error.message, "pt-0001"
  end

  def test_an_xlsx_formula_in_a_preamble_row_is_named_as_such
    rows = [ [ XlsxBuilder.formula("TODAY()") ], F::HEADER, F.row("pt-0001", "2027-01-04") ]
    error = xlsx_formula_error(rows, 1)

    assert_includes error.message, "a preamble row holds a formula"
    assert_nil error.column
    assert_nil error.row
  end

  def test_an_xlsx_formula_row_is_numbered_from_the_header_after_two_preamble_rows
    formula_row = F.row("pt-0002", "2027-01-04")
    formula_row[3] = XlsxBuilder.formula("\"I10\"", cached: "I10", type: "str")
    rows = [ [ "Weekly report" ], [ "Run date" ], F::HEADER, F.row("pt-0001", "2027-01-04"), formula_row ]
    error = xlsx_formula_error(rows, 2)

    assert_equal "encounters.xlsx: column dx_code row 2 holds a formula", error.message
    assert_equal "dx_code", error.column
    assert_equal 2, error.row
  end
end
