# frozen_string_literal: true

require "csv"
require "fileutils"
require "tmpdir"

module EpicReportExtractWorld
  MAPPINGS_DIR = File.expand_path("../../../etc/report_mappings", __dir__)

  def report_source
    @report_source ||= Rook::SourceDescriptor.new(id: "bdd-epic-reports", platform: :epic, channel: :report_extract)
  end

  def epic_assert(condition, message)
    raise "epic report extract assertion failed: #{message}" unless condition
  end

  def mapping_path(name)
    File.join(MAPPINGS_DIR, "#{name}.yml")
  end

  def extract_path
    File.join(@scenario_dir, "encounters.csv")
  end

  def matching_row(overrides = {})
    values = {
      "patient_id" => "pt-0001",
      "visit_date" => "2025-06-01",
      "department_code" => "SITE-01",
      "dx_code" => "E11.9",
      "dx_system" => "ICD-10-CM"
    }.merge(overrides.transform_keys(&:to_s))
    %w[patient_id visit_date department_code dx_code dx_system].map { |c| values[c] }
  end

  def write_extract(headers, rows)
    csv = CSV.generate do |out|
      out << headers
      rows.each { |row| out << row }
    end
    File.write(extract_path, csv)
  end

  def load_scenario_extract(mapping_name)
    @load_error = nil
    @loaded_resources = nil
    mapping = Rook::Ingest::ReportMapping.load(mapping_path(mapping_name))
    feed = Rook::Ingest::TabularFeed.new(path: extract_path, mapping: mapping, source: report_source)
    @loaded_resources = Rook::Ingest.load(feed)
  rescue StandardError => e
    @load_error = e
    @loaded_resources = nil
  end
end

World(EpicReportExtractWorld)

Before do
  @scenario_dir = Dir.mktmpdir("epic_report_extract")
  @loaded_resources = nil
  @load_error = nil
end

After do
  FileUtils.remove_entry(@scenario_dir) if @scenario_dir && Dir.exist?(@scenario_dir)
end

Given("a report mapping {string} version {string} with columns") do |name, version, table|
  path = mapping_path(name)
  epic_assert File.file?(path), "expected reference mapping at #{path}"
  mapping = Rook::Ingest::ReportMapping.load(path)
  epic_assert mapping.name == name, "mapping name #{mapping.name.inspect} != #{name.inspect}"
  epic_assert mapping.version == version, "mapping version #{mapping.version.inspect} != #{version.inspect}"

  expected = table.hashes.map { |row| [ row["column"], row["type"] ] }
  actual = mapping.columns.map { |col| [ col, mapping.column_type(col) ] }
  epic_assert actual == expected, "expected columns #{expected.inspect}, got #{actual.inspect}"

  encounter = mapping.resources.find { |spec| spec.kind == "encounter" }
  epic_assert encounter, "mapping #{name.inspect} has no encounter resource"
  expected_key = %w[patient_id visit_date department_code]
  epic_assert encounter.key == expected_key,
    "expected encounter key #{expected_key.inspect}, got #{encounter.key.inspect}"
end

Given("synthetic patients only") do
  # Marker: scenarios use invented ids such as pt-0001 only.
end

Given(%(an extract {string} with two rows for patient {string} on {string} in department {string} and codes {string} and {string})) do |filename, patient, visit_date, department, code_one, code_two|
  epic_assert filename == "encounters.csv", "scenario filename must be encounters.csv, got #{filename.inspect}"
  headers = %w[patient_id visit_date department_code dx_code dx_system]
  rows = [
    matching_row("patient_id" => patient, "visit_date" => visit_date, "department_code" => department,
                 "dx_code" => code_one),
    matching_row("patient_id" => patient, "visit_date" => visit_date, "department_code" => department,
                 "dx_code" => code_two)
  ]
  write_extract(headers, rows)
end

Given(%(an extract {string} with duplicate diagnosis rows on the same visit)) do |filename|
  epic_assert filename == "encounters.csv", "scenario filename must be encounters.csv, got #{filename.inspect}"
  headers = %w[patient_id visit_date department_code dx_code dx_system]
  row = matching_row("patient_id" => "pt-0001", "visit_date" => "2025-01-05", "department_code" => "D1")
  write_extract(headers, [ row, row ])
end

Given("an extract {string} with {int} rows that match the mapping") do |filename, count|
  epic_assert filename == "encounters.csv", "scenario filename must be encounters.csv, got #{filename.inspect}"
  headers = %w[patient_id visit_date department_code dx_code dx_system]
  rows = count.times.map do |index|
    matching_row(
      "patient_id" => format("pt-%04d", index + 1),
      "visit_date" => format("2025-%02d-01", index + 1)
    )
  end
  write_extract(headers, rows)
end

Given("an extract {string} with {int} row that matches the mapping") do |filename, count|
  step %(an extract "#{filename}" with #{count} rows that match the mapping)
end

Given(%(an extract {string} whose column {string} is named {string})) do |filename, logical_name, header_label|
  epic_assert filename == "encounters.csv", "scenario filename must be encounters.csv, got #{filename.inspect}"
  headers = %w[patient_id visit_date department_code dx_code dx_system].map do |col|
    col == logical_name ? header_label : col
  end
  write_extract(headers, [ matching_row ])
end

Given(%(an extract {string} whose row {int} has visit_date {string})) do |filename, row_number, bad_date|
  epic_assert filename == "encounters.csv", "scenario filename must be encounters.csv, got #{filename.inspect}"
  headers = %w[patient_id visit_date department_code dx_code dx_system]
  rows = [
    matching_row("visit_date" => "2025-01-01"),
    matching_row("visit_date" => bad_date),
    matching_row("visit_date" => "2025-03-01")
  ]
  write_extract(headers, rows)
  epic_assert row_number == 2, "scenario is built for row 2, got row #{row_number}"
end

Given(%(an extract {string} whose row {int} has dx_system {string})) do |filename, row_number, bad_system|
  epic_assert filename == "encounters.csv", "scenario filename must be encounters.csv, got #{filename.inspect}"
  headers = %w[patient_id visit_date department_code dx_code dx_system]
  rows = [ matching_row("dx_system" => bad_system) ]
  write_extract(headers, rows)
  epic_assert row_number == 1, "scenario is built for row 1, got row #{row_number}"
end

Given(%(an extract {string} whose row {int} department_code contains an invisible character)) do |filename, row_number|
  epic_assert filename == "encounters.csv", "scenario filename must be encounters.csv, got #{filename.inspect}"
  headers = %w[patient_id visit_date department_code dx_code dx_system]
  rows = [
    matching_row("department_code" => "D1"),
    matching_row("patient_id" => "pt-0002", "department_code" => "D1\u200B")
  ]
  write_extract(headers, rows)
  epic_assert row_number == 2, "scenario is built for row 2, got row #{row_number}"
end

Given(%(an extract {string} that cannot be read)) do |filename|
  epic_assert filename == "encounters.csv", "scenario filename must be encounters.csv, got #{filename.inspect}"
  FileUtils.mkdir_p(File.dirname(extract_path))
  File.binwrite(extract_path, "\xFF\xFE\x00")
end

When(%(the extract is loaded with mapping {string})) do |mapping_name|
  load_scenario_extract(mapping_name)
end

Then(%(Rook holds {int} Condition resources from source platform {string})) do |count, platform|
  epic_assert @load_error.nil?, "load failed: #{@load_error&.message}"
  conditions = @loaded_resources.select { |r| r["resourceType"] == "Condition" }
  epic_assert conditions.size == count, "expected #{count} Conditions, got #{conditions.size}"
  epic_assert conditions.all? { |r| Rook::Ingest.source_id(r) == report_source.id },
    "conditions must carry the report-extract source id"
  epic_assert report_source.platform.to_s == platform,
    "expected platform #{platform.inspect}, source is #{report_source.platform.inspect}"
end

Then(%(the load is rejected naming row {int} with a duplicate diagnosis)) do |row|
  error = @load_error
  epic_assert error.is_a?(Rook::Ingest::ExtractRejectedError), "expected ExtractRejectedError, got #{error.class}"
  epic_assert error.row == row, "expected row #{row}, got #{error.row.inspect}"
  epic_assert error.message.include?("row #{row}"), "message must name row #{row}: #{error.message}"
  epic_assert error.message.include?("duplicate"), "message must name duplicate: #{error.message}"
end

Then(%(Rook holds {int} Encounter resources from source platform {string})) do |count, platform|
  epic_assert @load_error.nil?, "load failed: #{@load_error&.message}"
  encounters = @loaded_resources.select { |r| r["resourceType"] == "Encounter" }
  epic_assert encounters.size == count, "expected #{count} Encounters, got #{encounters.size}"
  epic_assert encounters.all? { |r| Rook::Ingest.source_id(r) == report_source.id },
    "encounters must carry the report-extract source id"
  epic_assert report_source.platform.to_s == platform,
    "expected platform #{platform.inspect}, source is #{report_source.platform.inspect}"
end

Then(%(each Encounter records extract {string} and its row number)) do |basename|
  encounters = @loaded_resources.select { |r| r["resourceType"] == "Encounter" }
  rows = encounters.map { |r| Rook::Ingest::TabularFeed.lineage(r)[:row] }.sort
  epic_assert encounters.all? { |r| Rook::Ingest::TabularFeed.lineage(r)[:extract] == basename },
    "every Encounter must record extract #{basename.inspect}"
  epic_assert rows == (1..encounters.size).to_a, "expected row numbers 1..#{encounters.size}, got #{rows.inspect}"
end

Then(%(the load is rejected naming column {string})) do |column|
  error = @load_error
  epic_assert error.is_a?(Rook::Ingest::ExtractRejectedError), "expected ExtractRejectedError, got #{error.class}"
  epic_assert error.column == column, "expected column #{column.inspect}, got #{error.column.inspect}"
  epic_assert error.message.include?(column), "message must name column #{column.inspect}: #{error.message}"
end

Then(%(the load is rejected naming column {string} and row {int})) do |column, row|
  step %(the load is rejected naming column "#{column}")
  epic_assert @load_error.row == row, "expected row #{row}, got #{@load_error.row.inspect}"
  epic_assert @load_error.message.include?("row #{row}"), "message must name row #{row}: #{@load_error.message}"
end

Then(%(the rejection message does not include {string})) do |fragment|
  epic_assert !@load_error.message.include?(fragment),
    "rejection message must not include #{fragment.inspect}: #{@load_error.message}"
end

Then(%(Rook holds no resources from {string})) do |basename|
  epic_assert !@load_error.nil?, "expected load to be rejected"
  epic_assert @loaded_resources.nil?, "expected no resources after rejection"
  if @load_error.is_a?(Rook::Ingest::ExtractRejectedError)
    epic_assert @load_error.extract == basename, "expected extract #{basename.inspect}, got #{@load_error.extract.inspect}"
  end
end

Then(%(the load reports {string} for {string})) do |phrase, basename|
  error = @load_error
  epic_assert error.is_a?(Rook::Ingest::ExtractUnreadableError),
    "expected ExtractUnreadableError, got #{error.class}"
  epic_assert error.message.include?(phrase), "message must include #{phrase.inspect}: #{error.message}"
  epic_assert error.message.include?(basename), "message must include #{basename.inspect}: #{error.message}"
  epic_assert error.extract == basename,
    "expected extract #{basename.inspect}, got #{error.extract.inspect}"
end

Then("no report built from this load shows a denominator of 0 for want of data") do
  epic_assert @load_error.is_a?(Rook::Ingest::ExtractUnreadableError),
    "expected ExtractUnreadableError, got #{@load_error.class}"
  epic_assert @loaded_resources.nil?, "unreadable extract must not yield a resource set to report on"
end

Then(%(the loaded resources record mapping {string} version {string})) do |name, version|
  epic_assert @load_error.nil?, "load failed: #{@load_error&.message}"
  @loaded_resources.each do |resource|
    lineage = Rook::Ingest::TabularFeed.lineage(resource)
    epic_assert lineage[:mapping] == name, "expected mapping #{name.inspect}, got #{lineage[:mapping].inspect}"
    epic_assert lineage[:mapping_version] == version,
      "expected mapping version #{version.inspect}, got #{lineage[:mapping_version].inspect}"
  end
end
