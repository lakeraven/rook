# frozen_string_literal: true

require "csv"
require "date"
require "fileutils"
require "tmpdir"
require "yaml"
require "rook"
require "rook/ingest/bulk_export"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each step then fails on the missing constant
end

# rook#158: each source declares the canonical data elements it supplies, the
# run's coverage report names the source of each element or none, and a
# measure needing an element no loaded source supplies is "could not
# determine" for the whole site. Synthetic patients and source ids only.
module SourceCoverageWorld
  COVERAGE_MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)
  COVERAGE_PERIOD = Rook::ReportingPeriod.new(Date.new(2026, 7, 1), Date.new(2027, 6, 30))
  OBSERVATION_CATEGORY = "http://terminology.hl7.org/CodeSystem/observation-category"

  def coverage_assert(condition, message)
    raise "source coverage assertion failed: #{message}" unless condition
  end

  def coverage_dir
    @coverage_dir ||= Dir.mktmpdir("source_coverage")
  end

  # A shipped mapping with the folder keys FolderSource needs added.
  def coverage_folder_mapping(name)
    data = YAML.safe_load_file(File.join(COVERAGE_MAPPINGS_DIR, "#{name}.yml"))
    Rook::Ingest::ReportMapping.new(data.merge("load_mode" => "append", "file_pattern" => "#{name}_{period}.csv"))
  end

  def write_coverage_csv(name, period, header, rows)
    text = CSV.generate { |out| ([ header ] + rows).each { |row| out << row } }
    File.binwrite(File.join(coverage_dir, "#{name}_#{period}.csv"), text)
  end

  def coverage_bulk_resources
    subject = { "reference" => "Patient/cov-p1" }
    [
      {
        "resourceType" => "Patient", "id" => "cov-p1", "gender" => "female", "birthDate" => "1970-01-15",
        "name" => [ { "family" => "ZZTEST", "given" => [ "COVERAGE" ] } ]
      },
      {
        "resourceType" => "Encounter", "id" => "cov-enc-1", "status" => "finished",
        "class" => { "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode", "code" => "AMB" },
        "subject" => subject, "period" => { "start" => "2027-01-04" }
      },
      {
        "resourceType" => "Condition", "id" => "cov-cond-1", "subject" => subject,
        "category" => [ { "coding" => [
          { "system" => "http://terminology.hl7.org/CodeSystem/condition-category", "code" => "encounter-diagnosis" }
        ] } ],
        "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::ICD10, "code" => "E11.9" } ] },
        "recordedDate" => "2027-01-04"
      },
      {
        "resourceType" => "Observation", "id" => "cov-obs-1", "status" => "final", "subject" => subject,
        "category" => [ { "coding" => [ { "system" => OBSERVATION_CATEGORY, "code" => "laboratory" } ] } ],
        "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::LOINC, "code" => "4548-4" } ] },
        "effectiveDateTime" => "2027-01-04", "valueQuantity" => { "value" => 7.2, "unit" => "%" }
      }
    ]
  end

  def bulk_and_supplemental_site(supplemental_loaded:)
    bulk = Rook::SourceDescriptor.new(id: "cov-bulk", platform: :epic, channel: :primary_fhir)
    @coverage_resources = Rook::Ingest.load(Rook::Ingest::ResourceFeed.new(resources: coverage_bulk_resources, source: bulk))
    supplemental = Rook::SourceDescriptor.new(id: "cov-supplemental", platform: :epic, channel: :supplemental)
    # The supplemental registration file adapter lands with rook#157 and its
    # declaration is not on main yet, so the site declares it here directly.
    @coverage = Rook::SourceCoverage.new([
      Rook::SourceCoverage::Source.new(
        descriptor: bulk, elements: Rook::Ingest::BulkExport.supplied_elements(@coverage_resources), loaded: true
      ),
      Rook::SourceCoverage::Source.new(
        descriptor: supplemental, elements: [ "ihs-beneficiary-class" ], loaded: supplemental_loaded
      )
    ])
  end

  def run_coverage_report
    @coverage_report = Rook::Crs::NationalGpraReport.new(
      resources: @coverage_resources, period: COVERAGE_PERIOD, coverage: @coverage
    )
  end

  def coverage_lines
    @coverage_report.coverage.to_s.split("\n")
  end
end
World(SourceCoverageWorld)

After do
  FileUtils.remove_entry(@coverage_dir) if @coverage_dir && File.exist?(@coverage_dir)
end

Given("a synthetic site whose only source is a report extract with no lab results") do
  write_coverage_csv("encounters", "2027-01-04", %w[patient_id visit_date department_code dx_code dx_system],
    [ [ "cov-p1", "2027-01-04", "SITE-01", "E11.9", "ICD-10-CM" ] ])
  write_coverage_csv("vitals", "2027-01-11", %w[patient_id visit_date department_code systolic_bp diastolic_bp bp_unit],
    [ [ "cov-p1", "2027-01-11", "SITE-01", "128", "82", "mm[Hg]" ] ])
  extract = Rook::SourceDescriptor.new(id: "cov-extract", platform: :epic, channel: :report_extract)
  mappings = %w[encounters vitals].map { |name| coverage_folder_mapping(name) }
  run = Rook::Ingest::FolderSource.new(folder: coverage_dir, mappings: mappings, source: extract).run
  coverage_assert run.log.loaded.size == 2, "both synthetic extracts should load; log:\n#{run.log}"

  @coverage_resources = Rook::Ingest.load(run)
  @coverage = Rook::SourceCoverage.new([
    Rook::SourceCoverage::Source.new(descriptor: extract, elements: run.supplied_elements, loaded: true)
  ])
end

Given("a synthetic site with a Bulk FHIR export and a supplemental file") do
  bulk_and_supplemental_site(supplemental_loaded: true)
end

Given("a synthetic site whose supplemental file was rejected") do
  bulk_and_supplemental_site(supplemental_loaded: false)
end

When("Rook runs the glycemic control measure") do
  report = run_coverage_report
  @coverage_result = report.results.find { |result| report.parity_label(result) == "Poor Glycemic Control" }
  coverage_assert !@coverage_result.nil?, "no Poor Glycemic Control result"
end

When("Rook runs the national GPRA report") do
  run_coverage_report
end

Then("the result is {string}") do |expected|
  coverage_assert expected == "could not determine", "unexpected expectation #{expected.inspect}"
  coverage_assert @coverage_result.could_not_determine?, "glycemic control was determined"
  missing = @coverage_result.missing_elements
  coverage_assert missing.include?("lab-results"), "missing elements #{missing.inspect} do not name lab-results"
  begin
    @coverage_result.rate
    raise "source coverage assertion failed: an undetermined result answered a rate"
  rescue Rook::MeasureResult::NotDeterminedError
    nil
  end
end

Then("the coverage report lists the lab result element as supplied by none") do
  coverage_assert coverage_lines.include?("lab results: none"), "coverage report:\n#{@coverage_report.coverage}"
end

Then("the coverage report lists lab results as supplied by the Bulk FHIR source") do
  coverage_assert coverage_lines.include?("lab results: cov-bulk"), "coverage report:\n#{@coverage_report.coverage}"
end

Then("lists IHS beneficiary classification as supplied by the supplemental source") do
  coverage_assert coverage_lines.include?("IHS beneficiary classification: cov-supplemental"),
    "coverage report:\n#{@coverage_report.coverage}"
end

Then("measures that need IHS beneficiary classification are {string}") do |expected|
  coverage_assert expected == "could not determine", "unexpected expectation #{expected.inspect}"
  results = @coverage_report.results
  coverage_assert !results.empty?, "the report has no results"
  results.each do |result|
    label = @coverage_report.parity_label(result)
    coverage_assert result.measure.required_elements.include?("ihs-beneficiary-class"),
      "#{label} does not declare ihs-beneficiary-class"
    coverage_assert result.could_not_determine?, "#{label} was determined"
    coverage_assert result.missing_elements.include?("ihs-beneficiary-class"),
      "#{label} missing elements #{result.missing_elements.inspect} do not name ihs-beneficiary-class"
    begin
      result.rate
      raise "source coverage assertion failed: #{label} answered a rate"
    rescue Rook::MeasureResult::NotDeterminedError
      nil
    end
  end
  coverage_assert @coverage_report.coverage.failed_sources.map(&:id) == [ "cov-supplemental" ],
    "the rejected supplemental file is not listed as failed"
end
