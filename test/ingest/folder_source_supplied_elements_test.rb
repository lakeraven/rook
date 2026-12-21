# frozen_string_literal: true

require "test_helper"
require "csv"
require "fileutils"
require "tmpdir"
require "yaml"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each test then fails on the missing constant
end

# rook#158: a folder run supplies the elements of the mappings that have an
# active file in that run, no failed file and no missing week, and nothing
# for any other mapping. Synthetic rows and ids only.
class Rook::Ingest::FolderSourceSuppliedElementsTest < Minitest::Test
  MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)
  SOURCE = Rook::SourceDescriptor.new(id: "cov-extract", platform: :epic, channel: :report_extract)
  PERIOD = "2027-01-04"

  def setup
    @dir = Dir.mktmpdir("cov_folder")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.exist?(@dir)
  end

  # A shipped mapping with the folder keys FolderSource needs added.
  def folder_mapping(name)
    data = YAML.safe_load_file(File.join(MAPPINGS_DIR, "#{name}.yml"))
    Rook::Ingest::ReportMapping.new(data.merge("load_mode" => "append", "file_pattern" => "#{name}_{period}.csv"))
  end

  def write(name, header, rows)
    File.binwrite(File.join(@dir, "#{name}_#{PERIOD}.csv"), CSV.generate { |out| ([ header ] + rows).each { |row| out << row } })
  end

  def write_encounters
    write("encounters", %w[patient_id visit_date department_code dx_code dx_system],
      [ [ "cov-p1", PERIOD, "SITE-01", "E11.9", "ICD-10-CM" ] ])
  end

  def write_labs(header: %w[patient_id result_date lab_code lab_system result_value result_unit])
    write("labs", header, [ [ "cov-p1", PERIOD, "4548-4", "LOINC", "7.2", "%" ].first(header.size) ])
  end

  def run_folder(*names)
    Rook::Ingest::FolderSource.new(folder: @dir, mappings: names.map { |name| folder_mapping(name) }, source: SOURCE).run
  end

  def test_a_mapping_with_no_file_loaded_supplies_nothing
    write_encounters
    result = run_folder("encounters", "labs")

    assert_equal [ "encounters_#{PERIOD}.csv" ], result.log.active("encounters")
    assert_equal [], result.log.active("labs")
    assert_equal %w[encounters diagnoses], result.supplied_elements
  end

  def test_every_mapping_with_an_active_file_contributes_in_elements_order
    write_encounters
    write_labs
    result = run_folder("labs", "encounters")

    assert_equal %w[encounters diagnoses lab-results], result.supplied_elements
  end

  def test_a_failed_file_supplies_nothing
    write_encounters
    write_labs(header: %w[patient_id result_date lab_code lab_system])
    result = run_folder("encounters", "labs")

    assert_equal [ "labs_#{PERIOD}.csv" ], result.log.failed
    assert_equal %w[encounters diagnoses], result.supplied_elements
  end

  def test_a_run_whose_every_file_failed_supplies_nothing
    write_labs(header: %w[patient_id result_date lab_code lab_system])
    result = run_folder("encounters", "labs")

    assert_equal [], result.log.loaded
    assert_equal [], result.supplied_elements
  end

  # --- a partly failed or gapped mapping supplies nothing ------------------

  def write_week(name, period, header, rows)
    File.binwrite(File.join(@dir, "#{name}_#{period}.csv"), CSV.generate { |out| ([ header ] + rows).each { |row| out << row } })
  end

  LAB_HEADER = %w[patient_id result_date lab_code lab_system result_value result_unit].freeze

  def lab_week(period, date: period)
    write_week("labs", period, LAB_HEADER, [ [ "cov-p1", date, "4548-4", "LOINC", "7.2", "%" ] ])
  end

  def test_a_mapping_with_one_failed_week_supplies_nothing_though_another_week_loaded
    write_encounters
    lab_week("2027-01-04")
    lab_week("2027-01-11", date: "not-a-date")
    result = run_folder("encounters", "labs")

    assert_equal [ "labs_2027-01-04.csv" ], result.log.active("labs")
    assert_includes result.log.failed, "labs_2027-01-11.csv"
    assert(result.log.entries.any? { |entry| entry.status == :failed && entry.mapping == "labs" })
    refute_includes result.supplied_elements, "lab-results"
    assert_equal %w[encounters diagnoses], result.supplied_elements
  end

  def test_a_mapping_with_a_missing_week_between_loaded_weeks_supplies_nothing
    write_encounters
    lab_week("2027-01-04")
    lab_week("2027-01-18")
    result = run_folder("encounters", "labs")

    assert_equal %w[labs_2027-01-04.csv labs_2027-01-18.csv], result.log.active("labs")
    assert_equal [], result.log.failed
    assert_equal [ { mapping: "labs", period: Date.new(2027, 1, 11) } ], result.log.missing_periods
    refute_includes result.supplied_elements, "lab-results"
    assert_equal %w[encounters diagnoses], result.supplied_elements
  end

  def test_a_fully_loaded_mapping_still_supplies_beside_a_partly_failed_one
    write_encounters
    lab_week("2027-01-04")
    lab_week("2027-01-11", date: "not-a-date")
    result = run_folder("labs", "encounters")

    assert_equal [ "encounters_#{PERIOD}.csv" ], result.log.active("encounters")
    assert_equal %w[encounters diagnoses], result.supplied_elements
  end

  def test_a_fully_loaded_mapping_still_supplies_beside_a_gapped_one
    write_encounters
    lab_week("2027-01-04")
    lab_week("2027-01-18")
    result = run_folder("labs", "encounters")

    assert_equal [], result.log.missing_periods.select { |gap| gap[:mapping] == "encounters" }
    assert_equal %w[encounters diagnoses], result.supplied_elements
  end

  def test_an_empty_folder_supplies_nothing
    assert_equal [], run_folder("encounters", "labs", "vitals").supplied_elements
  end
end
