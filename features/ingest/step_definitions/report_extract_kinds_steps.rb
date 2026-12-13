# frozen_string_literal: true

require "csv"
require "fileutils"
require "tmpdir"

module ReportExtractKindsWorld
  MAPPINGS_DIR = File.expand_path("../../../etc/report_mappings", __dir__)

  LAB_HEADERS = %w[patient_id result_date lab_code lab_system result_value result_unit].freeze
  PROCEDURE_HEADERS = %w[patient_id procedure_date procedure_code procedure_system].freeze
  VITALS_HEADERS = %w[patient_id visit_date department_code systolic_bp diastolic_bp bp_unit].freeze
  KIND_HEADERS = {
    "labs" => LAB_HEADERS,
    "procedures" => PROCEDURE_HEADERS,
    "vitals" => VITALS_HEADERS
  }.freeze

  def kinds_report_source
    @kinds_report_source ||= Rook::SourceDescriptor.new(
      id: "bdd-report-kinds",
      platform: :epic,
      channel: :report_extract
    )
  end

  def kinds_assert(condition, message)
    raise "report extract kinds assertion failed: #{message}" unless condition
  end

  def kinds_mapping_path(kind)
    File.join(MAPPINGS_DIR, "#{kind}.yml")
  end

  def kinds_extract_path(kind)
    File.join(@kinds_scenario_dir, "#{kind}.csv")
  end

  def lab_row(overrides = {})
    values = {
      "patient_id" => "pt-0001",
      "result_date" => "2025-01-15",
      "lab_code" => "4548-4",
      "lab_system" => "LOINC",
      "result_value" => "7.2",
      "result_unit" => "%"
    }.merge(overrides.transform_keys(&:to_s))
    LAB_HEADERS.map { |col| values[col] }
  end

  def procedure_row(overrides = {})
    values = {
      "patient_id" => "pt-0001",
      "procedure_date" => "2025-01-15",
      "procedure_code" => "99213",
      "procedure_system" => "CPT"
    }.merge(overrides.transform_keys(&:to_s))
    PROCEDURE_HEADERS.map { |col| values[col] }
  end

  def vitals_row(overrides = {})
    values = {
      "patient_id" => "pt-0001",
      "visit_date" => "2025-01-15",
      "department_code" => "SITE-01",
      "systolic_bp" => "128",
      "diastolic_bp" => "82",
      "bp_unit" => "mm[Hg]"
    }.merge(overrides.transform_keys(&:to_s))
    VITALS_HEADERS.map { |col| values[col] }
  end

  def write_kind_extract(kind, rows)
    headers = KIND_HEADERS.fetch(kind)
    csv = CSV.generate do |out|
      out << headers
      rows.each { |row| out << row }
    end
    File.write(kinds_extract_path(kind), csv)
  end

  def load_kind_scenario_extract(kind)
    @kinds_load_error = nil
    @kinds_loaded_resources = nil
    mapping = Rook::Ingest::ReportMapping.load(kinds_mapping_path(kind))
    feed = Rook::Ingest::TabularFeed.new(
      path: kinds_extract_path(kind),
      mapping: mapping,
      source: kinds_report_source
    )
    @kinds_loaded_resources = Rook::Ingest.load(feed)
  rescue StandardError => e
    @kinds_load_error = e
    @kinds_loaded_resources = nil
  end

  def kinds_non_lab_loinc_row_overrides(code)
    case code
    when "85354-9", "8480-6", "8462-4"
      { "lab_code" => code, "result_value" => "120", "result_unit" => "mmHg" }
    when "44261-6"
      { "lab_code" => code, "result_value" => "5", "result_unit" => "{score}" }
    when "82810-3"
      { "lab_code" => code, "result_value" => "1", "result_unit" => "unknown" }
    else
      { "lab_code" => code }
    end
  end
end

World(ReportExtractKindsWorld)

Before("@report_extract_kinds") do
  @kinds_scenario_dir = Dir.mktmpdir("report_extract_kinds")
  @kinds_loaded_resources = nil
  @kinds_load_error = nil
  @kinds_active_kind = nil
  @kinds_scenario_loinc_code = nil
end

After("@report_extract_kinds") do
  FileUtils.remove_entry(@kinds_scenario_dir) if @kinds_scenario_dir && Dir.exist?(@kinds_scenario_dir)
end

Given(%(a {string} mapping and a matching extract with {int} rows)) do |kind, count|
  kinds_assert ReportExtractKindsWorld::KIND_HEADERS.key?(kind), "unknown kind #{kind.inspect}"
  @kinds_active_kind = kind
  rows = count.times.map do |index|
    if kind == "labs"
      if index.even?
        lab_row(
          "patient_id" => format("pt-%04d", index + 1),
          "result_date" => format("2025-%02d-01", index + 1),
          "lab_code" => "2093-3",
          "result_value" => "140",
          "result_unit" => "mg/dL"
        )
      else
        lab_row(
          "patient_id" => format("pt-%04d", index + 1),
          "result_date" => format("2025-%02d-01", index + 1),
          "lab_code" => "4548-4",
          "result_value" => "7.2",
          "result_unit" => "%"
        )
      end
    elsif kind == "vitals"
      vitals_row(
        "patient_id" => format("pt-%04d", index + 1),
        "visit_date" => format("2025-%02d-01", index + 1),
        "systolic_bp" => (128 + index).to_s,
        "diastolic_bp" => (82 + index).to_s
      )
    else
      procedure_row(
        "patient_id" => format("pt-%04d", index + 1),
        "procedure_date" => format("2025-%02d-01", index + 1),
        "procedure_code" => format("99%03d", 210 + index)
      )
    end
  end
  write_kind_extract(kind, rows)
end

Given(%(a {string} extract whose row {int} has code system {string})) do |kind, row_number, bad_system|
  kinds_assert kind == "labs", "code system scenario applies to labs only"
  kinds_assert row_number == 1, "scenario is built for row 1"
  @kinds_active_kind = kind
  write_kind_extract(kind, [ lab_row("lab_system" => bad_system) ])
end

Given(%(a {string} extract whose row {int} has LOINC code {string})) do |kind, row_number, loinc_code|
  kinds_assert kind == "labs", "LOINC code scenario applies to labs only"
  kinds_assert row_number == 1, "scenario is built for row 1"
  @kinds_active_kind = kind
  @kinds_scenario_loinc_code = loinc_code
  overrides = kinds_non_lab_loinc_row_overrides(loinc_code)
  write_kind_extract(kind, [ lab_row(overrides) ])
end

When("the extract is loaded") do
  kinds_assert @kinds_active_kind, "no active kind for this scenario"
  load_kind_scenario_extract(@kinds_active_kind)
end

Then(%(Rook holds {int} {word} resources, each recording its extract and row)) do |count, resource_type|
  kinds_assert @kinds_load_error.nil?, "load failed: #{@kinds_load_error&.message}"
  resources = @kinds_loaded_resources.select { |r| r["resourceType"] == resource_type }
  kinds_assert resources.size == count, "expected #{count} #{resource_type} resources, got #{resources.size}"
  basename = "#{@kinds_active_kind}.csv"
  rows = resources.map { |r| Rook::Ingest::TabularFeed.lineage(r)[:row] }.sort
  kinds_assert resources.all? { |r| Rook::Ingest::TabularFeed.lineage(r)[:extract] == basename },
    "every #{resource_type} must record extract #{basename.inspect}"
  kinds_assert rows == (1..count).to_a,
    "expected row numbers 1..#{count}, got #{rows.inspect}"
end

Then("the load is rejected naming the code system column and row 1") do
  error = @kinds_load_error
  kinds_assert error.is_a?(Rook::Ingest::ExtractRejectedError),
    "expected ExtractRejectedError, got #{error.class}"
  kinds_assert error.column == "lab_system", "expected column lab_system, got #{error.column.inspect}"
  kinds_assert error.row == 1, "expected row 1, got #{error.row.inspect}"
  kinds_assert error.message.include?("row 1"), "message must name row 1: #{error.message}"
  kinds_assert !error.message.include?("LOCAL-LAB"),
    "rejection message must not echo the cell: #{error.message}"
end

Then("the load is rejected naming the lab code column and row 1 without echoing the code") do
  error = @kinds_load_error
  kinds_assert error.is_a?(Rook::Ingest::ExtractRejectedError),
    "expected ExtractRejectedError, got #{error.class}"
  kinds_assert error.column == "lab_code", "expected column lab_code, got #{error.column.inspect}"
  kinds_assert error.row == 1, "expected row 1, got #{error.row.inspect}"
  kinds_assert error.message.include?("row 1"), "message must name row 1: #{error.message}"
  kinds_assert error.message.include?("not a lab code"),
    "message must say the code is not a lab code: #{error.message}"
  loinc = @kinds_scenario_loinc_code
  if loinc
    kinds_assert !error.message.include?(loinc),
      "rejection message must not echo the LOINC code: #{error.message}"
  end
end
