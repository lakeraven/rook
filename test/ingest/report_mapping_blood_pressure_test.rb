# frozen_string_literal: true

require "test_helper"
require "rook/ingest/report_mapping"
require "yaml"

# The +blood_pressure+ report-extract kind (vitals): mapping validation.
class Rook::Ingest::ReportMappingBloodPressureTest < Minitest::Test
  REPO_ETC = File.expand_path("../../etc/report_mappings", __dir__)
  BP_COLUMN_KEYS = %w[patient date systolic diastolic unit].freeze

  VITALS_MAPPING_YAML = <<~YAML
    name: vitals-test
    version: "1"
    columns:
      - { name: patient_id, type: text }
      - { name: visit_date, type: date, format: "%Y-%m-%d" }
      - { name: department_code, type: text }
      - { name: systolic_bp, type: decimal }
      - { name: diastolic_bp, type: decimal }
      - { name: bp_unit, type: text }
      - { name: other_patient, type: text }
      - { name: reading_date, type: date, format: "%Y-%m-%d" }
      - { name: note, type: text }
      - { name: pulse, type: decimal }
    resources:
      - kind: encounter
        patient: patient_id
        date: visit_date
        key: [patient_id, visit_date, department_code]
        status: finished
        class: AMB
      - kind: blood_pressure
        patient: patient_id
        date: visit_date
        systolic: systolic_bp
        diastolic: diastolic_bp
        unit: bp_unit
  YAML

  def test_blood_pressure_mapping_loads_with_expected_resource_shape
    bp = vitals_mapping.resources.find { |spec| spec.kind == "blood_pressure" }
    refute_nil bp
    assert_equal "patient_id", bp.patient
    assert_equal "visit_date", bp.date
    assert_equal "systolic_bp", bp.systolic
    assert_equal "diastolic_bp", bp.diastolic
    assert_equal "bp_unit", bp.unit
  end

  def test_blood_pressure_mapping_keeps_its_encounter_entry
    kinds = vitals_mapping.resources.map(&:kind).sort
    assert_equal %w[blood_pressure encounter], kinds
  end

  def test_blood_pressure_entry_may_precede_the_encounter_entry
    hash = vitals_hash
    hash["resources"].reverse!
    mapping = Rook::Ingest::ReportMapping.new(hash)
    assert_equal %w[blood_pressure encounter], mapping.resources.map(&:kind)
  end

  def test_blood_pressure_rejects_unknown_resource_key
    hash = vitals_hash
    bp_entry(hash)["bogus"] = 1
    assert_invalid_mapping(hash, /unknown resource key/)
  end

  # Keys other kinds accept are not blood_pressure keys.
  %w[code system value key status class].each do |key|
    define_method(:"test_blood_pressure_rejects_#{key}_key") do
      hash = vitals_hash
      bp_entry(hash)[key] = "note"
      assert_invalid_mapping(hash, /unknown resource key/)
    end
  end

  BP_COLUMN_KEYS.each do |key|
    define_method(:"test_blood_pressure_rejects_missing_#{key}") do
      hash = vitals_hash
      bp_entry(hash).delete(key)
      assert_invalid_mapping(hash, /\b#{key}\b/)
    end
  end

  def test_blood_pressure_requires_an_encounter_entry
    hash = vitals_hash
    hash["resources"].reject! { |entry| entry["kind"] == "encounter" }
    assert_invalid_mapping(hash, [ /encounter/, /requires/ ])
  end

  def test_blood_pressure_patient_must_match_the_encounter_patient_column
    hash = vitals_hash
    bp_entry(hash)["patient"] = "other_patient"
    assert_invalid_mapping(hash, [ /patient/, /encounter/ ])
  end

  def test_blood_pressure_date_must_match_the_encounter_date_column
    hash = vitals_hash
    bp_entry(hash)["date"] = "reading_date"
    assert_invalid_mapping(hash, [ /date/, /encounter/ ])
  end

  %w[systolic diastolic unit].each do |key|
    define_method(:"test_blood_pressure_rejects_undeclared_#{key}_column") do
      hash = vitals_hash
      bp_entry(hash)[key] = "not_a_column"
      assert_invalid_mapping(hash, /undeclared/)
    end
  end

  # Every pair of the five columns. Several pairs also break a type rule
  # (unit naming the systolic column, systolic naming the patient column);
  # the message must still say the columns differ, not name a type.
  BP_COLUMN_KEYS.combination(2).each do |first, second|
    next if [ first, second ] == %w[patient date]

    define_method(:"test_blood_pressure_rejects_#{second}_naming_the_#{first}_column") do
      hash = vitals_hash
      entry = bp_entry(hash)
      entry[second] = entry[first]
      error = assert_invalid_mapping(hash, /differ|distinct/)
      refute_match(/must be type/, error.message)
    end
  end

  %w[systolic diastolic].each do |key|
    define_method(:"test_blood_pressure_#{key}_must_be_a_decimal_column") do
      hash = vitals_hash
      bp_entry(hash)[key] = "note"
      assert_invalid_mapping(hash, [ /#{key}/, /note/, /decimal/ ])
    end
  end

  def test_blood_pressure_unit_must_be_a_text_column
    hash = vitals_hash
    bp_entry(hash)["unit"] = "pulse"
    assert_invalid_mapping(hash, [ /unit/, /pulse/, /text/ ])
  end

  def test_blood_pressure_unit_column_cannot_declare_codes
    hash = vitals_hash
    column = hash["columns"].find { |entry| entry["name"] == "bp_unit" }
    column["codes"] = { "mm[Hg]" => "http://unitsofmeasure.org" }
    assert_invalid_mapping(hash, [ /unit/, /bp_unit/, /codes/ ])
  end

  def test_rejects_two_blood_pressure_entries
    hash = vitals_hash
    hash["resources"] << bp_entry(hash).dup
    assert_invalid_mapping(hash, /duplicate resource kind blood_pressure/)
  end

  def test_reference_vitals_mapping_file_loads
    mapping = Rook::Ingest::ReportMapping.load(File.join(REPO_ETC, "vitals.yml"))
    assert_equal "vitals", mapping.name
    assert_equal "1", mapping.version
    assert_equal %w[patient_id visit_date department_code systolic_bp diastolic_bp bp_unit], mapping.columns
    assert_equal "text", mapping.column_type("patient_id")
    assert_equal "date", mapping.column_type("visit_date")
    assert_equal "%Y-%m-%d", mapping.column("visit_date").format
    assert_equal "text", mapping.column_type("department_code")
    assert_equal "decimal", mapping.column_type("systolic_bp")
    assert_equal "decimal", mapping.column_type("diastolic_bp")
    assert_equal "text", mapping.column_type("bp_unit")
  end

  def test_reference_vitals_mapping_declares_an_encounter_and_a_blood_pressure
    mapping = Rook::Ingest::ReportMapping.load(File.join(REPO_ETC, "vitals.yml"))
    assert_equal %w[blood_pressure encounter], mapping.resources.map(&:kind).sort
    encounter = mapping.resources.find { |spec| spec.kind == "encounter" }
    assert_equal %w[patient_id visit_date department_code], encounter.key
    assert_equal "finished", encounter.status
    assert_equal "AMB", encounter.class_code
    bp = mapping.resources.find { |spec| spec.kind == "blood_pressure" }
    assert_equal "patient_id", bp.patient
    assert_equal "visit_date", bp.date
    assert_equal "systolic_bp", bp.systolic
    assert_equal "diastolic_bp", bp.diastolic
    assert_equal "bp_unit", bp.unit
  end

  # -- Encounter class the engine can judge --------------------------------
  #
  # The engine excludes a reading by its visit's class for IMP, SS and
  # OBSENC only; the clinic-code route needs a code a report-extract
  # Encounter never carries. A class outside the five visit classes would
  # let a reading through unjudged, so the mapping refuses it.

  BP_ENCOUNTER_CLASSES = %w[AMB VR IMP SS OBSENC].freeze
  BP_UNJUDGED_CLASSES = %w[EMER ACUTE NONAC HH FLD PRENC].freeze

  BP_ENCOUNTER_CLASSES.each do |class_code|
    define_method(:"test_blood_pressure_mapping_loads_with_encounter_class_#{class_code}") do
      hash = vitals_hash
      encounter_entry(hash)["class"] = class_code
      mapping = Rook::Ingest::ReportMapping.new(hash)
      encounter = mapping.resources.find { |spec| spec.kind == "encounter" }
      assert_equal class_code, encounter.class_code
      assert_equal %w[blood_pressure encounter], mapping.resources.map(&:kind).sort
    end
  end

  BP_UNJUDGED_CLASSES.each do |class_code|
    define_method(:"test_blood_pressure_mapping_rejects_encounter_class_#{class_code}") do
      hash = vitals_hash
      encounter_entry(hash)["class"] = class_code
      assert_invalid_mapping(hash, [ /\b#{class_code}\b/, /blood_pressure/ ])
    end

    define_method(:"test_blood_pressure_before_encounter_rejects_encounter_class_#{class_code}") do
      hash = vitals_hash
      encounter_entry(hash)["class"] = class_code
      hash["resources"].reverse!
      assert_invalid_mapping(hash, [ /\b#{class_code}\b/, /blood_pressure/ ])
    end

    define_method(:"test_mapping_without_blood_pressure_accepts_encounter_class_#{class_code}") do
      hash = vitals_hash
      hash["resources"].reject! { |entry| entry["kind"] == "blood_pressure" }
      encounter_entry(hash)["class"] = class_code
      mapping = Rook::Ingest::ReportMapping.new(hash)
      assert_equal [ class_code ], mapping.resources.map(&:class_code)
    end
  end

  def test_emergency_encounter_with_a_diagnosis_entry_still_loads
    hash = vitals_hash
    hash["resources"].reject! { |entry| entry["kind"] == "blood_pressure" }
    encounter_entry(hash)["class"] = "EMER"
    hash["columns"] << { "name" => "dx_code", "type" => "text" }
    hash["columns"] << {
      "name" => "dx_system", "type" => "text", "codes" => { "ICD-10-CM" => "http://hl7.org/fhir/sid/icd-10-cm" }
    }
    hash["resources"] << {
      "kind" => "encounter_diagnosis", "patient" => "patient_id", "date" => "visit_date",
      "code" => "dx_code", "system" => "dx_system"
    }
    mapping = Rook::Ingest::ReportMapping.new(hash)
    assert_equal %w[encounter encounter_diagnosis], mapping.resources.map(&:kind).sort
    assert_equal "EMER", mapping.resources.find { |spec| spec.kind == "encounter" }.class_code
  end

  # -- BP columns belong to the BP entry -----------------------------------
  #
  # One cell read as both a pressure and a lab result (or its unit) would
  # put the same number in two measures. Patient and date stay shared.

  def test_lab_with_its_own_columns_loads_beside_blood_pressure
    mapping = Rook::Ingest::ReportMapping.new(vitals_hash_with_lab)
    assert_equal %w[blood_pressure encounter lab], mapping.resources.map(&:kind).sort
    lab = mapping.resources.find { |spec| spec.kind == "lab" }
    assert_equal "patient_id", lab.patient
    assert_equal "visit_date", lab.date
    assert_equal "result_value", lab.value
    assert_equal "result_unit", lab.unit
  end

  def test_lab_value_cannot_name_the_blood_pressure_systolic_column
    hash = vitals_hash_with_lab
    lab_entry(hash)["value"] = "systolic_bp"
    assert_invalid_mapping(hash, [ /\bsystolic_bp\b/, /blood_pressure/ ])
  end

  def test_lab_value_cannot_name_the_blood_pressure_diastolic_column
    hash = vitals_hash_with_lab
    lab_entry(hash)["value"] = "diastolic_bp"
    assert_invalid_mapping(hash, [ /\bdiastolic_bp\b/, /blood_pressure/ ])
  end

  def test_lab_unit_cannot_name_the_blood_pressure_unit_column
    hash = vitals_hash_with_lab
    lab_entry(hash)["unit"] = "bp_unit"
    assert_invalid_mapping(hash, [ /\bbp_unit\b/, /blood_pressure/ ])
  end

  def test_lab_entry_before_blood_pressure_cannot_name_the_systolic_column
    hash = vitals_hash_with_lab
    lab_entry(hash)["value"] = "systolic_bp"
    hash["resources"].reverse!
    assert_invalid_mapping(hash, [ /\bsystolic_bp\b/, /blood_pressure/ ])
  end

  def test_encounter_key_cannot_name_the_blood_pressure_unit_column
    hash = vitals_hash
    encounter_entry(hash)["key"] = %w[patient_id visit_date bp_unit]
    assert_invalid_mapping(hash, [ /\bbp_unit\b/, /blood_pressure/ ])
  end

  # A patient id read from a pressure or unit cell is a cross-wired mapping.
  %w[lab procedure].each do |kind|
    %w[systolic_bp diastolic_bp bp_unit].each do |column|
      define_method(:"test_#{kind}_patient_cannot_name_the_blood_pressure_#{column}_column") do
        hash = vitals_hash_with_lab_and_procedure
        kind_entry(hash, kind)["patient"] = column
        assert_invalid_mapping(hash, [ /\b#{column}\b/, /blood_pressure/ ])
      end
    end

    define_method(:"test_#{kind}_entry_before_blood_pressure_cannot_name_the_unit_column_as_patient") do
      hash = vitals_hash_with_lab_and_procedure
      kind_entry(hash, kind)["patient"] = "bp_unit"
      hash["resources"].reverse!
      assert_invalid_mapping(hash, [ /\bbp_unit\b/, /blood_pressure/ ])
    end
  end

  def test_lab_and_procedure_on_their_own_patient_column_load_beside_blood_pressure
    hash = vitals_hash_with_lab_and_procedure
    kind_entry(hash, "lab")["patient"] = "other_patient"
    kind_entry(hash, "procedure")["patient"] = "other_patient"
    mapping = Rook::Ingest::ReportMapping.new(hash)
    assert_equal %w[blood_pressure encounter lab procedure], mapping.resources.map(&:kind).sort
  end

  def test_lab_patient_may_name_a_text_column_when_no_blood_pressure_entry_names_it
    hash = vitals_hash_with_lab_and_procedure
    hash["resources"].reject! { |entry| entry["kind"] == "blood_pressure" }
    kind_entry(hash, "lab")["patient"] = "bp_unit"
    mapping = Rook::Ingest::ReportMapping.new(hash)
    assert_equal "bp_unit", mapping.resources.find { |spec| spec.kind == "lab" }.patient
  end

  def test_lab_may_share_its_value_column_when_no_blood_pressure_entry_names_it
    hash = vitals_hash_with_lab
    hash["resources"].reject! { |entry| entry["kind"] == "blood_pressure" }
    lab_entry(hash)["value"] = "systolic_bp"
    mapping = Rook::Ingest::ReportMapping.new(hash)
    assert_equal "systolic_bp", mapping.resources.find { |spec| spec.kind == "lab" }.value
  end

  private

  def vitals_hash
    YAML.safe_load(VITALS_MAPPING_YAML, permitted_classes: [], aliases: false)
  end

  def vitals_mapping
    Rook::Ingest::ReportMapping.new(vitals_hash)
  end

  def bp_entry(hash)
    hash["resources"].find { |entry| entry["kind"] == "blood_pressure" }
  end

  def encounter_entry(hash)
    hash["resources"].find { |entry| entry["kind"] == "encounter" }
  end

  def lab_entry(hash)
    hash["resources"].find { |entry| entry["kind"] == "lab" }
  end

  # The vitals mapping plus a lab entry on columns of its own.
  def vitals_hash_with_lab
    hash = vitals_hash
    hash["columns"].push(
      { "name" => "lab_code", "type" => "text" },
      { "name" => "lab_system", "type" => "text", "codes" => { "LOINC" => "http://loinc.org" } },
      { "name" => "result_value", "type" => "decimal" },
      { "name" => "result_unit", "type" => "text" }
    )
    hash["resources"] << {
      "kind" => "lab", "patient" => "patient_id", "date" => "visit_date", "code" => "lab_code",
      "system" => "lab_system", "value" => "result_value", "unit" => "result_unit"
    }
    hash
  end

  def kind_entry(hash, kind)
    hash["resources"].find { |entry| entry["kind"] == kind }
  end

  # The vitals mapping plus a lab entry and a procedure entry on columns of
  # their own.
  def vitals_hash_with_lab_and_procedure
    hash = vitals_hash_with_lab
    hash["columns"].push(
      { "name" => "procedure_code", "type" => "text" },
      { "name" => "procedure_system", "type" => "text", "codes" => { "CPT" => "http://www.ama-assn.org/go/cpt" } }
    )
    hash["resources"] << {
      "kind" => "procedure", "patient" => "patient_id", "date" => "visit_date",
      "code" => "procedure_code", "system" => "procedure_system"
    }
    hash
  end

  # "unknown resource kind" is also an InvalidMappingError. It is never the
  # rejection under test here, so it cannot stand in for one.
  def assert_invalid_mapping(hash, pattern)
    error = assert_raises(Rook::Ingest::InvalidMappingError) { Rook::Ingest::ReportMapping.new(hash) }
    refute_match(/unknown resource kind/, error.message)
    Array(pattern).each do |expected|
      assert_match expected, error.message
    end
    error
  end
end
