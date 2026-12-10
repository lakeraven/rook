# frozen_string_literal: true

require "test_helper"
require "digest"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "yaml"
require "tmpdir"

class Rook::Ingest::TabularFeedKindsTest < Minitest::Test
  LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
  LOINC = "http://loinc.org"
  CPT = "http://www.ama-assn.org/go/cpt"
  OBS_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
  REPORT_SOURCE_A = Rook::SourceDescriptor.new(id: "epic-reports-a", platform: :epic, channel: :report_extract)
  REPORT_SOURCE_B = Rook::SourceDescriptor.new(id: "epic-reports-b", platform: :epic, channel: :report_extract)
  REPO_ETC = File.expand_path("../../etc/report_mappings", __dir__)
  FHIR_ID_PATTERN = /\A[a-f0-9]{64}\z/
  NON_LAB_LOINC_IN_LAB_ROLE = %w[85354-9 8480-6 8462-4 44261-6 82810-3].freeze

  def test_decimal_cell_accepts_integer_and_float_forms
    assert_decimal_value("7.2", 7.2)
    assert_decimal_value("140", 140)
    assert_decimal_value("0.5", 0.5)
  end

  %w[0 0.0 -0 -0.0 -5 -0.5].each do |cell|
    define_method(:"test_lab_value_rejects_non_positive_#{cell.gsub(/[^a-z0-9]/i, "_")}") do
      assert_lab_value_rejects_non_positive(cell)
    end
  end

  NON_LAB_LOINC_IN_LAB_ROLE.each do |code|
    define_method(:"test_lab_row_rejects_non_lab_loinc_#{code.tr("-", "_")}") do
      assert_lab_rejects_non_lab_code(code)
    end
  end

  def test_valid_lab_loinc_codes_still_load
    rows = [
      lab_data_row(lab_code: "4548-4", result_value: "7.2", result_unit: "%"),
      lab_data_row(patient_id: "pt-0002", result_date: "2025-02-01", lab_code: "2093-3",
                   result_value: "140", result_unit: "mg/dL")
    ]
    resources = with_lab_extract(rows) { |feed| feed.each_resource.to_a }
    codes = resources.map { |r| r.dig("code", "coding", 0, "code") }.sort
    assert_equal %w[2093-3 4548-4], codes
  end

  def test_block_never_called_when_row_three_uses_non_lab_loinc
    yielded = 0
    rows = [
      lab_data_row(patient_id: "pt-0001", lab_code: "4548-4"),
      lab_data_row(patient_id: "pt-0002", result_date: "2025-02-01", lab_code: "2093-3",
                   result_value: "140", result_unit: "mg/dL"),
      lab_data_row(patient_id: "pt-0003", result_date: "2025-03-01", lab_code: "85354-9",
                   result_value: "120", result_unit: "mmHg")
    ]
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract(rows) { |feed| feed.each_resource { |_| yielded += 1 } }
    end
    assert_equal 0, yielded
    assert_equal 3, error.row
    assert_equal "lab_code", error.column
    assert_includes error.message, "row 3"
    assert_includes error.message, "not a lab code"
    refute_includes error.message, "85354-9"
  end

  def test_rejects_duplicate_lab_when_only_value_differs
    row_one = lab_data_row
    row_two = lab_data_row(result_value: "9.9")
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ row_one, row_two ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal 2, error.row
    assert_equal "lab_code", error.column
    assert_includes error.message, "row 2"
    assert_includes error.message, "duplicate"
  end

  def test_rejects_duplicate_lab_when_only_unit_differs
    row_one = lab_data_row
    row_two = lab_data_row(result_unit: "mmol/mol")
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ row_one, row_two ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal 2, error.row
    assert_equal "lab_code", error.column
    assert_includes error.message, "row 2"
    assert_includes error.message, "duplicate"
  end

  %w[07 7. .5 1e3 +7].each do |bad_cell|
    define_method(:"test_decimal_rejects_#{bad_cell.gsub(/[^a-z0-9]/i, "_")}") do
      assert_decimal_rejected(bad_cell)
    end
  end

  def test_decimal_rejects_quoted_comma_cell
    row = 'pt-0001,2025-01-15,4548-4,LOINC,"7,2",%'
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ row ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "result_value", error.column
    assert_equal 1, error.row
    refute_includes error.message, "7,2"
  end

  def test_unquoted_comma_in_value_is_a_row_width_rejection
    row = "pt-0001,2025-01-15,4548-4,LOINC,7,2,%"
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ row ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal 1, error.row
    assert_nil error.column
    assert_includes error.message, "wrong number of cells"
  end

  def test_decimal_rejects_sixteen_digit_value
    assert_decimal_rejected("1234567890123456")
  end

  def test_decimal_rejects_fifteen_digits_plus_fraction
    assert_decimal_rejected("123456789012345.1")
  end

  def test_lab_row_builds_full_observation_shape
    resources = with_lab_extract([ lab_data_row ]) { |feed| feed.each_resource.to_a }
    observation = resources.find { |r| r["resourceType"] == "Observation" }
    refute_nil observation

    assert_equal "final", observation["status"]
    category = observation.dig("category", 0, "coding", 0)
    assert_equal OBS_CATEGORY_SYSTEM, category["system"]
    assert_equal "laboratory", category["code"]
    coding = observation.dig("code", "coding", 0)
    assert_equal LOINC, coding["system"]
    assert_equal "4548-4", coding["code"]
    assert_equal "Patient/pt-0001", observation.dig("subject", "reference")
    assert_equal "2025-01-15", observation["effectiveDateTime"]
    quantity = observation["valueQuantity"]
    assert_equal 7.2, quantity["value"]
    assert_equal "%", quantity["unit"]
    refute quantity.key?("system")
    refute quantity.key?("code")
    refute observation.key?("issued")
    refute observation.key?("encounter")
    assert_equal "urn:lakeraven:source:epic-reports-a", observation.dig("meta", "source")
    assert_lineage(observation, extract: "labs.csv", row: 1, mapping: "labs-test", version: "1")
    assert_match(FHIR_ID_PATTERN, observation["id"])
  end

  def test_procedure_row_builds_full_procedure_shape
    resources = with_procedure_extract([ procedure_data_row ]) { |feed| feed.each_resource.to_a }
    procedure = resources.find { |r| r["resourceType"] == "Procedure" }
    refute_nil procedure

    assert_equal "completed", procedure["status"]
    coding = procedure.dig("code", "coding", 0)
    assert_equal CPT, coding["system"]
    assert_equal "99213", coding["code"]
    assert_equal "Patient/pt-0001", procedure.dig("subject", "reference")
    assert_equal "2025-01-15", procedure["performedDateTime"]
    refute procedure.key?("encounter")
    assert_lineage(procedure, extract: "procedures.csv", row: 1, mapping: "procedures-test", version: "1")
    assert_match(FHIR_ID_PATTERN, procedure["id"])
  end

  def test_lab_id_matches_length_prefixed_digest
    row = lab_data_row
    resources = with_lab_extract([ row ]) { |feed| feed.each_resource.to_a }
    observation = resources.find { |r| r["resourceType"] == "Observation" }
    expected = content_id(REPORT_SOURCE_A.id, "labs-test", "lab", "pt-0001", "2025-01-15", LOINC, "4548-4")
    assert_equal expected, observation["id"]
  end

  def test_procedure_id_matches_length_prefixed_digest
    resources = with_procedure_extract([ procedure_data_row ]) { |feed| feed.each_resource.to_a }
    procedure = resources.find { |r| r["resourceType"] == "Procedure" }
    expected = content_id(REPORT_SOURCE_A.id, "procedures-test", "procedure", "pt-0001", "2025-01-15", CPT, "99213")
    assert_equal expected, procedure["id"]
  end

  def test_lab_ids_identical_when_rows_reordered
    row_one = lab_data_row(patient_id: "pt-0001", lab_code: "A1")
    row_two = lab_data_row(patient_id: "pt-0002", lab_code: "A2", result_date: "2025-02-01")
    forward = with_lab_extract([ row_one, row_two ]) { |feed| lab_ids_by_code(feed) }
    reversed = with_lab_extract([ row_two, row_one ]) { |feed| lab_ids_by_code(feed) }
    assert_equal forward, reversed
  end

  def test_lab_ids_differ_when_source_id_differs
    row = lab_data_row
    id_a = with_lab_extract([ row ], source: REPORT_SOURCE_A) do |feed|
      feed.each_resource.find { |r| r["resourceType"] == "Observation" }["id"]
    end
    id_b = with_lab_extract([ row ], source: REPORT_SOURCE_B) do |feed|
      feed.each_resource.find { |r| r["resourceType"] == "Observation" }["id"]
    end
    refute_equal id_a, id_b
  end

  def test_rejects_duplicate_lab_on_later_row
    row = lab_data_row
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ row, row ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal 2, error.row
    assert_equal "lab_code", error.column
    assert_includes error.message, "row 2"
    assert_includes error.message, "duplicate"
  end

  def test_rejects_duplicate_procedure_on_later_row
    row = procedure_data_row
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_procedure_extract([ row, row ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal 2, error.row
    assert_equal "procedure_code", error.column
    assert_includes error.message, "duplicate"
  end

  def test_rejects_undeclared_lab_system_without_echoing_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ lab_data_row(lab_system: "LOCAL-LAB") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "lab_system", error.column
    assert_equal 1, error.row
    assert_includes error.message, "row 1"
    refute_includes error.message, "LOCAL-LAB"
  end

  def test_rejects_blank_lab_value_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ lab_data_row(result_value: "") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "result_value", error.column
    assert_equal 1, error.row
  end

  def test_rejects_blank_lab_unit_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ lab_data_row(result_unit: "") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "result_unit", error.column
    assert_equal 1, error.row
  end

  def test_rejects_lab_unit_with_space
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ lab_data_row(result_unit: "mg dL") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "result_unit", error.column
    assert_equal 1, error.row
    refute_includes error.message, "mg dL"
  end

  def test_block_never_called_when_row_three_decimal_invalid
    yielded = 0
    rows = [
      lab_data_row(patient_id: "pt-0001"),
      lab_data_row(patient_id: "pt-0002", result_date: "2025-02-01", lab_code: "B2"),
      lab_data_row(patient_id: "pt-0003", result_date: "2025-03-01", lab_code: "B3", result_value: "07")
    ]
    assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract(rows) { |feed| feed.each_resource { |_| yielded += 1 } }
    end
    assert_equal 0, yielded
  end

  def test_reference_labs_sample_extract_loads_two_observations
    mapping = Rook::Ingest::ReportMapping.load(File.join(REPO_ETC, "labs.yml"))
    path = File.join(REPO_ETC, "samples", "labs.csv")
    feed = Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: REPORT_SOURCE_A)
    resources = feed.each_resource.to_a
    observations = resources.select { |r| r["resourceType"] == "Observation" }
    assert_equal 2, observations.size
  end

  def test_reference_procedures_sample_extract_loads_two_procedures
    mapping = Rook::Ingest::ReportMapping.load(File.join(REPO_ETC, "procedures.yml"))
    path = File.join(REPO_ETC, "samples", "procedures.csv")
    feed = Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: REPORT_SOURCE_A)
    resources = feed.each_resource.to_a
    procedures = resources.select { |r| r["resourceType"] == "Procedure" }
    assert_equal 2, procedures.size
  end

  def test_mixed_encounter_and_lab_extract_produces_both_resource_types
    rows = [
      "pt-0001,2025-01-05,SITE-01,2025-01-05,4548-4,LOINC,7.2,%"
    ]
    resources = with_mixed_extract(rows) { |feed| feed.each_resource.to_a }
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    observations = resources.select { |r| r["resourceType"] == "Observation" }
    assert_equal 1, encounters.size
    assert_equal 1, observations.size
    refute observations.first.key?("encounter")
  end

  private

  def content_id(*parts)
    material = parts.map { |part| "#{part.bytesize}:#{part}" }.join
    Digest::SHA256.hexdigest(material)
  end

  def assert_decimal_value(cell, expected)
    resources = with_lab_extract([ lab_data_row(result_value: cell) ]) { |feed| feed.each_resource.to_a }
    observation = resources.find { |r| r["resourceType"] == "Observation" }
    value = observation.dig("valueQuantity", "value")
    assert_equal expected, value
    assert_kind_of expected.class, value
  end

  def assert_decimal_rejected(cell)
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ lab_data_row(result_value: cell) ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "result_value", error.column
    assert_equal 1, error.row
    refute_includes error.message, cell unless cell.empty?
  end

  def assert_lab_value_rejects_non_positive(cell)
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ lab_data_row(result_value: cell) ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "result_value", error.column
    assert_equal 1, error.row
    assert_includes error.message, "row 1"
    assert_includes error.message, "not a positive"
    if cell.length == 1
      assert_equal "labs.csv: column result_value row 1 is not a positive result", error.message
    else
      refute_includes error.message, cell
    end
  end

  def assert_lab_rejects_non_lab_code(code)
    overrides = non_lab_loinc_row_overrides(code)
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_lab_extract([ lab_data_row(overrides) ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "lab_code", error.column
    assert_equal 1, error.row
    assert_includes error.message, "row 1"
    assert_includes error.message, "not a lab code"
    refute_includes error.message, code
  end

  def non_lab_loinc_row_overrides(code)
    case code
    when "85354-9", "8480-6", "8462-4"
      { lab_code: code, result_value: "120", result_unit: "mmHg" }
    when "44261-6"
      { lab_code: code, result_value: "5", result_unit: "{score}" }
    when "82810-3"
      { lab_code: code, result_value: "1", result_unit: "unknown" }
    else
      { lab_code: code }
    end
  end

  def lab_ids_by_code(feed)
    feed.each_resource.to_h do |resource|
      code = resource.dig("code", "coding", 0, "code")
      [ code, resource["id"] ]
    end
  end

  def assert_lineage(resource, extract:, row:, mapping:, version:)
    lineage = Rook::Ingest::TabularFeed.lineage(resource)
    assert_equal({ extract: extract, row: row, mapping: mapping, mapping_version: version }, lineage)
    extension = resource.dig("meta", "extension")
    row_ext = extension.find { |e| e["url"] == LINEAGE_URL }
    refute_nil row_ext
  end

  def lab_mapping
    @lab_mapping ||= Rook::Ingest::ReportMapping.new(YAML.safe_load(<<~YAML, permitted_classes: [], aliases: false))
      name: labs-test
      version: "1"
      columns:
        - { name: patient_id, type: text }
        - { name: result_date, type: date, format: "%Y-%m-%d" }
        - { name: lab_code, type: text }
        - { name: lab_system, type: text, codes: { "LOINC": "#{LOINC}" } }
        - { name: result_value, type: decimal }
        - { name: result_unit, type: text }
      resources:
        - kind: lab
          patient: patient_id
          date: result_date
          code: lab_code
          system: lab_system
          value: result_value
          unit: result_unit
    YAML
  end

  def procedure_mapping
    @procedure_mapping ||= Rook::Ingest::ReportMapping.new(YAML.safe_load(<<~YAML, permitted_classes: [], aliases: false))
      name: procedures-test
      version: "1"
      columns:
        - { name: patient_id, type: text }
        - { name: procedure_date, type: date, format: "%Y-%m-%d" }
        - { name: procedure_code, type: text }
        - { name: procedure_system, type: text, codes: { "CPT": "#{CPT}" } }
      resources:
        - kind: procedure
          patient: patient_id
          date: procedure_date
          code: procedure_code
          system: procedure_system
    YAML
  end

  def mixed_mapping
    @mixed_mapping ||= Rook::Ingest::ReportMapping.new(YAML.safe_load(<<~YAML, permitted_classes: [], aliases: false))
      name: mixed-test
      version: "1"
      columns:
        - { name: patient_id, type: text }
        - { name: visit_date, type: date, format: "%Y-%m-%d" }
        - { name: department_code, type: text }
        - { name: result_date, type: date, format: "%Y-%m-%d" }
        - { name: lab_code, type: text }
        - { name: lab_system, type: text, codes: { "LOINC": "#{LOINC}" } }
        - { name: result_value, type: decimal }
        - { name: result_unit, type: text }
      resources:
        - kind: encounter
          patient: patient_id
          date: visit_date
          key: [patient_id, visit_date, department_code]
          status: finished
          class: AMB
        - kind: lab
          patient: patient_id
          date: result_date
          code: lab_code
          system: lab_system
          value: result_value
          unit: result_unit
    YAML
  end

  def lab_header
    "patient_id,result_date,lab_code,lab_system,result_value,result_unit"
  end

  def lab_data_row(overrides = {})
    values = {
      "patient_id" => "pt-0001",
      "result_date" => "2025-01-15",
      "lab_code" => "4548-4",
      "lab_system" => "LOINC",
      "result_value" => "7.2",
      "result_unit" => "%"
    }.merge(overrides.transform_keys(&:to_s))
    lab_header.split(",").map { |name| values[name] }.join(",")
  end

  def procedure_header
    "patient_id,procedure_date,procedure_code,procedure_system"
  end

  def procedure_data_row(overrides = {})
    values = {
      "patient_id" => "pt-0001",
      "procedure_date" => "2025-01-15",
      "procedure_code" => "99213",
      "procedure_system" => "CPT"
    }.merge(overrides.transform_keys(&:to_s))
    procedure_header.split(",").map { |name| values[name] }.join(",")
  end

  def mixed_header
    "patient_id,visit_date,department_code,result_date,lab_code,lab_system,result_value,result_unit"
  end

  def write_csv(dir, filename, header, *rows)
    path = File.join(dir, filename)
    File.write(path, ([ header ] + rows).join("\n") + "\n")
    path
  end

  def with_lab_extract(rows, source: REPORT_SOURCE_A, mapping: nil)
    Dir.mktmpdir do |dir|
      path = write_csv(dir, "labs.csv", lab_header, *rows)
      mapping ||= lab_mapping
      yield Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: source)
    end
  end

  def with_procedure_extract(rows, source: REPORT_SOURCE_A, mapping: nil)
    Dir.mktmpdir do |dir|
      path = write_csv(dir, "procedures.csv", procedure_header, *rows)
      mapping ||= procedure_mapping
      yield Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: source)
    end
  end

  def with_mixed_extract(rows, source: REPORT_SOURCE_A)
    Dir.mktmpdir do |dir|
      path = write_csv(dir, "mixed.csv", mixed_header, *rows)
      yield Rook::Ingest::TabularFeed.new(path: path, mapping: mixed_mapping, source: source)
    end
  end
end
