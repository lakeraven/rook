# frozen_string_literal: true

require "csv"
require "date"
require "fileutils"
require "json"
require "tmpdir"
require "rook/crs/national_gpra_report"

# Steps for the standard supplemental registration file loaded beside a Bulk
# FHIR export (rook#157). Synthetic patients and identifiers only.
module SupplementalRegistrationWorld
  LAYOUT_PATH = File.expand_path("../../../etc/supplemental_layouts/ihs-registration.yml", __dir__)
  CHART_SYSTEM = "urn:example:rook:synthetic-chart"
  SUPPLEMENTAL_HEADER = %w[patient_identifier_system patient_identifier beneficiary_class eligibility_status].freeze
  SUPPLEMENTAL_FILE = "registration.csv"
  REPORT_PERIOD = (Date.new(2025, 1, 1)..Date.new(2025, 12, 31)).freeze
  # Each synthetic patient's supplemental values when its row matches.
  ROW_VALUES = { "P1" => %w[01 C], "P2" => %w[01 D], "P9" => %w[01 C] }.freeze

  def supp_assert(condition, message)
    raise "supplemental registration assertion failed: #{message}" unless condition
  end

  def primary_source
    @primary_source ||= Rook::SourceDescriptor.new(id: "bdd-bulk-export", platform: :epic, channel: :primary_fhir)
  end

  def supplemental_source
    @supplemental_source ||= Rook::SourceDescriptor.new(id: "bdd-supplemental", platform: :epic,
                                                        channel: :supplemental)
  end

  def synthetic_patient(id)
    {
      "resourceType" => "Patient",
      "id" => id,
      "identifier" => [ { "system" => CHART_SYSTEM, "value" => id } ],
      "name" => [ { "text" => "ZZTEST,#{id}" } ],
      "gender" => "female",
      "birthDate" => "1970-01-15"
    }
  end

  def supplemental_row(id, eligibility: nil)
    beneficiary, default_eligibility = ROW_VALUES.fetch(id)
    [ CHART_SYSTEM, id, beneficiary, eligibility || default_eligibility ]
  end

  def write_supplemental(rows, header: SUPPLEMENTAL_HEADER)
    path = File.join(@supp_dir, SUPPLEMENTAL_FILE)
    File.write(path, CSV.generate { |csv| ([ header ] + rows).each { |cells| csv << cells } })
    @supplemental_path = path
  end

  def write_supplemental_without(column, rows)
    index = SUPPLEMENTAL_HEADER.index(column)
    supp_assert index, "unknown supplemental column #{column.inspect}"
    header = SUPPLEMENTAL_HEADER.reject.with_index { |_, i| i == index }
    write_supplemental(rows.map { |cells| cells.reject.with_index { |_, i| i == index } }, header: header)
  end

  def supplemental_value(id, attribute)
    supp_assert @join, "the files must load; got #{@load_error.class}: #{@load_error&.message}"
    @join.value(id, attribute)
  end

  # An Observation shaped like a supplemental beneficiary fact, row lineage
  # included, that a clinical feed carries.
  def look_alike_fact(id)
    {
      "resourceType" => "Observation",
      "id" => "look-alike-#{id}",
      "status" => "final",
      "code" => { "coding" => [ { "system" => Rook::Ingest::SupplementalJoin::FACT_SYSTEM,
                                  "code" => "beneficiary-class" } ] },
      "valueCodeableConcept" => { "coding" => [ { "system" => Rook::Ingest::SupplementalJoin::BENEFICIARY_SYSTEM,
                                                  "code" => "01" } ] },
      "subject" => { "identifier" => { "system" => CHART_SYSTEM, "value" => id } },
      "meta" => {
        "extension" => [
          {
            "url" => Rook::Ingest::TabularFeed::LINEAGE_URL,
            "extension" => [
              { "url" => "extract", "valueString" => "clinical.csv" },
              { "url" => "row", "valueInteger" => 1 },
              { "url" => "mapping", "valueString" => "ihs-registration" },
              { "url" => "mappingVersion", "valueString" => "1" }
            ]
          }
        ]
      }
    }
  end

  def gpra_report
    Rook::Crs::NationalGpraReport.new(period: REPORT_PERIOD, resources: @join.resources)
  end
end

World(SupplementalRegistrationWorld)

Before do
  @supp_dir = Dir.mktmpdir("supplemental_registration")
  @primary_path = nil
  @supplemental_path = nil
  @layout = nil
  @join = nil
  @load_error = nil
end

After do
  FileUtils.remove_entry(@supp_dir) if @supp_dir && Dir.exist?(@supp_dir)
end

Given(%(a Bulk FHIR export with synthetic patients {string} and {string})) do |first, second|
  @primary_path = File.join(@supp_dir, "Patient.ndjson")
  File.write(@primary_path, [ first, second ].map { |id| JSON.generate(synthetic_patient(id)) }.join("\n") + "\n")
end

Given(%(the Bulk FHIR export also carries a fact-shaped Observation for {string})) do |id|
  supp_assert @primary_path, "the Bulk FHIR export must be written first"
  File.write(@primary_path, JSON.generate(look_alike_fact(id)) + "\n", mode: "a")
end

Given(%(the supplemental layout version {string})) do |version|
  supp_assert File.file?(SupplementalRegistrationWorld::LAYOUT_PATH), "expected the published supplemental layout at #{SupplementalRegistrationWorld::LAYOUT_PATH}"
  @layout = Rook::Ingest::ReportMapping.load(SupplementalRegistrationWorld::LAYOUT_PATH)
  supp_assert @layout.name == "ihs-registration", "layout name #{@layout.name.inspect}"
  supp_assert @layout.version == version, "layout version #{@layout.version.inspect} != #{version.inspect}"
  supp_assert @layout.registration?, "the layout must be a registration mapping"
  supp_assert @layout.columns == SupplementalRegistrationWorld::SUPPLEMENTAL_HEADER, "layout columns #{@layout.columns.inspect}"
end

Given(%(a supplemental file with rows for {string} and {string} that match the layout)) do |first, second|
  write_supplemental([ supplemental_row(first), supplemental_row(second) ])
end

Given(%(a supplemental file with a row for {string} only)) do |id|
  write_supplemental([ supplemental_row(id) ])
end

Given(%(a supplemental file with a row for patient {string})) do |id|
  write_supplemental([ supplemental_row(id) ])
end

Given(%(a supplemental file with two rows for {string} that disagree on eligibility)) do |id|
  write_supplemental([ supplemental_row(id, eligibility: "C"), supplemental_row(id, eligibility: "I") ])
end

Given(%(a supplemental file with rows for {string} and {string} missing the column {string})) do |first, second, column|
  write_supplemental_without(column, [ supplemental_row(first), supplemental_row(second) ])
end

When("both are loaded") do
  supp_assert @layout, "the supplemental layout must be loaded first"
  supp_assert @primary_path && @supplemental_path, "both files must be written first"
  primary = Rook::Ingest::NdjsonFeed.new(paths: [ @primary_path ], source: primary_source)
  supplemental = Rook::Ingest::TabularFeed.new(path: @supplemental_path, mapping: @layout,
                                               source: supplemental_source)
  @join = Rook::Ingest::SupplementalJoin.apply(Rook::Ingest.load(primary, supplemental),
                                               registration_sources: [ supplemental_source ])
rescue Rook::Ingest::ExtractFailure, Rook::Ingest::SupplementalJoin::RejectedError => e
  @load_error = e
  @join = nil
end

Then(%({string} carries its IHS beneficiary classification from the supplemental channel)) do |id|
  value = supplemental_value(id, :beneficiary_class)
  supp_assert value, "#{id} has no beneficiary classification"
  supp_assert value.code == SupplementalRegistrationWorld::ROW_VALUES.fetch(id).first, "#{id} beneficiary code #{value.code.inspect}"
  supp_assert value.system == Rook::Ingest::SupplementalJoin::BENEFICIARY_SYSTEM,
              "#{id} beneficiary system #{value.system.inspect}"
  supp_assert value.source_id == supplemental_source.id, "#{id} value source #{value.source_id.inspect}"
  supp_assert supplemental_source.supplemental?, "the value's source must be on the supplemental channel"

  fact = @join.resources.find do |resource|
    resource["resourceType"] == "Observation" &&
      resource.dig("subject", "reference") == "Patient/#{id}" &&
      resource.dig("code", "coding", 0, "code") == "beneficiary-class"
  end
  supp_assert fact, "no beneficiary fact references Patient/#{id}"
  supp_assert fact.dig("meta", "source") == supplemental_source.uri, "fact meta.source #{fact.dig('meta', 'source')}"
  @checked_patient = id
end

Then("that value records the supplemental file and its row number") do
  id = @checked_patient
  value = supplemental_value(id, :beneficiary_class)
  supp_assert value.extract == SupplementalRegistrationWorld::SUPPLEMENTAL_FILE, "value extract #{value.extract.inspect}"
  supp_assert value.row == 1, "value row #{value.row.inspect}"
  supp_assert value.mapping == "ihs-registration", "value mapping #{value.mapping.inspect}"
  supp_assert value.mapping_version == "1", "value mapping version #{value.mapping_version.inspect}"
end

Then(%(the IHS beneficiary classification of {string} is unknown)) do |id|
  supp_assert supplemental_value(id, :beneficiary_class).nil?, "#{id} must have no beneficiary classification"
  supp_assert supplemental_value(id, :eligibility).nil?, "#{id} must have no eligibility"
  supp_assert @join.unknown_patients.include?(id), "unknown patients #{@join.unknown_patients.inspect}"
  patient = @join.resources.find { |resource| resource["resourceType"] == "Patient" && resource["id"] == id }
  defaulted = Array(patient["extension"]).any? do |ext|
    ext["url"] == Rook::Crs::Terminology::IHS_BENEFICIARY_EXT
  end
  supp_assert !defaulted, "#{id} must not be given a default beneficiary classification"
end

Then(%({string} is reported as could not determine for measures that need it)) do |id|
  held_out = gpra_report.undetermined_patients
  supp_assert held_out.include?(id), "undetermined patients #{held_out.inspect} must include #{id}"
  supp_assert !held_out.include?("P1"), "undetermined patients #{held_out.inspect} must not include P1"
end

Then(%(the load reports row {int} as matching no patient in the primary feed)) do |row|
  supp_assert @join, "the files must load; got #{@load_error.class}: #{@load_error&.message}"
  entries = @join.unmatched.map { |entry| [ entry.extract, entry.row ] }
  supp_assert entries == [ [ SupplementalRegistrationWorld::SUPPLEMENTAL_FILE, row ] ], "unmatched rows #{entries.inspect}"
  facts = @join.resources.select do |resource|
    resource.dig("code", "coding", 0, "system") == Rook::Ingest::SupplementalJoin::FACT_SYSTEM
  end
  supp_assert facts.empty?, "an unmatched row must not load its values"
end

Then(%(the supplemental file is rejected naming patient {string})) do |id|
  supp_assert @load_error.is_a?(Rook::Ingest::ExtractRejectedError),
              "expected the supplemental file to be rejected, got #{@load_error.inspect}"
  supp_assert @load_error.extract == SupplementalRegistrationWorld::SUPPLEMENTAL_FILE, "rejected extract #{@load_error.extract.inspect}"
  supp_assert @load_error.message.include?(id), "rejection message must name patient #{id}"
end

Then(%(the supplemental file is rejected naming column {string})) do |column|
  supp_assert @load_error.is_a?(Rook::Ingest::ExtractRejectedError),
              "expected the supplemental file to be rejected, got #{@load_error.inspect}"
  supp_assert @load_error.extract == SupplementalRegistrationWorld::SUPPLEMENTAL_FILE, "rejected extract #{@load_error.extract.inspect}"
  supp_assert @load_error.column == column, "rejected column #{@load_error.column.inspect}"
end

Then("no supplemental values are loaded") do
  supp_assert @join.nil?, "no join result may be returned for a rejected file"
end
