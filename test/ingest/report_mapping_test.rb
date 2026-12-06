# frozen_string_literal: true

require "test_helper"
require "rook/ingest/report_mapping"
require "yaml"
require "tempfile"

class Rook::Ingest::ReportMappingTest < Minitest::Test
  REFERENCE_YAML = <<~YAML
    name: encounters
    version: "1"
    columns:
      - { name: patient_id, type: text }
      - { name: visit_date, type: date, format: "%Y-%m-%d" }
      - { name: department_code, type: text }
      - { name: dx_code, type: text }
      - { name: dx_system, type: text, codes: { "ICD-10-CM": "http://hl7.org/fhir/sid/icd-10-cm" } }
    resources:
      - kind: encounter
        patient: patient_id
        date: visit_date
        key: [patient_id, visit_date, department_code]
        status: finished
        class: AMB
      - kind: encounter_diagnosis
        patient: patient_id
        date: visit_date
        code: dx_code
        system: dx_system
  YAML

  def test_load_reads_yaml_and_exposes_readers
    path = write_mapping_file(REFERENCE_YAML)
    mapping = Rook::Ingest::ReportMapping.load(path)

    assert_equal "encounters", mapping.name
    assert_equal "1", mapping.version
    assert_equal %w[patient_id visit_date department_code dx_code dx_system], mapping.columns
    assert_equal "text", mapping.column_type("patient_id")
    assert_equal "date", mapping.column_type("visit_date")
  end

  def test_new_accepts_string_keyed_hash
    mapping = Rook::Ingest::ReportMapping.new(YAML.safe_load(REFERENCE_YAML, permitted_classes: [], aliases: false))

    assert_equal "encounters", mapping.name
    assert_equal "1", mapping.version
  end

  def test_reference_mapping_contract_includes_encounter_visit_key
    path = write_mapping_file(REFERENCE_YAML)
    mapping = Rook::Ingest::ReportMapping.load(path)

    assert_equal "encounters", mapping.name
    assert_equal "1", mapping.version
    assert_equal %w[patient_id visit_date department_code dx_code dx_system], mapping.columns
    encounter = mapping.resources.find { |spec| spec.kind == "encounter" }
    assert_equal %w[patient_id visit_date department_code], encounter.key
  end

  def test_rejects_missing_name
    assert_invalid_mapping(valid_hash.except("name"))
  end

  def test_rejects_missing_version
    assert_invalid_mapping(valid_hash.except("version"))
  end

  def test_rejects_missing_columns
    assert_invalid_mapping(valid_hash.except("columns"))
  end

  def test_rejects_integer_version
    hash = valid_hash.merge("version" => 1)
    assert_invalid_mapping(hash)
  end

  def test_rejects_unknown_column_type
    hash = valid_hash.dup
    hash["columns"] = [ { "name" => "patient_id", "type" => "number" } ]
    assert_invalid_mapping(hash)
  end

  def test_rejects_duplicate_column_name
    hash = valid_hash.dup
    hash["columns"] = [
      { "name" => "patient_id", "type" => "text" },
      { "name" => "patient_id", "type" => "text" }
    ]
    assert_invalid_mapping(hash)
  end

  def test_rejects_resource_referencing_undeclared_column
    hash = valid_hash.dup
    hash["resources"] = [ { "kind" => "encounter", "patient" => "missing_col", "date" => "visit_date",
                            "status" => "finished", "class" => "AMB" } ]
    assert_invalid_mapping(hash)
  end

  def test_rejects_unknown_resource_kind
    hash = valid_hash.dup
    hash["resources"] = [ { "kind" => "observation", "patient" => "patient_id" } ]
    assert_invalid_mapping(hash)
  end

  def test_rejects_encounter_without_status
    hash = valid_hash.dup
    hash["resources"] = [ { "kind" => "encounter", "patient" => "patient_id", "date" => "visit_date", "class" => "AMB" } ]
    assert_invalid_mapping(hash)
  end

  def test_rejects_encounter_without_class
    hash = valid_hash.dup
    hash["resources"] = [ { "kind" => "encounter", "patient" => "patient_id", "date" => "visit_date", "status" => "finished" } ]
    assert_invalid_mapping(hash)
  end

  def test_rejects_system_column_without_codes_map
    hash = valid_hash.dup
    hash["columns"] = [ { "name" => "dx_system", "type" => "text" } ]
    hash["resources"] = [ { "kind" => "encounter_diagnosis", "patient" => "patient_id", "date" => "visit_date",
                            "code" => "dx_code", "system" => "dx_system" } ]
    assert_invalid_mapping(hash)
  end

  def test_encounter_requires_non_empty_key
    hash = valid_hash.dup
    encounter = hash["resources"].find { |entry| entry["kind"] == "encounter" }
    encounter.delete("key")
    assert_invalid_mapping(hash)
  end

  def test_encounter_key_must_include_patient_and_date_columns
    hash = valid_hash.dup
    encounter = hash["resources"].find { |entry| entry["kind"] == "encounter" }
    encounter["key"] = [ "patient_id", "department_code" ]
    assert_invalid_mapping(hash)

    encounter["key"] = [ "visit_date", "department_code" ]
    assert_invalid_mapping(hash)
  end

  def test_rejects_invalid_date_format_missing_directives
    assert_invalid_mapping(valid_hash.merge("columns" => date_columns_with("%m/%d")))
  end

  def test_rejects_invalid_date_format_with_time_part
    assert_invalid_mapping(valid_hash.merge("columns" => date_columns_with("%Y-%m-%d %H:%M")))
  end

  def test_rejects_invalid_date_format_non_calendar_directives
    [ %Q(%Q), "%j", "%Y-%m" ].each do |format|
      assert_invalid_mapping(valid_hash.merge("columns" => date_columns_with(format)))
    end
  end

  def test_accepts_mdy_date_format
    mapping = Rook::Ingest::ReportMapping.new(
      valid_hash.merge("columns" => date_columns_with("%m/%d/%Y"))
    )
    assert_equal "%m/%d/%Y", mapping.column("visit_date").format
  end

  def test_rejects_invalid_encounter_status_literal
    hash = valid_hash.dup
    encounter = hash["resources"].find { |entry| entry["kind"] == "encounter" }
    encounter["status"] = "completed"
    assert_invalid_mapping(hash)
  end

  def test_accepts_encounter_status_in_progress
    hash = valid_hash.dup
    encounter = hash["resources"].find { |entry| entry["kind"] == "encounter" }
    encounter["status"] = "in-progress"
    mapping = Rook::Ingest::ReportMapping.new(hash)
    assert_equal "in-progress", mapping.resources.find { |spec| spec.kind == "encounter" }.status
  end

  %w[cancelled entered-in-error planned].each do |status|
    define_method(:"test_rejects_encounter_status_#{status.tr("-", "_")}") do
      hash = valid_hash.dup
      encounter = hash["resources"].find { |entry| entry["kind"] == "encounter" }
      encounter["status"] = status
      assert_invalid_mapping(hash)
    end
  end

  def test_rejects_version_with_invisible_character
    assert_invalid_mapping(valid_hash.merge("version" => "1\u200B"))
  end

  def test_resource_entries_are_copied_and_frozen_not_aliasing_caller_hash
    hash = valid_hash
    encounter_entry = hash["resources"].find { |entry| entry["kind"] == "encounter" }
    original_status = encounter_entry["status"].dup
    original_key = encounter_entry["key"].dup

    mapping = Rook::Ingest::ReportMapping.new(hash)
    encounter = mapping.resources.find { |spec| spec.kind == "encounter" }

    refute encounter_entry["key"].frozen?, "caller key array must not be frozen by ReportMapping.new"
    encounter_entry["status"] = "in-progress"
    encounter_entry["key"] << "dx_code"
    refute_equal "in-progress", encounter.status
    assert_equal original_status, encounter.status
    assert_equal original_key, encounter.key
    assert encounter.status.frozen?
    assert encounter.key.frozen?
  end

  def test_rejects_encounter_class_wrong_case
    hash = valid_hash.dup
    encounter = hash["resources"].find { |entry| entry["kind"] == "encounter" }
    encounter["class"] = "amb"
    assert_invalid_mapping(hash)
  end

  def test_rejects_codes_value_not_absolute_uri
    hash = valid_hash.dup
    column = hash["columns"].find { |entry| entry["name"] == "dx_system" }
    column["codes"] = { "ICD-10-CM" => "icd10" }
    assert_invalid_mapping(hash)
  end

  def test_rejects_patient_column_declaring_codes
    hash = valid_hash.dup
    column = hash["columns"].find { |entry| entry["name"] == "patient_id" }
    column["codes"] = { "x" => "http://example.invalid/x" }
    assert_invalid_mapping(hash)
  end

  def test_rejects_unknown_top_level_key
    assert_invalid_mapping(valid_hash.merge("bogus" => 1))
  end

  def test_rejects_unknown_column_key
    hash = valid_hash.dup
    hash["columns"][0] = hash["columns"][0].merge("codez" => "nope")
    assert_invalid_mapping(hash)
  end

  def test_rejects_unknown_resource_key
    hash = valid_hash.dup
    hash["resources"][0] = hash["resources"][0].merge("bogus" => 1)
    assert_invalid_mapping(hash)
  end

  def test_rejects_name_with_leading_or_trailing_whitespace
    assert_invalid_mapping(valid_hash.merge("name" => " encounters "))
  end

  def test_rejects_version_with_leading_or_trailing_whitespace
    assert_invalid_mapping(valid_hash.merge("version" => " 1 "))
  end

  def test_name_and_version_are_frozen_after_load
    mapping = Rook::Ingest::ReportMapping.load(write_mapping_file(REFERENCE_YAML))
    assert mapping.name.frozen?
    assert mapping.version.frozen?
  end

  def test_load_raises_for_missing_file
    error = assert_raises(Rook::Ingest::InvalidMappingError) do
      Rook::Ingest::ReportMapping.load("/no/such/missing-encounters.yml")
    end
    assert_includes error.message, "missing-encounters.yml"
  end

  def test_load_raises_for_yaml_syntax_error
    path = write_mapping_file("name: [\n")
    error = assert_raises(Rook::Ingest::InvalidMappingError) { Rook::Ingest::ReportMapping.load(path) }
    assert_includes error.message, File.basename(path)
  end

  def test_load_raises_for_yaml_alias
    yaml = <<~YAML
      name: encounters
      version: "1"
      columns: &cols
        - { name: patient_id, type: text }
      resources:
        - kind: encounter
          patient: patient_id
          date: visit_date
          key: [patient_id]
          status: finished
          class: AMB
    YAML
    error = assert_raises(Rook::Ingest::InvalidMappingError) do
      Rook::Ingest::ReportMapping.load(write_mapping_file(yaml))
    end
    refute_empty error.message
  end

  def test_load_raises_for_disallowed_yaml_class
    yaml = <<~YAML
      name: 2025-01-01
      version: "1"
      columns:
        - { name: patient_id, type: text }
      resources:
        - kind: encounter
          patient: patient_id
          date: visit_date
          key: [patient_id]
          status: finished
          class: AMB
    YAML
    path = write_mapping_file(yaml)
    error = assert_raises(Rook::Ingest::InvalidMappingError) { Rook::Ingest::ReportMapping.load(path) }
    assert_includes error.message, File.basename(path)
  end

  def test_rejects_encounter_diagnosis_without_encounter_in_mapping
    hash = valid_hash.dup
    hash["resources"] = hash["resources"].reject { |entry| entry["kind"] == "encounter" }
    assert_invalid_mapping(hash)
  end

  def test_encounter_diagnosis_patient_must_match_encounter_patient_column
    hash = valid_hash.dup
    hash["columns"] << { "name" => "other_patient", "type" => "text" }
    diagnosis = hash["resources"].find { |entry| entry["kind"] == "encounter_diagnosis" }
    diagnosis["patient"] = "other_patient"
    assert_invalid_mapping(hash)
  end

  def test_encounter_diagnosis_date_must_match_encounter_date_column
    hash = valid_hash.dup
    hash["columns"] << { "name" => "service_date", "type" => "date", "format" => "%Y-%m-%d" }
    diagnosis = hash["resources"].find { |entry| entry["kind"] == "encounter_diagnosis" }
    diagnosis["date"] = "service_date"
    assert_invalid_mapping(hash)
  end

  def test_encounter_diagnosis_code_must_differ_from_system_column
    hash = valid_hash.dup
    diagnosis = hash["resources"].find { |entry| entry["kind"] == "encounter_diagnosis" }
    diagnosis["code"] = "dx_system"
    assert_invalid_mapping(hash)
  end

  def test_encounter_diagnosis_code_must_differ_from_patient_column
    hash = valid_hash.dup
    diagnosis = hash["resources"].find { |entry| entry["kind"] == "encounter_diagnosis" }
    diagnosis["code"] = "patient_id"
    assert_invalid_mapping(hash)
  end

  def test_rejects_codes_value_with_trailing_whitespace_on_uri
    hash = valid_hash.dup
    column = hash["columns"].find { |entry| entry["name"] == "dx_system" }
    column["codes"] = { "ICD-10-CM" => "http://hl7.org/fhir/sid/icd-10-cm " }
    assert_invalid_mapping(hash)
  end

  def test_rejects_codes_value_bare_urn_scheme
    hash = valid_hash.dup
    column = hash["columns"].find { |entry| entry["name"] == "dx_system" }
    column["codes"] = { "X" => "urn:" }
    assert_invalid_mapping(hash)
  end

  def test_rejects_codes_value_bare_http_scheme
    hash = valid_hash.dup
    column = hash["columns"].find { |entry| entry["name"] == "dx_system" }
    column["codes"] = { "X" => "http://" }
    assert_invalid_mapping(hash)
  end

  def test_rejects_codes_key_with_control_character
    hash = valid_hash.dup
    column = hash["columns"].find { |entry| entry["name"] == "dx_system" }
    column["codes"] = { "a\nb" => "http://example.invalid/a" }
    assert_invalid_mapping(hash)
  end

  def test_rejects_column_name_with_leading_whitespace
    hash = valid_hash.dup
    hash["columns"][0]["name"] = " X"
    assert_invalid_mapping(hash)
  end

  def test_rejects_column_name_that_is_only_whitespace
    hash = valid_hash.dup
    hash["columns"][0]["name"] = "   "
    assert_invalid_mapping(hash)
  end

  def test_rejects_column_name_with_embedded_control_character
    hash = valid_hash.dup
    hash["columns"][0]["name"] = "a\nb"
    assert_invalid_mapping(hash)
  end

  def test_load_raises_for_empty_mapping_file_naming_basename
    file = Tempfile.new([ "empty-mapping", ".yml" ])
    file.close
    error = assert_raises(Rook::Ingest::InvalidMappingError) do
      Rook::Ingest::ReportMapping.load(file.path)
    end
    assert_includes error.message, File.basename(file.path)
  end

  def test_columns_and_column_names_are_frozen_after_load
    mapping = Rook::Ingest::ReportMapping.load(write_mapping_file(REFERENCE_YAML))
    assert mapping.columns.frozen?
    assert mapping.columns.first.frozen?
  end

  def test_load_reads_utf8_regardless_of_default_external_encoding
    yaml = REFERENCE_YAML.gsub("department_code", "département")
    path = write_mapping_file(yaml)
    previous_external = Encoding.default_external
    previous_verbose = Warning[:deprecated]
    begin
      Warning[:deprecated] = false
      Encoding.default_external = "US-ASCII"
      mapping = Rook::Ingest::ReportMapping.load(path)
      assert_includes mapping.columns, "département"
    ensure
      Encoding.default_external = previous_external
      Warning[:deprecated] = previous_verbose
    end
  end

  def test_load_raises_for_invalid_utf8_bytes_in_mapping_file
    file = Tempfile.new([ "bad-encoding", ".yml" ])
    File.binwrite(file.path, "name: bad\nversion: \"1\"\n\xFFcolumns: []\n")
    file.close
    error = assert_raises(Rook::Ingest::InvalidMappingError) do
      Rook::Ingest::ReportMapping.load(file.path)
    end
    assert_includes error.message, File.basename(file.path)
  end

  private

  def date_columns_with(format)
    [
      { "name" => "patient_id", "type" => "text" },
      { "name" => "visit_date", "type" => "date", "format" => format },
      { "name" => "department_code", "type" => "text" },
      { "name" => "dx_code", "type" => "text" },
      { "name" => "dx_system", "type" => "text",
        "codes" => { "ICD-10-CM" => "http://hl7.org/fhir/sid/icd-10-cm" } }
    ]
  end

  def valid_hash
    YAML.safe_load(REFERENCE_YAML, permitted_classes: [], aliases: false)
  end

  def assert_invalid_mapping(hash)
    error = assert_raises(Rook::Ingest::InvalidMappingError) { Rook::Ingest::ReportMapping.new(hash) }
    refute_empty error.message
  end

  def write_mapping_file(yaml)
    file = Tempfile.new([ "mapping", ".yml" ])
    file.write(yaml)
    file.close
    file.path
  end
end
