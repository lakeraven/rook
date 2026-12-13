# frozen_string_literal: true

require "test_helper"
require "rook/ingest"
require "tmpdir"

# One visit, two report extracts. Each report-extract feed mints its own
# Encounter id from its source id, so two extracts that both describe one
# visit would load as two Encounters and the visit would count twice.
# +Rook::Ingest.load+ refuses that instead.
class Rook::Ingest::ReportExtractVisitOverlapTest < Minitest::Test
  REPO_ETC = File.expand_path("../../etc/report_mappings", __dir__)
  ENCOUNTERS_SOURCE = Rook::SourceDescriptor.new(
    id: "epic-encounter-report", platform: :epic, channel: :report_extract
  )
  VITALS_SOURCE = Rook::SourceDescriptor.new(id: "epic-vitals-report", platform: :epic, channel: :report_extract)
  PRIMARY_SOURCE = Rook::SourceDescriptor.new(id: "epic-bulk", platform: :epic, channel: :primary_fhir)
  ENCOUNTERS_HEADER = "patient_id,visit_date,department_code,dx_code,dx_system"
  VITALS_HEADER = "patient_id,visit_date,department_code,systolic_bp,diastolic_bp,bp_unit"

  def test_duplicate_visit_error_is_an_ingest_error_class
    assert Rook::Ingest.const_defined?(:DuplicateVisitError), "Rook::Ingest::DuplicateVisitError is not defined"
    assert_operator Rook::Ingest::DuplicateVisitError, :<, StandardError
  end

  def test_shipped_encounters_and_vitals_mappings_on_one_visit_raise
    error = assert_duplicate_visit(
      encounter_rows: [ encounter_row ],
      vitals_rows: [ vitals_row ]
    )
    assert_includes error.message, "same visit"
    assert_includes error.message, ENCOUNTERS_SOURCE.id
    assert_includes error.message, VITALS_SOURCE.id
  end

  def test_duplicate_visit_message_never_includes_the_patient_id
    error = assert_duplicate_visit(encounter_rows: [ encounter_row ], vitals_rows: [ vitals_row ])
    refute_includes error.message, "pt-0001"
    refute_includes error.message, "Patient/"
  end

  def test_duplicate_visit_raises_whichever_feed_comes_first
    error = assert_duplicate_visit(encounter_rows: [ encounter_row ], vitals_rows: [ vitals_row ], reverse: true)
    assert_includes error.message, "same visit"
    assert_includes error.message, ENCOUNTERS_SOURCE.id
    assert_includes error.message, VITALS_SOURCE.id
  end

  def test_duplicate_visit_raises_when_only_a_later_row_overlaps
    error = assert_duplicate_visit(
      encounter_rows: [ encounter_row, encounter_row(patient_id: "pt-0002", visit_date: "2025-02-01") ],
      vitals_rows: [ vitals_row(patient_id: "pt-0003"), vitals_row(patient_id: "pt-0002", visit_date: "2025-02-01") ]
    )
    refute_includes error.message, "pt-0002"
  end

  def test_two_report_extracts_on_different_dates_load
    resources = load_extracts(encounter_rows: [ encounter_row ], vitals_rows: [ vitals_row(visit_date: "2025-01-16") ])
    assert_equal %w[2025-01-15 2025-01-16], encounter_starts(resources)
  end

  def test_two_report_extracts_on_different_patients_load
    resources = load_extracts(encounter_rows: [ encounter_row ], vitals_rows: [ vitals_row(patient_id: "pt-0002") ])
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    assert_equal %w[Patient/pt-0001 Patient/pt-0002], encounters.map { |e| e.dig("subject", "reference") }.sort
  end

  # One extract saying two visits: same patient and date, two departments.
  def test_one_report_extract_with_two_visits_on_one_patient_date_loads
    resources = with_feeds(encounter_rows: [ encounter_row, encounter_row(department_code: "SITE-02") ]) do |feed, _|
      Rook::Ingest.load(feed)
    end
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    assert_equal 2, encounters.size
    assert_equal 2, encounters.map { |e| e["id"] }.uniq.size
    assert_equal %w[2025-01-15 2025-01-15], encounter_starts(resources)
  end

  # Out of scope for this rule: a primary FHIR feed is not a report extract.
  def test_primary_fhir_feed_and_one_report_extract_on_one_visit_still_load
    primary = Rook::Ingest::ResourceFeed.new(
      resources: [ {
        "resourceType" => "Encounter", "id" => "enc-bulk-1", "status" => "finished",
        "subject" => { "reference" => "Patient/pt-0001" }, "period" => { "start" => "2025-01-15" }
      } ],
      source: PRIMARY_SOURCE
    )
    resources = with_feeds(vitals_rows: [ vitals_row ]) { |_, vitals| Rook::Ingest.load(primary, vitals) }
    assert_equal %w[2025-01-15 2025-01-15], encounter_starts(resources)
    assert_equal 1, resources.count { |r| r["resourceType"] == "Observation" }
  end

  private

  def assert_duplicate_visit(encounter_rows:, vitals_rows:, reverse: false)
    assert Rook::Ingest.const_defined?(:DuplicateVisitError), "Rook::Ingest::DuplicateVisitError is not defined"
    assert_raises(Rook::Ingest::DuplicateVisitError) do
      load_extracts(encounter_rows: encounter_rows, vitals_rows: vitals_rows, reverse: reverse)
    end
  end

  def load_extracts(encounter_rows:, vitals_rows:, reverse: false)
    with_feeds(encounter_rows: encounter_rows, vitals_rows: vitals_rows) do |encounters, vitals|
      feeds = [ encounters, vitals ]
      Rook::Ingest.load(*(reverse ? feeds.reverse : feeds))
    end
  end

  def encounter_starts(resources)
    resources.select { |r| r["resourceType"] == "Encounter" }.map { |e| e.dig("period", "start") }.sort
  end

  # Yields the shipped encounters and vitals mappings as two report feeds.
  def with_feeds(encounter_rows: [], vitals_rows: [])
    Dir.mktmpdir do |dir|
      yield(
        feed(dir, "encounters", ENCOUNTERS_HEADER, encounter_rows, ENCOUNTERS_SOURCE),
        feed(dir, "vitals", VITALS_HEADER, vitals_rows, VITALS_SOURCE)
      )
    end
  end

  def feed(dir, name, header, rows, source)
    path = File.join(dir, "#{name}.csv")
    File.write(path, ([ header ] + rows).join("\n") + "\n")
    mapping = Rook::Ingest::ReportMapping.load(File.join(REPO_ETC, "#{name}.yml"))
    Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: source)
  end

  def encounter_row(overrides = {})
    row(ENCOUNTERS_HEADER, {
      "patient_id" => "pt-0001", "visit_date" => "2025-01-15", "department_code" => "SITE-01",
      "dx_code" => "E11.9", "dx_system" => "ICD-10-CM"
    }, overrides)
  end

  def vitals_row(overrides = {})
    row(VITALS_HEADER, {
      "patient_id" => "pt-0001", "visit_date" => "2025-01-15", "department_code" => "SITE-01",
      "systolic_bp" => "128", "diastolic_bp" => "82", "bp_unit" => "mm[Hg]"
    }, overrides)
  end

  def row(header, defaults, overrides)
    values = defaults.merge(overrides.transform_keys(&:to_s))
    header.split(",").map { |name| values[name] }.join(",")
  end
end
