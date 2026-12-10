# frozen_string_literal: true

require "test_helper"
require "rook/ingest/report_mapping"
require "yaml"

class Rook::Ingest::ReportMappingKindsTest < Minitest::Test
  LOINC = "http://loinc.org"
  CPT = "http://www.ama-assn.org/go/cpt"
  REPO_ETC = File.expand_path("../../etc/report_mappings", __dir__)

  LAB_MAPPING_YAML = <<~YAML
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

  PROCEDURE_MAPPING_YAML = <<~YAML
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

  def test_accepts_decimal_column_without_format_or_codes
    mapping = lab_mapping
    assert_equal "decimal", mapping.column_type("result_value")
    assert_nil mapping.column("result_value").format
    assert_nil mapping.column("result_value").codes
  end

  def test_rejects_decimal_column_with_format
    hash = lab_hash
    column = hash["columns"].find { |entry| entry["name"] == "result_value" }
    column["format"] = "%Y-%m-%d"
    assert_invalid_mapping(hash, [ /result_value/, /format/ ])
  end

  def test_rejects_decimal_column_with_codes
    hash = lab_hash
    column = hash["columns"].find { |entry| entry["name"] == "result_value" }
    column["codes"] = { "X" => "http://example.invalid/x" }
    assert_invalid_mapping(hash, [ /result_value/, /codes/ ])
  end

  def test_rejects_decimal_column_with_format_false
    hash = lab_hash
    column = hash["columns"].find { |entry| entry["name"] == "result_value" }
    column["format"] = false
    assert_invalid_mapping(hash, [ /result_value/, /format/ ])
  end

  def test_rejects_decimal_column_with_codes_false
    hash = lab_hash
    column = hash["columns"].find { |entry| entry["name"] == "result_value" }
    column["codes"] = false
    assert_invalid_mapping(hash, [ /result_value/, /codes/ ])
  end

  def test_lab_mapping_loads_with_expected_resource_shape
    mapping = lab_mapping
    lab = mapping.resources.find { |spec| spec.kind == "lab" }
    assert_equal "patient_id", lab.patient
    assert_equal "result_date", lab.date
    assert_equal "lab_code", lab.code
    assert_equal "lab_system", lab.system
    assert_equal "result_value", lab.value
    assert_equal "result_unit", lab.unit
  end

  def test_lab_does_not_require_encounter_entry
    mapping = lab_mapping
    refute mapping.resources.any? { |spec| spec.kind == "encounter" }
  end

  def test_lab_rejects_unknown_resource_key
    hash = lab_hash
    hash["resources"][0]["bogus"] = 1
    assert_invalid_mapping(hash, /unknown resource key/)
  end

  %w[patient date code system value unit].each do |key|
    define_method(:"test_lab_rejects_missing_#{key}") do
      hash = lab_hash
      hash["resources"][0].delete(key)
      assert_invalid_mapping(hash, /\b#{key}\b/)
    end
  end

  def test_lab_rejects_system_codes_not_all_loinc
    hash = lab_hash
    column = hash["columns"].find { |entry| entry["name"] == "lab_system" }
    column["codes"] = { "LOINC" => LOINC, "LOCAL" => "http://example.invalid/local" }
    assert_invalid_mapping(hash, [ /lab_system/, /loinc\.org/ ])
  end

  def test_lab_rejects_value_column_not_decimal
    hash = lab_hash
    column = hash["columns"].find { |entry| entry["name"] == "result_value" }
    column["type"] = "text"
    assert_invalid_mapping(hash, [ /result_value/, /decimal/ ])
  end

  def test_lab_rejects_unit_column_not_text
    hash = lab_hash
    column = hash["columns"].find { |entry| entry["name"] == "result_unit" }
    column["type"] = "decimal"
    assert_invalid_mapping(hash, [ /result_unit/, /text/ ])
  end

  def test_lab_rejects_unit_column_declaring_codes
    hash = lab_hash
    column = hash["columns"].find { |entry| entry["name"] == "result_unit" }
    column["codes"] = { "U" => "http://example.invalid/u" }
    assert_invalid_mapping(hash, [ /result_unit/, /codes/ ])
  end

  %w[patient_id result_date lab_system result_value result_unit].each do |column_name|
    define_method(:"test_lab_rejects_code_column_named_#{column_name}") do
      hash = lab_hash
      hash["resources"][0]["code"] = column_name
      assert_invalid_mapping(hash, [ /code/, /differ/ ])
    end
  end

  %w[patient_id result_date lab_code lab_system result_value].each do |column_name|
    define_method(:"test_lab_rejects_unit_column_named_#{column_name}") do
      hash = lab_hash
      hash["resources"][0]["unit"] = column_name
      assert_invalid_mapping(hash, [ /unit/, /differ/ ])
    end
  end

  def test_lab_rejects_value_referencing_undeclared_column
    hash = lab_hash
    hash["resources"][0]["value"] = "undeclared_value_col"
    assert_invalid_mapping(hash, /undeclared column/)
  end

  def test_procedure_mapping_loads
    mapping = procedure_mapping
    procedure = mapping.resources.find { |spec| spec.kind == "procedure" }
    assert_equal "patient_id", procedure.patient
    assert_equal "procedure_date", procedure.date
    assert_equal "procedure_code", procedure.code
    assert_equal "procedure_system", procedure.system
  end

  def test_procedure_rejects_unknown_resource_key
    hash = procedure_hash
    hash["resources"][0]["extra"] = true
    assert_invalid_mapping(hash, /unknown resource key/)
  end

  %w[patient date code system].each do |key|
    define_method(:"test_procedure_rejects_missing_#{key}") do
      hash = procedure_hash
      hash["resources"][0].delete(key)
      assert_invalid_mapping(hash, /\b#{key}\b/)
    end
  end

  def test_procedure_rejects_system_codes_not_all_cpt
    hash = procedure_hash
    column = hash["columns"].find { |entry| entry["name"] == "procedure_system" }
    column["codes"] = { "CPT" => CPT, "SNOMED" => "http://snomed.info/sct" }
    assert_invalid_mapping(hash, [ /procedure_system/, /ama-assn\.org\/go\/cpt/ ])
  end

  %w[patient_id procedure_date procedure_system].each do |column_name|
    define_method(:"test_procedure_rejects_code_column_named_#{column_name}") do
      hash = procedure_hash
      hash["resources"][0]["code"] = column_name
      assert_invalid_mapping(hash, [ /code/, /differ/ ])
    end
  end

  def test_encounter_key_rejects_decimal_column
    yaml = <<~YAML
      name: encounters-decimal-key
      version: "1"
      columns:
        - { name: patient_id, type: text }
        - { name: visit_date, type: date, format: "%Y-%m-%d" }
        - { name: department_code, type: text }
        - { name: line_count, type: decimal }
      resources:
        - kind: encounter
          patient: patient_id
          date: visit_date
          key: [patient_id, visit_date, line_count]
          status: finished
          class: AMB
    YAML
    hash = YAML.safe_load(yaml, permitted_classes: [], aliases: false)
    assert_invalid_mapping(hash, [ /key/, /decimal/ ])
  end

  def test_encounters_mapping_rejects_decimal_patient_column
    yaml = <<~YAML
      name: encounters-decimal-patient
      version: "1"
      columns:
        - { name: patient_id, type: decimal }
        - { name: visit_date, type: date, format: "%Y-%m-%d" }
        - { name: department_code, type: text }
      resources:
        - kind: encounter
          patient: patient_id
          date: visit_date
          key: [patient_id, visit_date, department_code]
          status: finished
          class: AMB
    YAML
    hash = YAML.safe_load(yaml, permitted_classes: [], aliases: false)
    assert_invalid_mapping(hash, /patient column .* must be type text/)
  end

  def test_mixed_encounter_and_lab_mapping_loads_both_kinds
    yaml = <<~YAML
      name: mixed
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
    mapping = Rook::Ingest::ReportMapping.new(YAML.safe_load(yaml, permitted_classes: [], aliases: false))
    kinds = mapping.resources.map(&:kind).sort
    assert_equal %w[encounter lab], kinds
  end

  def test_reference_labs_mapping_file_loads
    path = File.join(REPO_ETC, "labs.yml")
    mapping = Rook::Ingest::ReportMapping.load(path)
    assert_equal "labs", mapping.name
    assert_equal "1", mapping.version
    assert_equal %w[patient_id result_date lab_code lab_system result_value result_unit], mapping.columns
    assert_equal "decimal", mapping.column_type("result_value")
    lab = mapping.resources.find { |spec| spec.kind == "lab" }
    refute_nil lab
  end

  def test_reference_procedures_mapping_file_loads
    path = File.join(REPO_ETC, "procedures.yml")
    mapping = Rook::Ingest::ReportMapping.load(path)
    assert_equal "procedures", mapping.name
    assert_equal "1", mapping.version
    assert_equal %w[patient_id procedure_date procedure_code procedure_system], mapping.columns
    procedure = mapping.resources.find { |spec| spec.kind == "procedure" }
    refute_nil procedure
  end

  private

  def lab_hash
    YAML.safe_load(LAB_MAPPING_YAML, permitted_classes: [], aliases: false)
  end

  def lab_mapping
    Rook::Ingest::ReportMapping.new(lab_hash)
  end

  def procedure_hash
    YAML.safe_load(PROCEDURE_MAPPING_YAML, permitted_classes: [], aliases: false)
  end

  def procedure_mapping
    Rook::Ingest::ReportMapping.new(procedure_hash)
  end

  def assert_invalid_mapping(hash, pattern)
    error = assert_raises(Rook::Ingest::InvalidMappingError) { Rook::Ingest::ReportMapping.new(hash) }
    Array(pattern).each do |expected|
      assert_match expected, error.message
    end
  end
end
