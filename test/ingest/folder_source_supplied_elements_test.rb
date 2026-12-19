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
# active file in that run, and nothing for a mapping given with no file
# loaded. Synthetic rows and ids only.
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

  def test_an_empty_folder_supplies_nothing
    assert_equal [], run_folder("encounters", "labs", "vitals").supplied_elements
  end
end
