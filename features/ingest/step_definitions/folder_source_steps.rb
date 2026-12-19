# frozen_string_literal: true

require "csv"
require "date"
require "digest"
require "fileutils"
require "tmpdir"

# rook#288: a folder of weekly report files loaded by declared load mode.
# Mapping fixtures live in test/fixtures/folder_source. Synthetic rows only.
module FolderSourceWorld
  FOLDER_MAPPINGS_DIR = File.expand_path("../../../test/fixtures/folder_source", __dir__)
  FOLDER_HEADER = %w[patient_id visit_date department_code dx_code dx_system].freeze

  def folder_assert(condition, message)
    raise "folder source assertion failed: #{message}" unless condition
  end

  def folder_report_source
    @folder_report_source ||= Rook::SourceDescriptor.new(id: "bdd-folder-reports", platform: :epic, channel: :report_extract)
  end

  def folder_mapping(name)
    Rook::Ingest::ReportMapping.load(File.join(FOLDER_MAPPINGS_DIR, "#{name}.yml"))
  end

  def folder_dir
    @folder_dir ||= Dir.mktmpdir("folder_source")
  end

  def folder_file_name(mapping, period)
    mapping.file_pattern.sub("{period}", period)
  end

  # A file for +mapping+ dated +period+, one visit per patient, with a banner
  # row when the mapping declares a preamble.
  def write_folder_file(mapping, period, patients, header: FOLDER_HEADER)
    name = folder_file_name(mapping, period)
    text = CSV.generate do |out|
      mapping.preamble_rows.times { |index| out << [ "Weekly #{mapping.name} report", "page #{index + 1}" ] }
      out << header
      patients.each do |patient|
        row = { "patient_id" => patient, "visit_date" => period, "department_code" => "SITE-01",
                "dx_code" => "E11.9", "dx_system" => "ICD-10-CM" }
        out << header.map { |column| row.fetch(column) }
      end
    end
    File.binwrite(File.join(folder_dir, name), text)
    name
  end

  def run_folder_source(mappings)
    options = { folder: folder_dir, mappings: mappings, source: folder_report_source }
    options[:ledger] = @folder_ledger if @folder_ledger
    @folder_run = Rook::Ingest::FolderSource.new(**options).run
    @folder_ledger = @folder_run.ledger
    @folder_resources = Rook::Ingest.load(@folder_run)
    @folder_run
  end

  def folder_log_entry(file)
    entry = @folder_run.log.entries.find { |candidate| candidate.file == file }
    folder_assert entry, "no run log entry for #{file}; log was:\n#{@folder_run.log}"
    entry
  end

  def folder_encounters(resources = @folder_resources)
    resources.select { |resource| resource["resourceType"] == "Encounter" }
  end

  def folder_visits(resources = @folder_resources)
    folder_encounters(resources).map { |enc| [ enc.dig("subject", "reference"), enc.dig("period", "start") ] }.sort
  end

  def folder_extracts(resources = @folder_resources)
    resources.map { |resource| Rook::Ingest::TabularFeed.lineage(resource)[:extract] }.uniq.sort
  end

  def folder_snapshot(dir)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).reject { |rel| File.basename(rel) == "." }.sort.to_h do |rel|
      path = File.join(dir, rel)
      stat = File.lstat(path)
      digest = stat.file? ? Digest::SHA256.file(path).hexdigest : nil
      [ rel, [ stat.ftype, stat.size, digest, stat.mtime.to_r, stat.mode ] ]
    end
  end
end

World(FolderSourceWorld)

After do
  FileUtils.remove_entry(@folder_dir) if @folder_dir && File.exist?(@folder_dir)
  FileUtils.remove_entry(@folder_log_dir) if @folder_log_dir && File.exist?(@folder_log_dir)
end

Given("a mapping {string} with load mode {string}") do |name, mode|
  @folder_mapping = folder_mapping(name)
  folder_assert @folder_mapping.name == name, "mapping name #{@folder_mapping.name.inspect} != #{name.inspect}"
  folder_assert @folder_mapping.load_mode == mode, "load mode #{@folder_mapping.load_mode.inspect} != #{mode.inspect}"
end

Given("week {string} is already loaded from the folder") do |week|
  @first_week_file = write_folder_file(@folder_mapping, week, %w[pt-0001 pt-0002])
  run_folder_source([ @folder_mapping ])
  folder_assert folder_log_entry(@first_week_file).status == :loaded,
    "expected #{@first_week_file} to load first; log was:\n#{@folder_run.log}"
  @first_week = week
end

When("the folder has the file for week {string}") do |week|
  @second_week_file = write_folder_file(@folder_mapping, week, %w[pt-0003])
  @second_week = week
  run_folder_source([ @folder_mapping ])
end

Then("both weeks are loaded and neither is duplicated") do
  folder_assert folder_log_entry(@second_week_file).status == :loaded, "#{@second_week_file} did not load"
  first = folder_log_entry(@first_week_file)
  folder_assert first.status == :skipped && first.reason.include?("already loaded"),
    "#{@first_week_file} should be skipped as already loaded, got #{first.status} #{first.reason}"
  folder_assert @folder_run.log.active(@folder_mapping.name) == [ @first_week_file, @second_week_file ].sort,
    "active files were #{@folder_run.log.active(@folder_mapping.name).inspect}"

  expected = [ [ "Patient/pt-0001", @first_week ], [ "Patient/pt-0002", @first_week ], [ "Patient/pt-0003", @second_week ] ]
  folder_assert folder_visits == expected, "expected visits #{expected.inspect}, got #{folder_visits.inspect}"

  files = @folder_ledger.entries.map(&:file)
  folder_assert files.sort == [ @first_week_file, @second_week_file ].sort, "ledger files were #{files.inspect}"
  folder_assert files.uniq.size == files.size, "ledger repeats a file: #{files.inspect}"
end

When("a newer {string} snapshot is in the folder and passes its mapping") do |name|
  folder_assert @folder_mapping.name == name, "scenario mapping is #{@folder_mapping.name.inspect}"
  @older_snapshot = write_folder_file(@folder_mapping, "2027-01-04", %w[pt-0001])
  run_folder_source([ @folder_mapping ])
  folder_assert folder_log_entry(@older_snapshot).status == :loaded, "older snapshot #{@older_snapshot} did not load"

  @newer_snapshot = write_folder_file(@folder_mapping, "2027-01-11", %w[pt-0002 pt-0003])
  run_folder_source([ @folder_mapping ])
  folder_assert folder_log_entry(@newer_snapshot).status == :loaded,
    "newer snapshot #{@newer_snapshot} did not pass its mapping: #{folder_log_entry(@newer_snapshot).reason}"
end

Then("only the newer snapshot is active") do
  active = @folder_run.log.active(@folder_mapping.name)
  folder_assert active == [ @newer_snapshot ], "active snapshots were #{active.inspect}"
  expected = [ [ "Patient/pt-0002", "2027-01-11" ], [ "Patient/pt-0003", "2027-01-11" ] ]
  folder_assert folder_visits == expected, "expected visits #{expected.inspect}, got #{folder_visits.inspect}"
  folder_assert folder_extracts == [ @newer_snapshot ], "resources came from #{folder_extracts.inspect}"
  folder_assert File.exist?(File.join(folder_dir, @older_snapshot)), "the older snapshot was removed from the folder"
end

Given("a mapping {string} that skips {int} preamble row(s)") do |name, count|
  @folder_mapping = folder_mapping(name)
  folder_assert @folder_mapping.preamble_rows == count,
    "preamble rows #{@folder_mapping.preamble_rows.inspect} != #{count}"
end

When("a file with a banner first row is in the folder") do
  folder_assert @folder_mapping.preamble_rows == 1, "the banner scenario needs a one-row preamble"
  @banner_file = write_folder_file(@folder_mapping, "2027-01-04", %w[pt-0001 pt-0002])
  first_line = File.read(File.join(folder_dir, @banner_file)).lines.first
  folder_assert first_line.start_with?("Weekly "), "the file's first row is not a banner: #{first_line.inspect}"
  run_folder_source([ @folder_mapping ])
end

Then("the file loads with its header taken from row 2") do
  entry = folder_log_entry(@banner_file)
  folder_assert entry.status == :loaded, "#{@banner_file} was #{entry.status}: #{entry.reason}"
  expected = [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-04" ] ]
  folder_assert folder_visits == expected, "expected visits #{expected.inspect}, got #{folder_visits.inspect}"
  rows = folder_encounters.map { |enc| Rook::Ingest::TabularFeed.lineage(enc)[:row] }.sort
  folder_assert rows == [ 1, 2 ], "data rows were #{rows.inspect}"
  folder_assert folder_extracts == [ @banner_file ], "resources came from #{folder_extracts.inspect}"
end

Given("weeks {string} and {string} are loaded for {string}") do |first, last, name|
  @folder_mapping = folder_mapping(name)
  @gap_files = [ write_folder_file(@folder_mapping, first, %w[pt-0001]), write_folder_file(@folder_mapping, last, %w[pt-0002]) ]
  run_folder_source([ @folder_mapping ])
  @gap_files.each do |file|
    folder_assert folder_log_entry(file).status == :loaded, "#{file} did not load"
  end
end

When("the run finishes") do
  run_folder_source([ @folder_mapping ])
  @gap_files.each do |file|
    folder_assert folder_log_entry(file).status == :skipped, "#{file} should be already loaded on the second run"
  end
end

Then("the run log reports week {string} as missing") do |week|
  expected = [ { mapping: @folder_mapping.name, period: Date.iso8601(week) } ]
  missing = @folder_run.log.missing_periods
  folder_assert missing == expected, "missing periods were #{missing.inspect}"
  text = @folder_run.log.to_s
  folder_assert text.include?("missing week #{week}"), "run log does not name the missing week:\n#{text}"
end

Given("a mapping {string} with a declared column {string}") do |name, column|
  @folder_mapping = folder_mapping(name)
  folder_assert @folder_mapping.columns.include?(column), "mapping #{name} does not declare #{column}"
end

When("a file without {string} is in the folder") do |column|
  @good_file = write_folder_file(@folder_mapping, "2027-01-04", %w[pt-0001])
  @bad_file = write_folder_file(@folder_mapping, "2027-01-11", %w[pt-0002], header: FolderSourceWorld::FOLDER_HEADER - [ column ])
  @missing_column = column
  run_folder_source([ @folder_mapping ])
end

Then("nothing from that file is loaded") do
  entry = folder_log_entry(@bad_file)
  folder_assert entry.status == :failed, "#{@bad_file} was #{entry.status}, not failed"
  folder_assert folder_extracts == [ @good_file ], "resources came from #{folder_extracts.inspect}"
  folder_assert folder_visits == [ [ "Patient/pt-0001", "2027-01-04" ] ], "visits were #{folder_visits.inspect}"
  folder_assert @folder_ledger.entries.none? { |ledger_entry| ledger_entry.file == @bad_file },
    "#{@bad_file} entered the ledger"
  folder_assert !@folder_run.log.active(@folder_mapping.name).include?(@bad_file), "#{@bad_file} is active"
end

Then("the run log names the file and the missing column") do
  entry = folder_log_entry(@bad_file)
  folder_assert entry.reason.include?(@bad_file), "reason does not name the file: #{entry.reason}"
  folder_assert entry.reason.include?(@missing_column), "reason does not name #{@missing_column}: #{entry.reason}"
  line = @folder_run.log.to_s.lines.find { |text| text.start_with?("failed #{@bad_file}:") }
  folder_assert line&.include?(@missing_column), "run log text has no failed line naming the column:\n#{@folder_run.log}"
  folder_assert !@folder_run.log.to_s.include?("pt-0002"), "run log echoes a data cell"
end

When("a run finishes") do
  appointments = folder_mapping("appointments")
  patients = folder_mapping("patients")
  encounters = folder_mapping("encounters")
  @expected_loaded = [
    write_folder_file(appointments, "2027-01-04", %w[pt-0001]),
    write_folder_file(patients, "2027-01-04", %w[pt-0002]),
    write_folder_file(encounters, "2027-01-04", %w[pt-0003])
  ]
  @expected_failed = write_folder_file(appointments, "2027-01-11", %w[pt-0004], header: FolderSourceWorld::FOLDER_HEADER - [ "visit_date" ])
  File.write(File.join(folder_dir, "notes.txt"), "weekly notes\n")
  FileUtils.mkdir_p(File.join(folder_dir, "archive"))
  File.write(File.join(folder_dir, "archive", "appointments_2026-12-28.csv"), "old\n")
  @folder_before = folder_snapshot(folder_dir)

  run_folder_source([ appointments, patients, encounters ])
  @folder_log_dir = Dir.mktmpdir("folder_source_log")
  @folder_run.log.write(File.join(@folder_log_dir, "run.log"))
end

Then("every file in the folder has its original name, location and content") do
  after = folder_snapshot(folder_dir)
  folder_assert after == @folder_before, "the folder changed:\nbefore #{@folder_before.inspect}\nafter  #{after.inspect}"
  loaded = @folder_run.log.loaded.sort
  folder_assert loaded == @expected_loaded.sort, "loaded #{loaded.inspect}, expected #{@expected_loaded.sort.inspect}"
  folder_assert folder_log_entry(@expected_failed).status == :failed, "#{@expected_failed} did not fail"
  written = File.read(File.join(@folder_log_dir, "run.log"))
  folder_assert written == @folder_run.log.to_s, "the run log written outside the folder differs from the log"
end
