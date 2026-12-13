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

  # -- Only a dated visit is a visit ------------------------------------------

  def test_report_encounters_without_a_subject_are_not_one_visit
    resources = Rook::Ingest.load(
      report_feed(ENCOUNTERS_SOURCE, encounter("enc-a").except("subject")),
      report_feed(VITALS_SOURCE, encounter("enc-b").except("subject"))
    )
    assert_equal %w[enc-a enc-b], resources.map { |r| r["id"] }
  end

  def test_report_encounters_with_a_subject_that_has_no_reference_are_not_one_visit
    resources = Rook::Ingest.load(
      report_feed(ENCOUNTERS_SOURCE, encounter("enc-a", "subject" => {})),
      report_feed(VITALS_SOURCE, encounter("enc-b", "subject" => { "display" => "synthetic" }))
    )
    assert_equal %w[enc-a enc-b], resources.map { |r| r["id"] }
  end

  def test_report_encounters_without_a_period_start_are_not_one_visit
    resources = Rook::Ingest.load(
      report_feed(ENCOUNTERS_SOURCE, encounter("enc-a").except("period")),
      report_feed(VITALS_SOURCE, encounter("enc-b", "period" => { "end" => "2025-01-15" }))
    )
    assert_equal %w[enc-a enc-b], resources.map { |r| r["id"] }
  end

  def test_report_encounters_with_no_period_in_either_feed_are_not_one_visit
    resources = Rook::Ingest.load(
      report_feed(ENCOUNTERS_SOURCE, encounter("enc-a").except("period")),
      report_feed(VITALS_SOURCE, encounter("enc-b").except("period"))
    )
    assert_equal %w[enc-a enc-b], resources.map { |r| r["id"] }
  end

  # -- Odd shapes are skipped, not crashed on ----------------------------------

  def test_string_subject_is_skipped_by_the_visit_rule
    resources = Rook::Ingest.load(
      report_feed(ENCOUNTERS_SOURCE, encounter("enc-a", "subject" => "Patient/pt-0001")),
      report_feed(VITALS_SOURCE, encounter("enc-b", "subject" => "Patient/pt-0001"))
    )
    assert_equal %w[enc-a enc-b], resources.map { |r| r["id"] }
  end

  def test_array_period_is_skipped_by_the_visit_rule
    period = [ { "start" => "2025-01-15" } ]
    resources = Rook::Ingest.load(
      report_feed(ENCOUNTERS_SOURCE, encounter("enc-a", "period" => period)),
      report_feed(VITALS_SOURCE, encounter("enc-b", "period" => period))
    )
    assert_equal %w[enc-a enc-b], resources.map { |r| r["id"] }
  end

  def test_odd_subject_and_period_shapes_in_one_feed_are_skipped
    odd = [
      encounter("enc-a", "subject" => "Patient/pt-0001"),
      encounter("enc-b", "subject" => [ { "reference" => "Patient/pt-0001" } ]),
      encounter("enc-c", "period" => "2025-01-15"),
      encounter("enc-d", "period" => { "start" => 20_250_115 }),
      encounter("enc-e", "subject" => { "reference" => 1 })
    ]
    resources = Rook::Ingest.load(report_feed(ENCOUNTERS_SOURCE, *odd))
    assert_equal %w[enc-a enc-b enc-c enc-d enc-e], resources.map { |r| r["id"] }
  end

  def test_an_odd_encounter_does_not_hide_a_real_overlap_later_in_the_feed
    first = report_feed(ENCOUNTERS_SOURCE, encounter("enc-a", "subject" => "Patient/pt-0001"), encounter("enc-b"))
    second = report_feed(VITALS_SOURCE, encounter("enc-c"))
    error = assert_raises(Rook::Ingest::DuplicateVisitError) { Rook::Ingest.load(first, second) }
    assert_includes error.message, ENCOUNTERS_SOURCE.id
    assert_includes error.message, VITALS_SOURCE.id
  end

  # -- The visit is the calendar date -----------------------------------------

  def test_timestamped_start_and_tabular_date_on_one_day_raise
    timed = report_feed(ENCOUNTERS_SOURCE, encounter("enc-a", "period" => { "start" => "2025-01-15T09:30:00Z" }))
    error = assert_raises(Rook::Ingest::DuplicateVisitError) do
      with_feeds(vitals_rows: [ vitals_row ]) { |_, vitals| Rook::Ingest.load(timed, vitals) }
    end
    assert_includes error.message, "same visit"
    assert_includes error.message, ENCOUNTERS_SOURCE.id
    assert_includes error.message, VITALS_SOURCE.id
    refute_includes error.message, "pt-0001"
  end

  def test_tabular_date_then_timestamped_start_on_one_day_raise
    timed = report_feed(ENCOUNTERS_SOURCE, encounter("enc-a", "period" => { "start" => "2025-01-15T09:30:00Z" }))
    assert_raises(Rook::Ingest::DuplicateVisitError) do
      with_feeds(vitals_rows: [ vitals_row ]) { |_, vitals| Rook::Ingest.load(vitals, timed) }
    end
  end

  def test_two_timestamps_on_one_day_raise
    first = report_feed(ENCOUNTERS_SOURCE, encounter("enc-a", "period" => { "start" => "2025-01-15T09:30:00Z" }))
    second = report_feed(VITALS_SOURCE, encounter("enc-b", "period" => { "start" => "2025-01-15T14:05:00Z" }))
    assert_raises(Rook::Ingest::DuplicateVisitError) { Rook::Ingest.load(first, second) }
  end

  def test_timestamped_start_and_tabular_date_on_different_days_load
    timed = report_feed(ENCOUNTERS_SOURCE, encounter("enc-a", "period" => { "start" => "2025-01-16T09:30:00Z" }))
    resources = with_feeds(vitals_rows: [ vitals_row ]) { |_, vitals| Rook::Ingest.load(timed, vitals) }
    assert_equal 2, resources.count { |r| r["resourceType"] == "Encounter" }
  end

  # -- A source that cannot say it is a report extract -------------------------

  def test_feed_whose_source_answers_only_id_and_uri_still_loads
    plain = Struct.new(:id, :uri).new("plain-source", "urn:lakeraven:source:plain-source")
    refute_respond_to plain, :report_extract?
    resources = Rook::Ingest.load(Rook::Ingest::ResourceFeed.new(resources: [ encounter("enc-a") ], source: plain))
    assert_equal %w[enc-a], resources.map { |r| r["id"] }
    assert_equal "urn:lakeraven:source:plain-source", resources.first.dig("meta", "source")
  end

  def test_plain_source_feed_beside_a_report_extract_on_one_visit_still_loads
    plain = Struct.new(:id, :uri).new("plain-source", "urn:lakeraven:source:plain-source")
    feed = Rook::Ingest::ResourceFeed.new(resources: [ encounter("enc-a") ], source: plain)
    resources = with_feeds(vitals_rows: [ vitals_row ]) { |_, vitals| Rook::Ingest.load(feed, vitals) }
    assert_equal %w[2025-01-15 2025-01-15], encounter_starts(resources)
  end

  private

  # A finished visit for pt-0001 on 2025-01-15, with +overrides+ merged in.
  def encounter(id, overrides = {})
    {
      "resourceType" => "Encounter", "id" => id, "status" => "finished",
      "subject" => { "reference" => "Patient/pt-0001" }, "period" => { "start" => "2025-01-15" }
    }.merge(overrides)
  end

  def report_feed(source, *resources)
    Rook::Ingest::ResourceFeed.new(resources: resources, source: source)
  end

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
