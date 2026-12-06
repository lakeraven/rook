# frozen_string_literal: true

require "test_helper"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "yaml"
require "json"
require "tmpdir"

class Rook::Ingest::TabularFeedTest < Minitest::Test
  LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
  REPORT_SOURCE_A = Rook::SourceDescriptor.new(id: "epic-reports-a", platform: :epic, channel: :report_extract)
  REPORT_SOURCE_B = Rook::SourceDescriptor.new(id: "epic-reports-b", platform: :epic, channel: :report_extract)
  PRIMARY_SOURCE = Rook::SourceDescriptor.new(id: "epic-fhir", platform: :epic, channel: :primary_fhir)

  def test_rejects_non_report_extract_source_at_construction
    mapping = encounters_mapping
    Dir.mktmpdir do |dir|
      path = write_csv(dir, header_row, data_row)
      error = assert_raises(ArgumentError) do
        Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: PRIMARY_SOURCE)
      end
      assert_match(/report_extract/, error.message)
    end
  end

  def test_exposes_source_reader
    with_extract([ data_row ]) do |feed|
      assert_equal REPORT_SOURCE_A, feed.source
    end
  end

  def test_happy_path_builds_encounters_and_conditions_via_ingest_load
    rows = [
      data_row(patient_id: "pt-0001", visit_date: "2025-01-15", department_code: "DEPT-A",
               dx_code: "E11.9", dx_system: "ICD-10-CM"),
      data_row(patient_id: "pt-0002", visit_date: "2025-02-20", department_code: "DEPT-B",
               dx_code: "I10", dx_system: "ICD-10-CM"),
      data_row(patient_id: "pt-0003", visit_date: "2025-03-10", department_code: "DEPT-C",
               dx_code: "J06.9", dx_system: "ICD-10-CM")
    ]
    resources = with_extract(rows) { |feed| Rook::Ingest.load(feed) }

    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    conditions = resources.select { |r| r["resourceType"] == "Condition" }
    assert_equal 3, encounters.size
    assert_equal 3, conditions.size

    expected_rows = [
      { visit_date: "2025-01-15", dx_code: "E11.9" },
      { visit_date: "2025-02-20", dx_code: "I10" },
      { visit_date: "2025-03-10", dx_code: "J06.9" }
    ]
    encounters_by_row = encounters.to_h { |enc| [ Rook::Ingest::TabularFeed.lineage(enc)[:row], enc ] }
    conditions_by_row = conditions.to_h { |cond| [ Rook::Ingest::TabularFeed.lineage(cond)[:row], cond ] }

    expected_rows.each_with_index do |expected, index|
      row_number = index + 1
      enc = encounters_by_row.fetch(row_number)
      cond = conditions_by_row.fetch(row_number)

      assert_equal "finished", enc["status"]
      assert_equal({ "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode", "code" => "AMB" }, enc["class"])
      assert_match(/\APatient\/pt-\d{4}\z/, enc.dig("subject", "reference"))
      assert_equal expected[:visit_date], enc.dig("period", "start")
      assert_equal "urn:lakeraven:source:epic-reports-a", enc.dig("meta", "source")
      assert_equal row_number, Rook::Ingest::TabularFeed.lineage(enc)[:row]

      category = cond.dig("category", 0, "coding", 0)
      assert_equal "http://terminology.hl7.org/CodeSystem/condition-category", category["system"]
      assert_equal "encounter-diagnosis", category["code"]
      assert_equal "http://hl7.org/fhir/sid/icd-10-cm", cond.dig("code", "coding", 0, "system")
      assert_equal expected[:dx_code], cond.dig("code", "coding", 0, "code")
      assert_equal "Encounter/#{enc['id']}", cond.dig("encounter", "reference")
      assert_equal expected[:visit_date], cond["recordedDate"]
      assert_equal row_number, Rook::Ingest::TabularFeed.lineage(cond)[:row]
    end

    resources.each do |resource|
      refute_includes resource.to_s, "DEPT-"
    end
  end

  def test_lineage_on_every_resource_and_extension_shape
    resources = with_extract([ data_row ]) { |feed| feed.each_resource.to_a }
    resource = resources.find { |r| r["resourceType"] == "Encounter" }
    lineage = Rook::Ingest::TabularFeed.lineage(resource)

    assert_equal({ extract: "encounters.csv", row: 1, mapping: "encounters", mapping_version: "1" }, lineage)

    extension = resource.dig("meta", "extension")
    row_ext = extension.find { |e| e["url"] == LINEAGE_URL }
    refute_nil row_ext
    nested = row_ext["extension"]
    assert_nested_extension(nested, "extract", "valueString", "encounters.csv")
    assert_nested_extension(nested, "row", "valueInteger", 1)
    assert_nested_extension(nested, "mapping", "valueString", "encounters")
    assert_nested_extension(nested, "mappingVersion", "valueString", "1")
  end

  def test_lineage_returns_nil_for_resources_without_report_extract_row
    assert_nil Rook::Ingest::TabularFeed.lineage({ "resourceType" => "Patient", "id" => "x" })
  end

  def test_extract_basename_only_never_directory_path
    resources = with_extract([ data_row ]) { |feed| feed.each_resource.to_a }
    lineage = Rook::Ingest::TabularFeed.lineage(resources.first)
    refute_includes lineage[:extract], "/"
  end

  def test_ids_are_deterministic_across_loads
    rows = [ data_row ]
    first = with_extract(rows) { |feed| feed.each_resource.map { |r| [ r["resourceType"], r["id"] ] } }
    second = with_extract(rows) { |feed| feed.each_resource.map { |r| [ r["resourceType"], r["id"] ] } }
    assert_equal first, second
  end

  def test_ids_differ_when_source_id_differs
    row = [ data_row ]
    id_a = with_extract(row, source: REPORT_SOURCE_A) do |feed|
      feed.each_resource.find { |r| r["resourceType"] == "Encounter" }["id"]
    end
    id_b = with_extract(row, source: REPORT_SOURCE_B) do |feed|
      feed.each_resource.find { |r| r["resourceType"] == "Encounter" }["id"]
    end
    refute_equal id_a, id_b
  end

  def test_rejects_renamed_header_column
    Dir.mktmpdir do |dir|
      header = header_row.gsub("visit_date", "Visit Dt")
      path = write_csv(dir, header, data_row)
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_equal "encounters.csv", error.extract
      assert_equal "visit_date", error.column
      assert_nil error.row
      assert_includes error.message, "visit_date"
    end
  end

  def test_rejects_extra_header_column
    Dir.mktmpdir do |dir|
      header = "#{header_row},extra_col"
      path = write_csv(dir, header, "#{data_row},oops")
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_equal "extra_col", error.column
      assert_nil error.row
    end
  end

  def test_rejects_missing_header_column
    Dir.mktmpdir do |dir|
      header = header_row.split(",").grep_v("dx_system").join(",")
      path = write_csv(dir, header, data_row.split(",").grep_v(/ICD-10/).join(","))
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_equal "dx_system", error.column
    end
  end

  def test_rejects_duplicate_header_names
    Dir.mktmpdir do |dir|
      header = "#{header_row},patient_id"
      path = write_csv(dir, header, "#{data_row},pt-0099")
      assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
    end
  end

  def test_rejects_unparseable_date_naming_row
    rows = [ data_row, data_row(visit_date: "13/45/2025"), data_row ]
    error = assert_raises(Rook::Ingest::ExtractRejectedError) { with_extract(rows) { |feed| feed.each_resource.to_a } }
    assert_equal "visit_date", error.column
    assert_equal 2, error.row
    assert_includes error.message, "visit_date"
    assert_includes error.message, "row 2"
  end

  def test_rejects_invalid_calendar_date
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(visit_date: "2025-02-30") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "visit_date", error.column
    assert_equal 1, error.row
  end

  def test_rejects_non_strict_date_format
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(visit_date: "2025-1-5") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "visit_date", error.column
  end

  def test_rejects_unexpected_code_system
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_system: "LOCAL-EDG") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_system", error.column
    assert_equal 1, error.row
    assert_includes error.message, "dx_system"
    assert_includes error.message, "row 1"
  end

  def test_rejects_code_system_by_wrong_casing
    assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_system: "icd-10-cm") ]) { |feed| feed.each_resource.to_a }
    end
  end

  def test_rejects_blank_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(department_code: "   ") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "department_code", error.column
    assert_equal 1, error.row
  end

  def test_rejects_invalid_patient_id
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(patient_id: "bad id!") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "patient_id", error.column
  end

  def test_rejects_row_with_wrong_cell_count
    Dir.mktmpdir do |dir|
      path = write_csv(dir, header_row, data_row.split(",").first(4).join(","))
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_equal 1, error.row
      assert_includes error.message, "row 1"
    end
  end

  def test_header_only_zero_data_rows_is_rejected_not_success
    Dir.mktmpdir do |dir|
      path = write_csv(dir, header_row)
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_includes error.message, "no data rows"
    end
  end

  def test_block_never_called_when_extract_is_rejected
    yielded = 0
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(visit_date: "13/45/2025") ]) do |feed|
        feed.each_resource { |_| yielded += 1 }
      end
    end
    refute_nil error
    assert_equal 0, yielded
  end

  def test_block_never_called_on_header_level_rejection
    yielded = 0
    Dir.mktmpdir do |dir|
      header = header_row.gsub("visit_date", "Visit Dt")
      path = write_csv(dir, header, data_row)
      assert_raises(Rook::Ingest::ExtractRejectedError) do
        feed_for_file(path).each_resource { |_| yielded += 1 }
      end
    end
    assert_equal 0, yielded
  end

  def test_unreadable_missing_file
    error = assert_raises(Rook::Ingest::ExtractUnreadableError) do
      Rook::Ingest::TabularFeed.new(path: "/no/such/encounters.csv", mapping: encounters_mapping,
                                    source: REPORT_SOURCE_A).each_resource.to_a
    end
    assert_equal "encounters.csv", error.extract
    assert_includes error.message, "could not read"
    assert_includes error.message, "encounters.csv"
  end

  def test_unreadable_directory_path
    Dir.mktmpdir do |dir|
      error = assert_raises(Rook::Ingest::ExtractUnreadableError) do
        Rook::Ingest::TabularFeed.new(path: dir, mapping: encounters_mapping, source: REPORT_SOURCE_A).each_resource.to_a
      end
      assert_includes error.message, "could not read"
    end
  end

  def test_unreadable_invalid_utf8
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.binwrite(path, "patient_id,visit_date,department_code,dx_code,dx_system\n\xFF\xFE\n")
      error = assert_raises(Rook::Ingest::ExtractUnreadableError) { feed_for_file(path).each_resource.to_a }
      assert_equal "encounters.csv", error.extract
    end
  end

  def test_unreadable_malformed_csv
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.write(path, "#{header_row}\n\"unclosed,#{data_row}\n")
      assert_raises(Rook::Ingest::ExtractUnreadableError) { feed_for_file(path).each_resource.to_a }
    end
  end

  def test_unreadable_zero_byte_file
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.write(path, "")
      assert_raises(Rook::Ingest::ExtractUnreadableError) { feed_for_file(path).each_resource.to_a }
    end
  end

  def test_strips_utf8_bom_from_header
    resources = with_extract([ data_row ], bom: true) { |feed| feed.each_resource.to_a }
    assert_equal 2, resources.size
  end

  def test_header_columns_may_appear_in_any_order
    Dir.mktmpdir do |dir|
      cols = %w[dx_system dx_code department_code visit_date patient_id]
      header = cols.join(",")
      row = cols.map { |c| row_values[c] }.join(",")
      path = write_csv(dir, header, row)
      assert_equal 2, feed_for_file(path).each_resource.count
    end
  end

  def test_load_merges_with_ndjson_feed_when_disjoint
    Dir.mktmpdir do |ndjson_dir|
      File.write(File.join(ndjson_dir, "Patient.ndjson"),
        %(#{{ "resourceType" => "Patient", "id" => "p-bulk" }.to_json}\n))
      ndjson = Rook::Ingest::NdjsonFeed.directory(ndjson_dir, source: PRIMARY_SOURCE)
      resources = with_extract([ data_row ]) do |tabular|
        Rook::Ingest.load(ndjson, tabular)
      end
      types = resources.map { |r| r["resourceType"] }.sort
      assert_equal %w[Condition Encounter Patient], types
    end
  end

  def test_load_merges_with_resource_feed_when_disjoint
    supplemental = Rook::SourceDescriptor.new(id: "epic-suppl", platform: :epic, channel: :supplemental)
    resource_feed = Rook::Ingest::ResourceFeed.new(
      resources: [ { "resourceType" => "Coverage", "id" => "cov-1" } ],
      source: supplemental)
    resources = with_extract([ data_row ]) do |tabular|
      Rook::Ingest.load(resource_feed, tabular)
    end
    types = resources.map { |r| r["resourceType"] }.sort
    assert_equal %w[Condition Coverage Encounter], types
  end

  private

  def encounters_mapping
    @encounters_mapping ||= Rook::Ingest::ReportMapping.new(YAML.safe_load(<<~YAML, permitted_classes: [], aliases: false))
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
          status: finished
          class: AMB
        - kind: encounter_diagnosis
          patient: patient_id
          date: visit_date
          code: dx_code
          system: dx_system
    YAML
  end

  def row_values
    { "patient_id" => "pt-0001", "visit_date" => "2025-06-01", "department_code" => "DEPT-Z",
      "dx_code" => "E11.9", "dx_system" => "ICD-10-CM" }
  end

  def header_row
    "patient_id,visit_date,department_code,dx_code,dx_system"
  end

  def data_row(overrides = {})
    values = row_values.merge(overrides.transform_keys(&:to_s))
    header_row.split(",").map { |name| values[name] }.join(",")
  end

  def write_csv(dir, header, *rows, bom: false)
    path = File.join(dir, "encounters.csv")
    body = ([ header ] + rows).join("\n") + "\n"
    body = "\uFEFF#{body}" if bom
    File.write(path, body)
    path
  end

  def with_extract(rows, source: REPORT_SOURCE_A, bom: false)
    Dir.mktmpdir do |dir|
      path = write_csv(dir, header_row, *rows, bom: bom)
      yield Rook::Ingest::TabularFeed.new(path: path, mapping: encounters_mapping, source: source), path
    end
  end

  def feed_for_file(path, source: REPORT_SOURCE_A)
    Rook::Ingest::TabularFeed.new(path: path, mapping: encounters_mapping, source: source)
  end

  def assert_nested_extension(nested, url, value_key, expected)
    ext = nested.find { |e| e["url"] == url }
    refute_nil ext, "missing nested extension #{url}"
    assert_equal expected, ext[value_key]
  end
end
