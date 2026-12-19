# frozen_string_literal: true

require "csv"
require "date"
require_relative "../../../test/support/xlsx_builder"

# Excel report extracts (#194). Reuses the epic report extract world
# (@scenario_dir, report_source, mapping_path, @load_error and
# @loaded_resources); "When it is loaded" lives in site_profile_steps.rb and
# calls load_excel_extract when @excel_extract_path is set.
module ExcelReportExtractWorld
  HEADER = %w[patient_id visit_date department_code dx_code dx_system].freeze
  ROWS = [
    %w[pt-0001 2025-01-15 SITE-01 E11.9 ICD-10-CM],
    %w[pt-0002 2025-02-20 SITE-01 I10 ICD-10-CM],
    %w[pt-0003 2025-03-10 SITE-02 J06.9 ICD-10-CM]
  ].freeze
  MIB64 = 64 * 1024 * 1024

  def excel_rows = ROWS
  def excel_header = HEADER
  def excel_bound = MIB64

  def excel_assert(condition, message)
    raise "excel report extract assertion failed: #{message}" unless condition
  end

  # The ROWS as typed cells: visit_date a date-styled serial, the rest
  # shared strings.
  def excel_cells(rows = ROWS)
    rows.map do |values|
      values.each_with_index.map do |text, index|
        HEADER[index] == "visit_date" ? XlsxBuilder.date(XlsxBuilder.serial_for(Date.iso8601(text))) : text
      end
    end
  end

  def stage_excel_extract(basename, bytes)
    @excel_extract_path = File.join(@scenario_dir, basename)
    File.binwrite(@excel_extract_path, bytes)
  end

  def excel_workbook(rows, **options)
    XlsxBuilder.workbook(sheets: [ XlsxBuilder.sheet("Report", [ HEADER, *rows ]) ], **options)
  end

  def load_extract_file(path, mapping_name)
    mapping = Rook::Ingest::ReportMapping.load(mapping_path(mapping_name))
    feed = Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: report_source)
    [ Rook::Ingest.load(feed), nil ]
  rescue StandardError => e
    [ nil, e ]
  end

  def load_excel_extract(mapping_name = "encounters")
    @loaded_resources, @load_error = load_extract_file(@excel_extract_path, mapping_name)
  end

  def without_extract_name(resources)
    resources.map do |resource|
      copy = Marshal.load(Marshal.dump(resource))
      copy.dig("meta", "extension").each do |extension|
        next unless extension["url"] == Rook::Ingest::TabularFeed::LINEAGE_URL

        extension["extension"].each { |nested| nested["valueString"] = "<extract>" if nested["url"] == "extract" }
      end
      copy
    end
  end

  def expect_rejection
    error = @load_error
    excel_assert error.is_a?(Rook::Ingest::ExtractRejectedError),
      "expected ExtractRejectedError, got #{error.class}: #{error&.message}"
    excel_assert @loaded_resources.nil?, "expected no resources after rejection"
    error
  end
end

World(ExcelReportExtractWorld)

Given("the same {int} synthetic rows saved as CSV and as xlsx") do |count|
  excel_assert count == excel_rows.size, "scenario is built for #{excel_rows.size} rows, got #{count}"
  @twin_paths = {
    csv: File.join(@scenario_dir, "encounters.csv"),
    xlsx: File.join(@scenario_dir, "encounters.xlsx")
  }
  File.write(@twin_paths[:csv], CSV.generate { |out| [ excel_header, *excel_rows ].each { |row| out << row } })
  File.binwrite(@twin_paths[:xlsx], excel_workbook(excel_cells))
end

When("each is loaded with mapping {string}") do |mapping_name|
  @twin_loads = @twin_paths.transform_values { |path| load_extract_file(path, mapping_name) }
end

Then("both loads hold the same resources") do
  csv, csv_error = @twin_loads.fetch(:csv)
  xlsx, xlsx_error = @twin_loads.fetch(:xlsx)
  excel_assert csv_error.nil?, "CSV load failed: #{csv_error&.class}: #{csv_error&.message}"
  excel_assert xlsx_error.nil?, "xlsx load failed: #{xlsx_error&.class}: #{xlsx_error&.message}"
  excel_assert csv.size == 6, "expected 3 Encounters and 3 Conditions, got #{csv.size} resources"
  excel_assert without_extract_name(csv) == without_extract_name(xlsx),
    "xlsx resources differ from the CSV twin beyond the extract name"
  excel_assert xlsx.all? { |r| Rook::Ingest::TabularFeed.lineage(r)[:extract] == "encounters.xlsx" },
    "every xlsx resource must record extract encounters.xlsx"
end

Given("an xlsx extract whose row {int} visit_date is a formula") do |row_number|
  rows = excel_cells
  rows[row_number - 1][excel_header.index("visit_date")] = XlsxBuilder.formula(
    "DATE(2025,2,20)", cached: XlsxBuilder.serial_for(Date.new(2025, 2, 20)), style: XlsxBuilder::STYLE_DATE
  )
  stage_excel_extract("encounters.xlsx", excel_workbook(rows))
end

Given("an xlsx extract that carries a VBA project") do
  stage_excel_extract("encounters.xlsx", excel_workbook(excel_cells, extra_entries: { "xl/vbaProject.bin" => "synthetic" }))
end

Given("an extract saved as {string}") do |basename|
  stage_excel_extract(basename, excel_workbook(excel_cells))
end

Given("an xlsx extract whose sheet expands past 64 MiB while its zip headers claim 4 KiB") do
  header = XlsxBuilder.row_xml(excel_header.map { |name| XlsxBuilder.inline(name) }, 1, [])
  sheet = XlsxBuilder.worksheet_xml(header).sub("<sheetData>", "<!--#{'a' * (excel_bound + 1)}--><sheetData>")
  bytes = XlsxBuilder.workbook(
    sheets: [ XlsxBuilder.sheet("Report", [], xml: sheet) ],
    declared_sizes: { "xl/worksheets/sheet1.xml" => 4096 }
  )
  stage_excel_extract("encounters.xlsx", bytes)
end

# The issue's wording for the formula scenario, so the message must also say
# formula.
Then("the load is rejected naming {word} and row {int}") do |column, row|
  error = expect_rejection
  excel_assert error.column == column, "expected column #{column.inspect}, got #{error.column.inspect}"
  excel_assert error.row == row, "expected row #{row}, got #{error.row.inspect}"
  excel_assert error.message.include?(column), "message must name #{column}: #{error.message}"
  excel_assert error.message.include?("row #{row}"), "message must name row #{row}: #{error.message}"
  excel_assert error.message.include?("formula"), "message must say formula: #{error.message}"
end

Then("the load is rejected as macro-enabled") do
  error = expect_rejection
  excel_assert error.message.include?("macro"), "message must say macro: #{error.message}"
end

Then("the load is rejected naming the 64 MiB expansion bound") do
  error = expect_rejection
  excel_assert error.message.match?(/67108864|64 MiB/), "message must name the 64 MiB bound: #{error.message}"
end
