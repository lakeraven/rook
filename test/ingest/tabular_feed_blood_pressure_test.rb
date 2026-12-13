# frozen_string_literal: true

require "test_helper"
require "date"
require "digest"
require "rook/crs/population"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "yaml"
require "tmpdir"

# The +blood_pressure+ report-extract kind (vitals): row validation and the
# Observation each row becomes.
class Rook::Ingest::TabularFeedBloodPressureTest < Minitest::Test
  LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
  LOINC = "http://loinc.org"
  UCUM = "http://unitsofmeasure.org"
  OBS_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
  REPORT_SOURCE_A = Rook::SourceDescriptor.new(id: "epic-reports-a", platform: :epic, channel: :report_extract)
  REPORT_SOURCE_B = Rook::SourceDescriptor.new(id: "epic-reports-b", platform: :epic, channel: :report_extract)
  REPO_ETC = File.expand_path("../../etc/report_mappings", __dir__)
  FHIR_ID_PATTERN = /\A[a-f0-9]{64}\z/
  HEADER = "patient_id,visit_date,department_code,systolic_bp,diastolic_bp,bp_unit"
  YEAR_2025 = (Date.new(2025, 1, 1)..Date.new(2025, 12, 31))

  # -- Resource shape -------------------------------------------------------

  def test_blood_pressure_row_builds_full_observation_shape
    observation = bp_observations([ bp_row ]).first
    refute_nil observation

    assert_equal "final", observation["status"]
    assert_equal(
      [ { "coding" => [ { "system" => OBS_CATEGORY_SYSTEM, "code" => "vital-signs" } ] } ],
      observation["category"]
    )
    assert_equal({ "coding" => [ { "system" => LOINC, "code" => "85354-9" } ] }, observation["code"])
    assert_equal({ "reference" => "Patient/pt-0001" }, observation["subject"])
    assert_equal "2025-01-15", observation["effectiveDateTime"]
    assert_equal "urn:lakeraven:source:epic-reports-a", observation.dig("meta", "source")
    assert_match(FHIR_ID_PATTERN, observation["id"])
  end

  def test_blood_pressure_components_are_systolic_then_diastolic
    observation = bp_observations([ bp_row ]).first
    assert_equal(
      [ component("8480-6", 128), component("8462-4", 82) ],
      observation["component"]
    )
  end

  def test_blood_pressure_observation_has_no_top_level_value_issued_or_absent_reason
    observation = bp_observations([ bp_row ]).first
    assert_empty(observation.keys.select { |key| key.start_with?("value") })
    refute observation.key?("issued")
    refute observation.key?("dataAbsentReason")
  end

  def test_integer_cells_stay_integers
    values = component_values(bp_observations([ bp_row(systolic_bp: "128", diastolic_bp: "82") ]).first)
    assert_equal [ 128, 82 ], values
    values.each { |value| assert_kind_of Integer, value }
  end

  def test_fractional_cells_become_floats
    values = component_values(bp_observations([ bp_row(systolic_bp: "128.5", diastolic_bp: "82.5") ]).first)
    assert_equal [ 128.5, 82.5 ], values
    values.each { |value| assert_kind_of Float, value }
  end

  def test_blood_pressure_records_extract_row_and_mapping
    rows = [ bp_row, bp_row(patient_id: "pt-0002", visit_date: "2025-02-01") ]
    observations = bp_observations(rows)
    assert_equal 2, observations.size
    assert_lineage(observations[0], extract: "vitals.csv", row: 1, mapping: "vitals-test", version: "1")
    assert_lineage(observations[1], extract: "vitals.csv", row: 2, mapping: "vitals-test", version: "1")
  end

  # -- Encounter reference --------------------------------------------------

  def test_blood_pressure_references_the_encounter_built_for_its_row
    resources = load_rows([ bp_row ])
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    observation = resources.find { |r| r["resourceType"] == "Observation" }
    assert_equal 1, encounters.size
    refute_nil observation
    expected = content_id(REPORT_SOURCE_A.id, "vitals-test", "pt-0001", "2025-01-15", "SITE-01")
    assert_equal expected, encounters.first["id"]
    assert_equal({ "reference" => "Encounter/#{expected}" }, observation["encounter"])
  end

  def test_each_blood_pressure_references_its_own_rows_encounter
    rows = [ bp_row, bp_row(patient_id: "pt-0002", visit_date: "2025-02-01", department_code: "SITE-02") ]
    resources = load_rows(rows)
    encounter_ids = resources.select { |r| r["resourceType"] == "Encounter" }.to_h do |encounter|
      [ encounter.dig("subject", "reference"), encounter["id"] ]
    end
    observations = resources.select { |r| r["resourceType"] == "Observation" }
    assert_equal 2, encounter_ids.size
    assert_equal 2, observations.size
    observations.each do |observation|
      expected = encounter_ids.fetch(observation.dig("subject", "reference"))
      assert_equal "Encounter/#{expected}", observation.dig("encounter", "reference")
    end
  end

  def test_repeat_readings_on_one_visit_both_load_against_one_encounter
    rows = [ bp_row(systolic_bp: "150", diastolic_bp: "95"), bp_row(systolic_bp: "128", diastolic_bp: "82") ]
    resources = load_rows(rows)
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    observations = resources.select { |r| r["resourceType"] == "Observation" }
    assert_equal 1, encounters.size
    assert_equal 2, observations.size
    assert_equal [ [ 150, 95 ], [ 128, 82 ] ], observations.map { |o| component_values(o) }
    assert_equal [ 1, 2 ], observations.map { |o| Rook::Ingest::TabularFeed.lineage(o)[:row] }
    observations.each do |observation|
      assert_equal "Encounter/#{encounters.first["id"]}", observation.dig("encounter", "reference")
    end
  end

  def test_repeat_readings_load_when_only_systolic_differs
    rows = [ bp_row(systolic_bp: "150"), bp_row(systolic_bp: "128") ]
    assert_equal 2, bp_observations(rows).size
  end

  def test_repeat_readings_load_when_only_diastolic_differs
    rows = [ bp_row(diastolic_bp: "95"), bp_row(diastolic_bp: "82") ]
    assert_equal 2, bp_observations(rows).size
  end

  # -- Ids ------------------------------------------------------------------

  def test_blood_pressure_id_is_not_its_encounter_id
    resources = load_rows([ bp_row ])
    ids = resources.map { |r| r["id"] }
    assert_equal 2, ids.size
    assert_equal ids.uniq, ids
    ids.each { |id| assert_match(FHIR_ID_PATTERN, id) }
  end

  def test_blood_pressure_ids_identical_when_rows_reordered
    row_one = bp_row
    row_two = bp_row(patient_id: "pt-0002", visit_date: "2025-02-01", systolic_bp: "141", diastolic_bp: "90")
    forward = bp_ids_by_patient([ row_one, row_two ])
    reversed = bp_ids_by_patient([ row_two, row_one ])
    assert_equal 2, forward.size
    assert_equal forward, reversed
  end

  def test_blood_pressure_ids_differ_when_source_id_differs
    id_a = bp_observations([ bp_row ], source: REPORT_SOURCE_A).first["id"]
    id_b = bp_observations([ bp_row ], source: REPORT_SOURCE_B).first["id"]
    assert_match(FHIR_ID_PATTERN, id_a)
    assert_match(FHIR_ID_PATTERN, id_b)
    refute_equal id_a, id_b
  end

  def test_blood_pressure_ids_differ_for_different_readings_on_one_visit
    rows = [ bp_row(systolic_bp: "150", diastolic_bp: "95"), bp_row(systolic_bp: "128", diastolic_bp: "82") ]
    ids = bp_observations(rows).map { |o| o["id"] }
    assert_equal 2, ids.size
    ids.each { |id| assert_match(FHIR_ID_PATTERN, id) }
    refute_equal ids[0], ids[1]
  end

  def test_blood_pressure_id_does_not_contain_cell_text
    id = bp_observations([ bp_row ]).first["id"]
    refute_includes id, "pt-0001"
    refute_includes id, "SITE-01"
  end

  # -- Row validation -------------------------------------------------------

  %w[systolic_bp diastolic_bp].each do |column|
    %w[0 0.0 -0 -0.0 -5 -0.5].each do |cell|
      define_method(:"test_#{column}_rejects_non_positive_#{cell.gsub(/[^a-z0-9]/i, "_")}") do
        assert_rejects_non_positive(column, cell)
      end
    end

    %w[07 7. .5 1e3 +7 high].each do |cell|
      define_method(:"test_#{column}_rejects_non_decimal_#{cell.gsub(/[^a-z0-9]/i, "_")}") do
        error = assert_rejected([ bp_row(column => cell) ])
        assert_equal column, error.column
        assert_equal 1, error.row
        assert_includes error.message, "column #{column} row 1"
        assert_includes error.message, "is not a decimal"
        refute_includes error.message, cell
      end
    end
  end

  %w[mmHg kPa MM[HG] mm[hg] mm[Hg]x].each do |cell|
    define_method(:"test_unit_rejects_#{cell.gsub(/[^a-z0-9]/i, "_")}_#{cell.sum}") do
      error = assert_rejected([ bp_row, bp_row(patient_id: "pt-0002", bp_unit: cell) ])
      assert_equal "bp_unit", error.column
      assert_equal 2, error.row
      assert_includes error.message, "column bp_unit row 2"
      assert_includes error.message, "is not mm[Hg]"
      refute_includes error.message.sub("is not mm[Hg]", ""), cell
    end
  end

  def test_unit_rejection_names_the_extract_column_and_row
    error = assert_rejected([ bp_row(bp_unit: "kPa") ])
    assert_equal "vitals.csv", error.extract
    assert error.message.start_with?("vitals.csv: column bp_unit row 1 "), error.message
    assert_includes error.message, "is not mm[Hg]"
    refute_includes error.message, "kPa"
  end

  %w[systolic_bp diastolic_bp bp_unit].each do |column|
    define_method(:"test_rejects_blank_#{column}_cell") do
      error = assert_rejected([ bp_row, bp_row(patient_id: "pt-0002", column => "") ])
      assert_equal column, error.column
      assert_equal 2, error.row
      assert_includes error.message, "column #{column} row 2"
      assert_includes error.message, "blank"
    end
  end

  # A reading repeated on one visit (same key values, numerically equal
  # systolic and diastolic) adds nothing: denormalised extracts repeat it on
  # every row of the visit. The Observation keeps the first row's lineage.
  def test_repeated_reading_on_later_row_adds_nothing_and_keeps_first_row_lineage
    resources = load_rows([ bp_row, bp_row(patient_id: "pt-0002"), bp_row ])
    observations = resources.select { |r| r["resourceType"] == "Observation" }
    assert_equal 2, resources.count { |r| r["resourceType"] == "Encounter" }
    assert_equal 2, observations.size
    assert_equal 4, resources.size
    assert_equal %w[Patient/pt-0001 Patient/pt-0002], observations.map { |o| o.dig("subject", "reference") }
    assert_lineage(observations[0], extract: "vitals.csv", row: 1, mapping: "vitals-test", version: "1")
    assert_lineage(observations[1], extract: "vitals.csv", row: 2, mapping: "vitals-test", version: "1")
  end

  def test_repeated_reading_collapses_when_decimal_spelling_differs
    rows = [ bp_row(systolic_bp: "128", diastolic_bp: "82.0"), bp_row(systolic_bp: "128.0", diastolic_bp: "82") ]
    observations = bp_observations(rows)
    assert_equal 1, observations.size
    assert_lineage(observations.first, extract: "vitals.csv", row: 1, mapping: "vitals-test", version: "1")
    values = component_values(observations.first)
    assert_equal [ 128, 82.0 ], values
    assert_kind_of Integer, values[0]
    assert_kind_of Float, values[1]
  end

  def test_repeated_reading_between_two_different_readings_is_kept_once
    rows = [ bp_row(systolic_bp: "150", diastolic_bp: "95"), bp_row, bp_row(systolic_bp: "150", diastolic_bp: "95") ]
    observations = bp_observations(rows)
    assert_equal [ [ 150, 95 ], [ 128, 82 ] ], observations.map { |o| component_values(o) }
    assert_equal [ 1, 2 ], observations.map { |o| Rook::Ingest::TabularFeed.lineage(o)[:row] }
  end

  def test_same_reading_on_another_visit_is_not_a_duplicate
    rows = [
      bp_row,
      bp_row(visit_date: "2025-02-01"),
      bp_row(department_code: "SITE-02"),
      bp_row(patient_id: "pt-0002")
    ]
    resources = load_rows(rows)
    assert_equal 4, resources.count { |r| r["resourceType"] == "Observation" }
    assert_equal 4, resources.count { |r| r["resourceType"] == "Encounter" }
  end

  def test_block_never_called_when_row_three_has_a_bad_unit
    yielded = 0
    rows = [
      bp_row,
      bp_row(patient_id: "pt-0002", visit_date: "2025-02-01"),
      bp_row(patient_id: "pt-0003", visit_date: "2025-03-01", bp_unit: "kPa")
    ]
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_vitals_extract(rows) { |feed| feed.each_resource { |_| yielded += 1 } }
    end
    assert_equal 0, yielded
    assert_equal 3, error.row
    assert_equal "bp_unit", error.column
  end

  def test_block_never_called_when_row_three_has_a_zero_reading
    yielded = 0
    rows = [
      bp_row,
      bp_row(patient_id: "pt-0002", visit_date: "2025-02-01"),
      bp_row(patient_id: "pt-0003", visit_date: "2025-03-01", diastolic_bp: "0")
    ]
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_vitals_extract(rows) { |feed| feed.each_resource { |_| yielded += 1 } }
    end
    assert_equal 0, yielded
    assert_equal 3, error.row
    assert_equal "diastolic_bp", error.column
  end

  def test_block_called_once_per_resource_when_row_three_repeats_a_reading
    yielded = []
    rows = [ bp_row, bp_row(patient_id: "pt-0002", visit_date: "2025-02-01"), bp_row ]
    with_vitals_extract(rows) { |feed| feed.each_resource { |resource| yielded << resource } }
    assert_equal 4, yielded.size
    assert_equal 2, yielded.count { |r| r["resourceType"] == "Observation" }
    assert_equal yielded.map { |r| r["id"] }.uniq, yielded.map { |r| r["id"] }
    assert_equal [ 1, 2 ], yielded.map { |r| Rook::Ingest::TabularFeed.lineage(r)[:row] }.uniq
  end

  # -- Systolic above diastolic ---------------------------------------------
  #
  # A reading whose systolic is not above its diastolic is two cells in the
  # wrong columns, or a typing slip. Either way it is not a pressure.

  { "swapped" => %w[82 128], "equal" => %w[90 90], "equal_by_value" => %w[90.0 90] }.each do |label, cells|
    define_method(:"test_rejects_#{label}_systolic_and_diastolic") do
      systolic, diastolic = cells
      rows = [ bp_row, bp_row(patient_id: "pt-0002", systolic_bp: systolic, diastolic_bp: diastolic) ]
      error = assert_rejected(rows)
      assert_equal "vitals.csv", error.extract
      assert_equal "systolic_bp", error.column
      assert_equal 2, error.row
      assert_equal "vitals.csv: column systolic_bp row 2 is not above column diastolic_bp", error.message
    end
  end

  def test_systolic_not_above_diastolic_message_carries_no_cell_text
    error = assert_rejected([ bp_row(systolic_bp: "82", diastolic_bp: "128") ])
    assert_equal "vitals.csv: column systolic_bp row 1 is not above column diastolic_bp", error.message
    refute_includes error.message, "82"
    refute_includes error.message, "128"
    refute_includes error.message, "pt-0001"
  end

  def test_systolic_just_above_diastolic_loads
    values = component_values(bp_observations([ bp_row(systolic_bp: "90.5", diastolic_bp: "90") ]).first)
    assert_equal [ 90.5, 90 ], values
  end

  def test_block_never_called_when_row_three_has_systolic_below_diastolic
    yielded = 0
    rows = [
      bp_row,
      bp_row(patient_id: "pt-0002", visit_date: "2025-02-01"),
      bp_row(patient_id: "pt-0003", visit_date: "2025-03-01", systolic_bp: "82", diastolic_bp: "128")
    ]
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_vitals_extract(rows) { |feed| feed.each_resource { |_| yielded += 1 } }
    end
    assert_equal 0, yielded
    assert_equal 3, error.row
    assert_equal "systolic_bp", error.column
    assert_equal "vitals.csv: column systolic_bp row 3 is not above column diastolic_bp", error.message
  end

  # -- A lab beside the blood pressure --------------------------------------

  def test_lab_on_its_own_columns_loads_beside_the_blood_pressure
    Dir.mktmpdir do |dir|
      path = File.join(dir, "vitals.csv")
      File.write(path, "#{HEADER},lab_code,lab_system,result_value,result_unit\n#{bp_row},4548-4,LOINC,7.2,%\n")
      feed = Rook::Ingest::TabularFeed.new(path: path, mapping: vitals_with_lab_mapping, source: REPORT_SOURCE_A)
      resources = feed.each_resource.to_a
      observations = resources.select { |r| r["resourceType"] == "Observation" }
      assert_equal 1, resources.count { |r| r["resourceType"] == "Encounter" }
      assert_equal 3, resources.size
      panel = observations.find { |o| o.dig("code", "coding", 0, "code") == "85354-9" }
      lab = observations.find { |o| o.dig("code", "coding", 0, "code") == "4548-4" }
      assert_equal [ 128, 82 ], component_values(panel)
      assert_equal 7.2, lab.dig("valueQuantity", "value")
      refute lab.key?("component")
    end
  end

  # -- The engine reads it --------------------------------------------------

  def test_population_reads_systolic_and_diastolic_from_a_loaded_observation
    record = population_record([ bp_row ])
    assert_equal(
      [ { date: Date.new(2025, 1, 15), systolic: 128, diastolic: 82 } ],
      record.last_day_bps(YEAR_2025)
    )
  end

  def test_population_sees_every_reading_of_the_last_day
    rows = [
      bp_row(visit_date: "2025-01-10", systolic_bp: "160", diastolic_bp: "100"),
      bp_row(systolic_bp: "150", diastolic_bp: "95"),
      bp_row(systolic_bp: "128.5", diastolic_bp: "82")
    ]
    readings = population_record(rows).last_day_bps(YEAR_2025)
    assert_equal [ [ 150, 95 ], [ 128.5, 82 ] ], readings.map { |r| [ r[:systolic], r[:diastolic] ] }
  end

  # The engine excludes a reading by its visit's class. That only works when
  # the Observation references an Encounter the feed also yields.
  def test_population_excludes_a_reading_whose_encounter_is_inpatient
    record = population_record([ bp_row ], mapping: vitals_mapping(encounter_class: "IMP"))
    assert_equal 1, record.observations.size
    assert_empty record.last_day_bps(YEAR_2025)
  end

  # -- Reference mapping and sample ----------------------------------------

  def test_reference_vitals_sample_loads_two_blood_pressures_and_two_encounters
    resources = reference_sample_resources
    observations = resources.select { |r| r["resourceType"] == "Observation" }
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    assert_equal 2, observations.size
    assert_equal 2, encounters.size
    assert_equal 4, resources.size
    assert_equal %w[Patient/pt-0001 Patient/pt-0002], observations.map { |o| o.dig("subject", "reference") }.sort
    assert_equal %w[Patient/pt-0001 Patient/pt-0002], encounters.map { |e| e.dig("subject", "reference") }.sort
  end

  def test_reference_vitals_sample_observations_are_blood_pressure_panels
    observations = reference_sample_resources.select { |r| r["resourceType"] == "Observation" }
    assert_equal 2, observations.size
    observations.each do |observation|
      assert_equal "vital-signs", observation.dig("category", 0, "coding", 0, "code")
      assert_equal [ LOINC, "85354-9" ], observation.dig("code", "coding", 0).values_at("system", "code")
      assert_equal %w[8480-6 8462-4], observation["component"].map { |c| c.dig("code", "coding", 0, "code") }
      assert_equal %w[mm[Hg] mm[Hg]], observation["component"].map { |c| c.dig("valueQuantity", "code") }
    end
  end

  def test_reference_vitals_sample_records_provenance_and_encounter_references
    resources = reference_sample_resources
    encounter_ids = resources.select { |r| r["resourceType"] == "Encounter" }.map { |e| e["id"] }
    observations = resources.select { |r| r["resourceType"] == "Observation" }
    assert_equal 2, observations.size
    observations.each_with_index do |observation, index|
      assert_lineage(observation, extract: "vitals.csv", row: index + 1, mapping: "vitals", version: "1")
      assert_includes encounter_ids, observation.dig("encounter", "reference").delete_prefix("Encounter/")
    end
  end

  private

  def content_id(*parts)
    material = parts.map { |part| "#{part.bytesize}:#{part}" }.join
    Digest::SHA256.hexdigest(material)
  end

  def component(loinc, value)
    {
      "code" => { "coding" => [ { "system" => LOINC, "code" => loinc } ] },
      "valueQuantity" => { "value" => value, "unit" => "mm[Hg]", "system" => UCUM, "code" => "mm[Hg]" }
    }
  end

  def component_values(observation)
    observation["component"].map { |entry| entry.dig("valueQuantity", "value") }
  end

  def assert_lineage(resource, extract:, row:, mapping:, version:)
    lineage = Rook::Ingest::TabularFeed.lineage(resource)
    assert_equal({ extract: extract, row: row, mapping: mapping, mapping_version: version }, lineage)
    row_ext = resource.dig("meta", "extension").find { |e| e["url"] == LINEAGE_URL }
    refute_nil row_ext
  end

  def assert_rejected(rows)
    assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_vitals_extract(rows) { |feed| feed.each_resource.to_a }
    end
  end

  def assert_rejects_non_positive(column, cell)
    error = assert_rejected([ bp_row(column => cell) ])
    assert_equal column, error.column
    assert_equal 1, error.row
    assert_includes error.message, "column #{column} row 1"
    assert_includes error.message, "is not a positive result"
    if cell.length == 1
      assert_equal "vitals.csv: column #{column} row 1 is not a positive result", error.message
    else
      refute_includes error.message, cell
    end
  end

  def load_rows(rows, source: REPORT_SOURCE_A, mapping: nil)
    with_vitals_extract(rows, source: source, mapping: mapping) { |feed| feed.each_resource.to_a }
  end

  def bp_observations(rows, source: REPORT_SOURCE_A)
    load_rows(rows, source: source).select { |r| r["resourceType"] == "Observation" }
  end

  def bp_ids_by_patient(rows)
    bp_observations(rows).to_h { |o| [ o.dig("subject", "reference"), o["id"] ] }
  end

  def population_record(rows, mapping: nil)
    patient = { "resourceType" => "Patient", "id" => "pt-0001" }
    resources = load_rows(rows, mapping: mapping)
    Rook::Crs::Population.new([ patient ] + resources).record("pt-0001")
  end

  def reference_sample_resources
    mapping = Rook::Ingest::ReportMapping.load(File.join(REPO_ETC, "vitals.yml"))
    path = File.join(REPO_ETC, "samples", "vitals.csv")
    Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: REPORT_SOURCE_A).each_resource.to_a
  end

  def vitals_mapping(encounter_class: "AMB")
    Rook::Ingest::ReportMapping.new(YAML.safe_load(<<~YAML, permitted_classes: [], aliases: false))
      name: vitals-test
      version: "1"
      columns:
        - { name: patient_id, type: text }
        - { name: visit_date, type: date, format: "%Y-%m-%d" }
        - { name: department_code, type: text }
        - { name: systolic_bp, type: decimal }
        - { name: diastolic_bp, type: decimal }
        - { name: bp_unit, type: text }
      resources:
        - kind: encounter
          patient: patient_id
          date: visit_date
          key: [patient_id, visit_date, department_code]
          status: finished
          class: #{encounter_class}
        - kind: blood_pressure
          patient: patient_id
          date: visit_date
          systolic: systolic_bp
          diastolic: diastolic_bp
          unit: bp_unit
    YAML
  end

  def vitals_with_lab_mapping
    Rook::Ingest::ReportMapping.new(YAML.safe_load(<<~YAML, permitted_classes: [], aliases: false))
      name: vitals-test
      version: "1"
      columns:
        - { name: patient_id, type: text }
        - { name: visit_date, type: date, format: "%Y-%m-%d" }
        - { name: department_code, type: text }
        - { name: systolic_bp, type: decimal }
        - { name: diastolic_bp, type: decimal }
        - { name: bp_unit, type: text }
        - { name: lab_code, type: text }
        - { name: lab_system, type: text, codes: { "LOINC": "http://loinc.org" } }
        - { name: result_value, type: decimal }
        - { name: result_unit, type: text }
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
        - kind: lab
          patient: patient_id
          date: visit_date
          code: lab_code
          system: lab_system
          value: result_value
          unit: result_unit
    YAML
  end

  def bp_row(overrides = {})
    values = {
      "patient_id" => "pt-0001",
      "visit_date" => "2025-01-15",
      "department_code" => "SITE-01",
      "systolic_bp" => "128",
      "diastolic_bp" => "82",
      "bp_unit" => "mm[Hg]"
    }.merge(overrides.transform_keys(&:to_s))
    HEADER.split(",").map { |name| values[name] }.join(",")
  end

  def with_vitals_extract(rows, source: REPORT_SOURCE_A, mapping: nil)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "vitals.csv")
      File.write(path, ([ HEADER ] + rows).join("\n") + "\n")
      yield Rook::Ingest::TabularFeed.new(path: path, mapping: mapping || vitals_mapping, source: source)
    end
  end
end
