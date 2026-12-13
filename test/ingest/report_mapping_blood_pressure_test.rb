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
