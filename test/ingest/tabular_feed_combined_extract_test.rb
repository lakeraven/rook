# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/crs/population"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "tmpdir"

# One extract that carries a visit's diagnoses (or labs, or procedures) and
# its blood pressure readings. The rows are denormalised: a visit with two
# diagnoses and one reading repeats the reading, and a visit with one
# diagnosis and two readings repeats the diagnosis. In a mapping that has a
# +blood_pressure+ entry a repeated value adds nothing and the resource keeps
# the first row's lineage. A mapping without one keeps every duplicate rule.
class Rook::Ingest::TabularFeedCombinedExtractTest < Minitest::Test
  SOURCE = Rook::SourceDescriptor.new(id: "epic-reports-a", platform: :epic, channel: :report_extract)
  ICD10CM = "http://hl7.org/fhir/sid/icd-10-cm"
  LOINC = "http://loinc.org"
  CPT = "http://www.ama-assn.org/go/cpt"
  BP_PANEL = "85354-9"
  YEAR_2025 = (Date.new(2025, 1, 1)..Date.new(2025, 12, 31))
  VISIT_COLUMNS = [
    { "name" => "patient_id", "type" => "text" },
    { "name" => "visit_date", "type" => "date", "format" => "%Y-%m-%d" },
    { "name" => "department_code", "type" => "text" }
  ].freeze
  ENCOUNTER_ENTRY = {
    "kind" => "encounter", "patient" => "patient_id", "date" => "visit_date",
    "key" => %w[patient_id visit_date department_code], "status" => "finished", "class" => "AMB"
  }.freeze
  KIND_COLUMNS = {
    "encounter_diagnosis" => [
      { "name" => "dx_code", "type" => "text" },
      { "name" => "dx_system", "type" => "text", "codes" => { "ICD-10-CM" => ICD10CM } }
    ],
    "lab" => [
      { "name" => "lab_code", "type" => "text" },
      { "name" => "lab_system", "type" => "text", "codes" => { "LOINC" => LOINC } },
      { "name" => "result_value", "type" => "decimal" },
      { "name" => "result_unit", "type" => "text" }
    ],
    "procedure" => [
      { "name" => "procedure_code", "type" => "text" },
      { "name" => "procedure_system", "type" => "text", "codes" => { "CPT" => CPT } }
    ],
    "blood_pressure" => [
      { "name" => "systolic_bp", "type" => "decimal" },
      { "name" => "diastolic_bp", "type" => "decimal" },
      { "name" => "bp_unit", "type" => "text" }
    ]
  }.freeze
  KIND_ENTRIES = {
    "encounter_diagnosis" => { "code" => "dx_code", "system" => "dx_system" },
    "lab" => { "code" => "lab_code", "system" => "lab_system", "value" => "result_value", "unit" => "result_unit" },
    "procedure" => { "code" => "procedure_code", "system" => "procedure_system" },
    "blood_pressure" => { "systolic" => "systolic_bp", "diastolic" => "diastolic_bp", "unit" => "bp_unit" }
  }.freeze
  DEFAULT_CELLS = {
    "patient_id" => "pt-0001", "visit_date" => "2025-01-15", "department_code" => "SITE-01",
    "dx_code" => "I10", "dx_system" => "ICD-10-CM",
    "lab_code" => "4548-4", "lab_system" => "LOINC", "result_value" => "7.2", "result_unit" => "%",
    "procedure_code" => "99213", "procedure_system" => "CPT",
    "systolic_bp" => "128", "diastolic_bp" => "82", "bp_unit" => "mm[Hg]"
  }.freeze

  # -- Diagnoses beside readings (end to end) --------------------------------

  # (a) Two diagnoses, one reading: the reading repeats on both rows.
  def test_two_diagnoses_and_one_reading_on_one_visit_load
    resources = load_rows("encounter_diagnosis", [ { dx_code: "I10" }, { dx_code: "E11.9" } ])
    assert_equal 1, encounters(resources).size
    assert_equal %w[I10 E11.9], conditions(resources).map { |c| code_of(c) }
    assert_equal [ [ 128, 82 ] ], readings(resources)
    assert_equal 4, resources.size
    assert_equal [ 1 ], blood_pressures(resources).map { |o| row_of(o) }
    assert_equal [ 1, 2 ], conditions(resources).map { |c| row_of(c) }
    assert_all_reference_the_one_encounter(resources)
  end

  # (b) One diagnosis, two readings: the diagnosis repeats on both rows.
  def test_one_diagnosis_and_two_readings_on_one_visit_load
    resources = load_rows("encounter_diagnosis", one_diagnosis_two_readings)
    assert_equal 1, encounters(resources).size
    assert_equal %w[I10], conditions(resources).map { |c| code_of(c) }
    assert_equal [ [ 150, 95 ], [ 128, 82 ] ], readings(resources)
    assert_equal 4, resources.size
    assert_equal [ 1 ], conditions(resources).map { |c| row_of(c) }
    assert_equal [ 1, 2 ], blood_pressures(resources).map { |o| row_of(o) }
    assert_all_reference_the_one_encounter(resources)
  end

  # (c) Two diagnoses x two readings, four rows.
  def test_two_diagnoses_cross_two_readings_on_one_visit_load
    rows = [
      { dx_code: "I10", systolic_bp: "150", diastolic_bp: "95" },
      { dx_code: "I10", systolic_bp: "128", diastolic_bp: "82" },
      { dx_code: "E11.9", systolic_bp: "150", diastolic_bp: "95" },
      { dx_code: "E11.9", systolic_bp: "128", diastolic_bp: "82" }
    ]
    resources = load_rows("encounter_diagnosis", rows)
    assert_equal 1, encounters(resources).size
    assert_equal %w[I10 E11.9], conditions(resources).map { |c| code_of(c) }
    assert_equal [ [ 150, 95 ], [ 128, 82 ] ], readings(resources)
    assert_equal 5, resources.size
    assert_equal [ 1, 3 ], conditions(resources).map { |c| row_of(c) }
    assert_equal [ 1, 2 ], blood_pressures(resources).map { |o| row_of(o) }
    assert_all_reference_the_one_encounter(resources)
  end

  def test_combined_extract_resource_ids_are_unique
    rows = [
      { dx_code: "I10", systolic_bp: "150", diastolic_bp: "95" },
      { dx_code: "E11.9", systolic_bp: "128", diastolic_bp: "82" },
      { dx_code: "I10", systolic_bp: "128", diastolic_bp: "82" }
    ]
    ids = load_rows("encounter_diagnosis", rows).map { |r| [ r["resourceType"], r["id"] ] }
    assert_equal 5, ids.size
    assert_equal ids.uniq, ids
  end

  def test_a_second_visit_in_a_combined_extract_keeps_its_own_resources
    rows = [
      { dx_code: "I10" },
      { dx_code: "E11.9" },
      { visit_date: "2025-02-01", dx_code: "I10" }
    ]
    resources = load_rows("encounter_diagnosis", rows)
    assert_equal 2, encounters(resources).size
    assert_equal 3, conditions(resources).size
    assert_equal [ [ 128, 82 ], [ 128, 82 ] ], readings(resources)
    assert_equal [ 1, 3 ], blood_pressures(resources).map { |o| row_of(o) }
  end

  def test_population_reads_both_readings_of_a_visit_with_one_repeated_diagnosis
    patient = { "resourceType" => "Patient", "id" => "pt-0001" }
    resources = load_rows("encounter_diagnosis", one_diagnosis_two_readings)
    record = Rook::Crs::Population.new([ patient ] + resources).record("pt-0001")
    assert_equal(
      [
        { date: Date.new(2025, 1, 15), systolic: 150, diastolic: 95 },
        { date: Date.new(2025, 1, 15), systolic: 128, diastolic: 82 }
      ],
      record.last_day_bps(YEAR_2025)
    )
  end

  # -- Procedures beside readings --------------------------------------------

  def test_repeated_procedure_beside_two_readings_is_one_procedure
    rows = [ { systolic_bp: "150", diastolic_bp: "95" }, { systolic_bp: "128", diastolic_bp: "82" } ]
    resources = load_rows("procedure", rows)
    procedures = resources.select { |r| r["resourceType"] == "Procedure" }
    assert_equal 1, encounters(resources).size
    assert_equal 1, procedures.size
    assert_equal 1, row_of(procedures.first)
    assert_equal [ [ 150, 95 ], [ 128, 82 ] ], readings(resources)
  end

  def test_two_procedures_beside_one_reading_is_one_reading
    resources = load_rows("procedure", [ { procedure_code: "99213" }, { procedure_code: "99214" } ])
    procedures = resources.select { |r| r["resourceType"] == "Procedure" }
    assert_equal %w[99213 99214], procedures.map { |p| code_of(p) }
    assert_equal [ [ 128, 82 ] ], readings(resources)
    assert_equal [ 1 ], blood_pressures(resources).map { |o| row_of(o) }
  end

  # -- Labs beside readings ---------------------------------------------------

  def test_repeated_lab_with_equal_value_and_unit_beside_two_readings_is_one_lab
    rows = [ { systolic_bp: "150", diastolic_bp: "95" }, { systolic_bp: "128", diastolic_bp: "82" } ]
    resources = load_rows("lab", rows)
    assert_equal 1, labs(resources).size
    assert_equal 1, row_of(labs(resources).first)
    assert_equal 7.2, labs(resources).first.dig("valueQuantity", "value")
    assert_equal [ [ 150, 95 ], [ 128, 82 ] ], readings(resources)
  end

  { "7" => "7.0", "7.2" => "7.20", "140.0" => "140" }.each do |first, second|
    define_method(:"test_repeated_lab_collapses_when_value_spelling_differs_#{first.tr(".", "_")}_#{second.tr(".", "_")}") do
      rows = [
        { result_value: first, systolic_bp: "150", diastolic_bp: "95" },
        { result_value: second, systolic_bp: "128", diastolic_bp: "82" }
      ]
      resources = load_rows("lab", rows)
      assert_equal 1, labs(resources).size
      assert_equal 1, row_of(labs(resources).first)
      assert_equal 2, blood_pressures(resources).size
    end
  end

  def test_repeated_lab_with_a_different_value_still_rejects
    rows = [
      { systolic_bp: "150", diastolic_bp: "95" },
      { patient_id: "pt-0002" },
      { result_value: "8.1", systolic_bp: "128", diastolic_bp: "82" }
    ]
    error = assert_rejected("lab", rows)
    assert_equal 3, error.row
    assert_equal "lab_code", error.column
    assert_includes error.message, "row 3"
    assert_includes error.message, "duplicate"
    refute_includes error.message, "8.1"
    refute_includes error.message, "4548-4"
  end

  def test_repeated_lab_with_a_different_unit_still_rejects
    rows = [
      { systolic_bp: "150", diastolic_bp: "95" },
      { result_unit: "mmol/mol", systolic_bp: "128", diastolic_bp: "82" }
    ]
    error = assert_rejected("lab", rows)
    assert_equal 2, error.row
    assert_equal "lab_code", error.column
    assert_includes error.message, "row 2"
    assert_includes error.message, "duplicate"
    refute_includes error.message, "mmol/mol"
  end

  # A conflicting result is a rejection even when the reading repeats too.
  def test_repeated_lab_with_a_different_value_rejects_when_the_reading_also_repeats
    error = assert_rejected("lab", [ {}, { result_value: "8.1" } ])
    assert_equal 2, error.row
    assert_equal "lab_code", error.column
    assert_includes error.message, "duplicate"
  end

  def test_block_never_called_when_a_later_row_conflicts_with_an_earlier_lab
    yielded = 0
    rows = [ { systolic_bp: "150", diastolic_bp: "95" }, { result_value: "8.1" } ]
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract("lab", rows) { |feed| feed.each_resource { |_| yielded += 1 } }
    end
    assert_equal 0, yielded
    assert_equal "lab_code", error.column
  end

  # -- Mappings without a blood_pressure entry keep every duplicate rule ------

  def test_without_blood_pressure_a_repeated_diagnosis_still_rejects
    error = assert_rejected("encounter_diagnosis", [ {}, {} ], blood_pressure: false)
    assert_equal 2, error.row
    assert_equal "dx_code", error.column
    assert_includes error.message, "duplicate condition"
  end

  def test_without_blood_pressure_a_repeated_procedure_still_rejects
    error = assert_rejected("procedure", [ {}, {} ], blood_pressure: false)
    assert_equal 2, error.row
    assert_equal "procedure_code", error.column
    assert_includes error.message, "duplicate"
  end

  def test_without_blood_pressure_a_repeated_identical_lab_still_rejects
    error = assert_rejected("lab", [ {}, {} ], blood_pressure: false)
    assert_equal 2, error.row
    assert_equal "lab_code", error.column
    assert_includes error.message, "duplicate"
  end

  private

  def one_diagnosis_two_readings
    [
      { dx_code: "I10", systolic_bp: "150", diastolic_bp: "95" },
      { dx_code: "I10", systolic_bp: "128", diastolic_bp: "82" }
    ]
  end

  def encounters(resources)
    resources.select { |r| r["resourceType"] == "Encounter" }
  end

  def conditions(resources)
    resources.select { |r| r["resourceType"] == "Condition" }
  end

  def blood_pressures(resources)
    resources.select { |r| r["resourceType"] == "Observation" && code_of(r) == BP_PANEL }
  end

  def labs(resources)
    resources.select { |r| r["resourceType"] == "Observation" && code_of(r) != BP_PANEL }
  end

  def readings(resources)
    blood_pressures(resources).map do |observation|
      observation["component"].map { |entry| entry.dig("valueQuantity", "value") }
    end
  end

  def code_of(resource)
    resource.dig("code", "coding", 0, "code")
  end

  def row_of(resource)
    Rook::Ingest::TabularFeed.lineage(resource)[:row]
  end

  def assert_all_reference_the_one_encounter(resources)
    reference = "Encounter/#{encounters(resources).first["id"]}"
    linked = conditions(resources) + blood_pressures(resources)
    refute_empty linked
    linked.each { |resource| assert_equal reference, resource.dig("encounter", "reference") }
  end

  def assert_rejected(kind, rows, blood_pressure: true)
    assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract(kind, rows, blood_pressure: blood_pressure) { |feed| feed.each_resource.to_a }
    end
  end

  def load_rows(kind, rows)
    with_extract(kind, rows) { |feed| feed.each_resource.to_a }
  end

  # An encounter entry, one entry of +kind+, and (unless told otherwise) a
  # blood_pressure entry, all on one extract.
  def combined_mapping(kind, blood_pressure:)
    kinds = [ kind ] + (blood_pressure ? [ "blood_pressure" ] : [])
    Rook::Ingest::ReportMapping.new(
      "name" => "combined-test",
      "version" => "1",
      "columns" => (VISIT_COLUMNS + kinds.flat_map { |name| KIND_COLUMNS.fetch(name) }).map(&:dup),
      "resources" => [ ENCOUNTER_ENTRY.dup ] + kinds.map do |name|
        { "kind" => name, "patient" => "patient_id", "date" => "visit_date" }.merge(KIND_ENTRIES.fetch(name))
      end
    )
  end

  def with_extract(kind, rows, blood_pressure: true)
    mapping = combined_mapping(kind, blood_pressure: blood_pressure)
    header = mapping.columns
    lines = rows.map do |overrides|
      cells = DEFAULT_CELLS.merge(overrides.transform_keys(&:to_s))
      header.map { |name| cells.fetch(name) }.join(",")
    end
    Dir.mktmpdir do |dir|
      path = File.join(dir, "visits.csv")
      File.write(path, ([ header.join(",") ] + lines).join("\n") + "\n")
      yield Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: SOURCE)
    end
  end
end
