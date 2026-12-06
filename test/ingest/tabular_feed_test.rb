# frozen_string_literal: true

require "test_helper"
require "csv"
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

  def test_rejects_oversized_extra_header_without_echoing_name
    Dir.mktmpdir do |dir|
      huge = "x" * 5000
      header = "#{header_row},#{huge}"
      path = write_csv(dir, header, "#{data_row},oops")
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_nil error.column
      assert_includes error.message, "an unexpected column"
      assert_operator error.message.length, :<, 200
      refute_includes error.message, "xxxx"
    end
  end

  def test_rejects_extra_header_with_control_character_without_echoing_name
    Dir.mktmpdir do |dir|
      header = %(#{header_row},a\e[31m)
      path = write_csv(dir, header, "#{data_row},oops")
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_nil error.column
      assert_includes error.message, "an unexpected column"
      assert_operator error.message.length, :<, 200
      refute_includes error.message, "\e"
    end
  end

  def test_rejects_duplicated_header_with_control_character_without_echoing_name
    Dir.mktmpdir do |dir|
      dup_name = "a\e[31m"
      header = "#{header_row},#{dup_name},#{dup_name}"
      path = write_csv(dir, header, "#{data_row},v1,v2")
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_nil error.column
      assert_includes error.message, "a duplicated column"
      assert_operator error.message.length, :<, 200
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
    refute_includes error.message, "13/45"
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
    refute_includes error.message, "LOCAL-EDG"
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

  FHIR_ID_PATTERN = /\A[A-Za-z0-9\-.]{1,64}\z/

  def test_visit_grain_shared_key_produces_one_encounter_two_conditions
    rows = [
      data_row(patient_id: "pt-0001", visit_date: "2025-01-05", department_code: "D1", dx_code: "E11.9"),
      data_row(patient_id: "pt-0001", visit_date: "2025-01-05", department_code: "D1", dx_code: "I10")
    ]
    resources = with_extract(rows) { |feed| feed.each_resource.to_a }
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    conditions = resources.select { |r| r["resourceType"] == "Condition" }
    assert_equal 1, encounters.size
    assert_equal 2, conditions.size
    refs = conditions.map { |c| c.dig("encounter", "reference") }.uniq
    assert_equal 1, refs.size
    assert_equal "Encounter/#{encounters.first["id"]}", refs.first
    assert_equal 1, Rook::Ingest::TabularFeed.lineage(encounters.first)[:row]
    condition_rows = conditions.map { |c| Rook::Ingest::TabularFeed.lineage(c)[:row] }.sort
    assert_equal [ 1, 2 ], condition_rows
  end

  def test_visit_grain_different_department_produces_separate_encounters
    rows = [
      data_row(patient_id: "pt-0001", visit_date: "2025-01-05", department_code: "D1"),
      data_row(patient_id: "pt-0001", visit_date: "2025-01-05", department_code: "D2")
    ]
    resources = with_extract(rows) { |feed| feed.each_resource.to_a }
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    assert_equal 2, encounters.size
    refute_equal encounters[0]["id"], encounters[1]["id"]
  end

  def test_rejects_duplicate_condition_on_later_row
    rows = [
      data_row(patient_id: "pt-0001", visit_date: "2025-01-05", department_code: "D1", dx_code: "E11.9"),
      data_row(patient_id: "pt-0001", visit_date: "2025-01-05", department_code: "D1", dx_code: "E11.9")
    ]
    error = assert_raises(Rook::Ingest::ExtractRejectedError) { with_extract(rows) { |feed| feed.each_resource.to_a } }
    assert_equal 2, error.row
    assert_includes error.message, "row 2"
    assert_includes error.message, "duplicate"
  end

  def test_rejects_exact_duplicate_row_as_duplicate_condition
    row = data_row(patient_id: "pt-0001", visit_date: "2025-01-05", department_code: "D1")
    error = assert_raises(Rook::Ingest::ExtractRejectedError) { with_extract([ row, row ]) { |feed| feed.each_resource.to_a } }
    assert_equal 2, error.row
    assert_includes error.message, "duplicate"
  end

  def test_ids_disjoint_when_same_source_first_row_differs_by_patient
    ids_a = with_extract([ data_row(patient_id: "pt-0001") ]) { |feed| resource_ids_by_content_key(feed) }
    ids_b = with_extract([ data_row(patient_id: "pt-0002") ]) { |feed| resource_ids_by_content_key(feed) }
    assert_empty ids_a.values & ids_b.values
  end

  def test_ids_identical_when_data_rows_reordered
    row_one = data_row(patient_id: "pt-0001", visit_date: "2025-01-05", department_code: "D1", dx_code: "E11.9")
    row_two = data_row(patient_id: "pt-0002", visit_date: "2025-01-06", department_code: "D2", dx_code: "I10")
    forward = with_extract([ row_one, row_two ]) { |feed| resource_ids_by_content_key(feed) }
    reversed = with_extract([ row_two, row_one ]) { |feed| resource_ids_by_content_key(feed) }
    assert_equal forward, reversed
  end

  def test_resource_ids_match_fhir_id_pattern
    resources = with_extract([ data_row, data_row(patient_id: "pt-0002") ]) { |feed| feed.each_resource.to_a }
    resources.each { |resource| assert_match(FHIR_ID_PATTERN, resource["id"]) }
  end

  def test_mdy_date_column_parses_to_iso_date
    mapping = encounters_mapping_with_date_format("%m/%d/%Y")
    resources = with_extract([ data_row(visit_date: "06/01/2025") ], mapping: mapping) do |feed|
      feed.each_resource.to_a
    end
    encounter = resources.find { |r| r["resourceType"] == "Encounter" }
    assert_equal "2025-06-01", encounter.dig("period", "start")
  end

  def test_rejects_date_year_out_of_allowed_range
    [ "0000-01-01", "20250-01-01", "-2025-01-01" ].each do |bad_date|
      error = assert_raises(Rook::Ingest::ExtractRejectedError) do
        with_extract([ data_row(visit_date: bad_date) ]) { |feed| feed.each_resource.to_a }
      end
      assert_equal "visit_date", error.column
      assert_equal 1, error.row
      assert_includes error.message, "row 1"
    end
  end

  def test_rejects_nbsp_only_cell_as_blank
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(department_code: "\u00A0") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "department_code", error.column
    assert_equal 1, error.row
  end

  def test_rejects_leading_whitespace_in_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_code: " E11.9") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_code", error.column
    assert_equal 1, error.row
  end

  def test_rejects_trailing_nbsp_in_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_code: "E11.9\u00A0") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_code", error.column
  end

  def test_rejects_control_character_in_cell
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      newline_row = CSV.generate_line(%w[pt-0001 2025-06-01 DEPT-Z] + [ "E11\n.9", "ICD-10-CM" ])
      File.write(path, "#{header_row}\n#{newline_row}")
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_equal "dx_code", error.column
      assert_equal 1, error.row
    end

    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      tab_row = CSV.generate_line(%w[pt-0001 2025-06-01] + [ "D\t1", "E11.9", "ICD-10-CM" ])
      File.write(path, "#{header_row}\n#{tab_row}")
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_equal "department_code", error.column
      assert_equal 1, error.row
    end
  end

  def test_rejects_code_column_with_non_graph_characters
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_code: "E11 .9") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_code", error.column
    assert_equal 1, error.row
    refute_includes error.message, "E11 .9"
  end

  def test_rejects_zero_width_space_in_department_code_on_row_2
    rows = [
      data_row(patient_id: "pt-0001", department_code: "D1"),
      data_row(patient_id: "pt-0002", department_code: "D1\u200B")
    ]
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract(rows) { |feed| feed.each_resource.to_a }
    end
    assert_equal "department_code", error.column
    assert_equal 2, error.row
  end

  def test_rejects_soft_hyphen_in_dx_code
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_code: "E11\u00AD.9") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_code", error.column
    assert_equal 1, error.row
  end

  def test_rejects_trailing_zero_width_space_in_dx_code
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_code: "E11.9\u200B") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_code", error.column
    assert_equal 1, error.row
  end

  def test_rejects_mid_cell_bom_in_dx_code
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_code: "E11\uFEFF.9") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_code", error.column
    assert_equal 1, error.row
  end

  def test_rejects_fullwidth_ascii_dx_code
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_code: "\uFF2511.9") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_code", error.column
    assert_equal 1, error.row
  end

  def test_rejection_message_never_echoes_bad_date_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(visit_date: "DOE JANE 1950") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "visit_date", error.column
    assert_equal 1, error.row
    assert_includes error.message, "visit_date"
    assert_includes error.message, "row 1"
    refute_includes error.message, "DOE"
    assert_includes error.message, "%Y-%m-%d"
  end

  def test_rejection_message_never_echoes_undeclared_code_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_system: "pt-0007") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "dx_system", error.column
    refute_includes error.message, "pt-0007"
  end

  def test_rejection_message_never_echoes_whitespace_blank_cell
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(department_code: "   ") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "department_code", error.column
    refute_match(/\s{3,}/, error.message)
  end

  def test_rejection_message_stays_short_for_oversized_cell
    huge = "X" * 5000
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(dx_system: huge) ]) { |feed| feed.each_resource.to_a }
    end
    assert_operator error.message.length, :<, 300
    refute_includes error.message, "XXXX"
  end

  def test_loads_extract_under_us_ascii_default_when_mapping_column_is_utf8
    mapping = utf8_department_mapping
    row = "pt-0001,2025-06-01,DEPT-Z,E11.9,ICD-10-CM"
    header = "patient_id,visit_date,département,dx_code,dx_system"
    previous_external = Encoding.default_external
    previous_verbose = Warning[:deprecated]
    begin
      Warning[:deprecated] = false
      Encoding.default_external = "US-ASCII"
      Dir.mktmpdir do |dir|
        path = write_csv(dir, header, row)
        feed = Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: REPORT_SOURCE_A)
        assert_equal 2, feed.each_resource.count
      end
    ensure
      Encoding.default_external = previous_external
      Warning[:deprecated] = previous_verbose
    end
  end

  def test_headerless_extract_reports_missing_column_not_first_data_cell
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.write(path, "pt-0001,2025-01-05,pt-0001,E11.9,ICD-10-CM\n")
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      refute_nil error.column
      refute_includes error.message, "pt-0001"
      refute_equal "pt-0001", error.column
    end
  end

  def test_unreadable_whitespace_only_file
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.write(path, "\n\n   \n")
      error = assert_raises(Rook::Ingest::ExtractUnreadableError) { feed_for_file(path).each_resource.to_a }
      assert_includes error.message, "could not read"
    end
  end

  def test_unreadable_when_truncated_without_final_line_break
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      header = "patient_id,visit_date,department_code,dx_system,dx_code"
      row1 = "pt-0001,2025-06-01,DEPT-Z,ICD-10-CM,E11.9"
      row2 = "pt-0002,2025-06-02,DEPT-Z,ICD-10-CM,I10"
      intact = "#{header}\n#{row1}\n#{row2}\n"
      truncated = intact.byteslice(0, intact.bytesize - 2)
      File.binwrite(path, truncated)

      yielded = 0
      error = assert_raises(Rook::Ingest::ExtractUnreadableError) do
        feed_for_file(path).each_resource { |_| yielded += 1 }
      end
      assert_equal 0, yielded
      assert_equal "encounters.csv", error.extract
      assert_includes error.message, "could not read encounters.csv"
      assert_includes error.message, "line break"
      refute_includes error.message, "I1"

      File.binwrite(path, intact)
      resources = feed_for_file(path).each_resource.to_a
      assert_equal 4, resources.size
      conditions = resources.select { |r| r["resourceType"] == "Condition" }
      codes = conditions.sort_by { |c| Rook::Ingest::TabularFeed.lineage(c)[:row] }
        .map { |c| c.dig("code", "coding", 0, "code") }
      assert_equal [ "E11.9", "I10" ], codes

      no_final_break = intact.byteslice(0, intact.bytesize - 1)
      File.binwrite(path, no_final_break)
      yielded = 0
      error = assert_raises(Rook::Ingest::ExtractUnreadableError) do
        feed_for_file(path).each_resource { |_| yielded += 1 }
      end
      assert_equal 0, yielded
      assert_includes error.message, "could not read encounters.csv"
      assert_includes error.message, "line break"
    end
  end

  def test_accepts_visit_key_department_with_ordinary_space
    rows = [ data_row(department_code: "FAM MED"), data_row(patient_id: "pt-0002", department_code: "FAM MED") ]
    resources = with_extract(rows) { |feed| feed.each_resource.to_a }
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    assert_equal 2, encounters.size
  end

  def test_rejects_visit_key_cell_with_nbsp_in_department_code
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(department_code: "FAM\u00A0MED") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "department_code", error.column
    assert_equal 1, error.row
    assert_includes error.message, "department_code"
    assert_includes error.message, "row 1"
  end

  def test_rejects_visit_key_cell_with_line_separator_in_department_code
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(department_code: "FAM\u2028MED") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "department_code", error.column
    assert_equal 1, error.row
  end

  def test_rejects_visit_key_cell_not_nfc_normalized
    error = assert_raises(Rook::Ingest::ExtractRejectedError) do
      with_extract([ data_row(department_code: "DEPTe\u0301") ]) { |feed| feed.each_resource.to_a }
    end
    assert_equal "department_code", error.column
    assert_equal 1, error.row
  end

  def test_ignores_trailing_empty_lines_after_last_data_row
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.write(path, "#{header_row}\n#{data_row}\n\n\n")
      count = feed_for_file(path).each_resource.count
      assert_equal 2, count
    end
  end

  def test_rejects_empty_line_between_data_rows
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.write(path, [ header_row, data_row, "", data_row(patient_id: "pt-0002") ].join("\n") + "\n")
      error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed_for_file(path).each_resource.to_a }
      assert_equal 2, error.row
    end
  end

  private

  def resource_ids_by_content_key(feed)
    feed.each_resource.to_h do |resource|
      code = if resource["resourceType"] == "Condition"
               resource.dig("code", "coding", 0, "code")
      end
      key = [ resource["resourceType"], resource.dig("subject", "reference"), code ]
      [ key, resource["id"] ]
    end
  end

  def utf8_department_mapping
    yaml = <<~YAML
      name: encounters
      version: "1"
      columns:
        - { name: patient_id, type: text }
        - { name: visit_date, type: date, format: "%Y-%m-%d" }
        - { name: département, type: text }
        - { name: dx_code, type: text }
        - { name: dx_system, type: text, codes: { "ICD-10-CM": "http://hl7.org/fhir/sid/icd-10-cm" } }
      resources:
        - kind: encounter
          patient: patient_id
          date: visit_date
          key: [patient_id, visit_date, département]
          status: finished
          class: AMB
        - kind: encounter_diagnosis
          patient: patient_id
          date: visit_date
          code: dx_code
          system: dx_system
    YAML
    Rook::Ingest::ReportMapping.new(YAML.safe_load(yaml, permitted_classes: [], aliases: false))
  end

  def encounters_mapping_with_date_format(format)
    yaml = <<~YAML
      name: encounters
      version: "1"
      columns:
        - { name: patient_id, type: text }
        - { name: visit_date, type: date, format: "#{format}" }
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
    Rook::Ingest::ReportMapping.new(YAML.safe_load(yaml, permitted_classes: [], aliases: false))
  end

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
          key: [patient_id, visit_date, department_code]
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

  def with_extract(rows, source: REPORT_SOURCE_A, bom: false, mapping: nil)
    Dir.mktmpdir do |dir|
      path = write_csv(dir, header_row, *rows, bom: bom)
      mapping ||= encounters_mapping
      yield Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: source), path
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
