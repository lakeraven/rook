# frozen_string_literal: true

require "test_helper"
require "cgi/escape"
require "rook/demo"
require "rook/provenance"

# DEMO / REFERENCE ONLY. rook#202 on the demo report surface: a Report says
# when its population held out unconfirmed document-extracted evidence, and
# the UDS text and GPRA preview renderers print that reason. The committed
# fixture populations hold nothing extracted, so their output is unchanged.
class Rook::Demo::DocumentExtractedReportTest < Minitest::Test
  # Literals on purpose: the file must load before the constants exist.
  TAG_SYSTEM = "urn:lakeraven:source-channel"
  EXTRACTED_TAG = { "system" => TAG_SYSTEM, "code" => "document_extracted" }.freeze
  DOCS_SOURCE = "urn:lakeraven:source:demo-docs"
  FHIR_SOURCE = "urn:lakeraven:source:demo-fhir"
  PATIENT_ID = "zztest-alpha"
  REASON_TEXT = "could not determine"

  # A population object that predates rook#202: patients only.
  LegacyPopulation = Struct.new(:patients)

  # -- Report -------------------------------------------------------------------

  def test_report_lists_the_population_excluded_entries
    population = extracted_population

    report = Rook::Demo::Report.gpra(population: population)

    assert_equal population.excluded_unconfirmed, report.excluded_unconfirmed
    assert_equal [ "obs-phq9" ], report.excluded_unconfirmed.map(&:id)
  end

  def test_report_with_excluded_evidence_is_incomplete
    report = Rook::Demo::Report.uds(population: extracted_population)

    refute report.complete?, "a report with unconfirmed extracted evidence must be incomplete"
    assert_equal 1, report.incomplete_reasons.size
    reason = report.incomplete_reasons.first
    assert_includes reason, REASON_TEXT
    assert_match(/(?<![\d.])1(?!\.?\d)/, reason, "the reason does not state the count")
    refute_includes reason, "ZZTEST"
  end

  def test_the_reason_states_how_many_were_excluded
    population = Rook::Demo::SyntheticPopulation.new(
      resources: [ patient, extracted(screening("obs-phq9")), extracted(screening("obs-phq9-b")) ]
    )

    reason = Rook::Demo::Report.uds(population: population).incomplete_reasons.first

    assert_includes reason, REASON_TEXT
    assert_match(/(?<![\d.])2(?!\.?\d)/, reason, "the reason does not state the count")
  end

  def test_report_with_nothing_extracted_is_complete
    report = Rook::Demo::Report.uds(population: Rook::Demo::SyntheticPopulation.new(resources: [ patient, screening("obs-phq9") ]))

    assert_equal [], report.excluded_unconfirmed
    assert report.complete?
    assert_equal [], report.incomplete_reasons
  end

  def test_report_over_a_population_without_the_list_reads_it_as_empty
    report = Rook::Demo::Report.uds(population: LegacyPopulation.new(Rook::Demo::SyntheticPopulation.default.patients))

    assert_equal [], report.excluded_unconfirmed
    assert report.complete?
    assert_equal [], report.incomplete_reasons
  end

  def test_committed_fixture_populations_are_complete
    fixture_populations.each do |name, population|
      report = Rook::Demo::Report.uds(population: population)

      assert_equal [], report.excluded_unconfirmed, name
      assert report.complete?, "#{name} report is incomplete: #{report.incomplete_reasons.inspect}"
      assert_equal [], report.incomplete_reasons, name
    end
  end

  # -- Renderers ------------------------------------------------------------------

  def test_uds_text_states_the_reason
    report = Rook::Demo::Report.uds(population: extracted_population)

    text = Rook::Demo::ReportRenderer.new(report).to_text

    assert_includes text, report.incomplete_reasons.first
    refute_includes report.incomplete_reasons.first, "ZZTEST"
  end

  def test_gpra_preview_states_the_reason
    report = Rook::Demo::Report.gpra(population: extracted_population)

    text = Rook::Demo::GPRAReportRenderer.new(report).to_text

    assert_includes text, report.incomplete_reasons.first
  end

  def test_renderers_say_nothing_when_nothing_was_excluded
    population = Rook::Demo::SyntheticPopulation.new(resources: [ patient, screening("obs-phq9") ])

    refute_includes Rook::Demo::ReportRenderer.new(Rook::Demo::Report.uds(population: population)).to_text, REASON_TEXT
    refute_includes Rook::Demo::GPRAReportRenderer.new(Rook::Demo::Report.gpra(population: population)).to_text, REASON_TEXT
  end

  def test_uds_html_states_the_reason
    report = Rook::Demo::Report.uds(population: extracted_population)

    html = Rook::Demo::ReportRenderer.new(report, provenance: fixed_provenance).to_html

    assert_includes html, CGI.escapeHTML(report.incomplete_reasons.first)
    assert_includes html, REASON_TEXT
  end

  def test_gpra_html_states_the_reason
    report = Rook::Demo::Report.gpra(population: extracted_population)

    html = Rook::Demo::GPRAReportRenderer.new(report, provenance: fixed_provenance).to_html

    assert_includes html, CGI.escapeHTML(report.incomplete_reasons.first)
    assert_includes html, REASON_TEXT
  end

  def test_html_says_nothing_when_nothing_was_excluded
    population = Rook::Demo::SyntheticPopulation.new(resources: [ patient, screening("obs-phq9") ])

    refute_includes Rook::Demo::ReportRenderer.new(Rook::Demo::Report.uds(population: population),
      provenance: fixed_provenance).to_html, REASON_TEXT
    refute_includes Rook::Demo::GPRAReportRenderer.new(Rook::Demo::Report.gpra(population: population),
      provenance: fixed_provenance).to_html, REASON_TEXT
  end

  # Unchanged: the fixture output equals the output for the same patients
  # behind a population that has no excluded list at all. Every renderer
  # shares one fixed Provenance, so the clock cannot tell the outputs apart.
  def test_fixture_output_is_unchanged
    provenance = fixed_provenance
    fixture_populations.each do |name, population|
      legacy = LegacyPopulation.new(population.patients)

      uds = Rook::Demo::ReportRenderer.new(Rook::Demo::Report.uds(population: population), provenance: provenance).to_text
      gpra = Rook::Demo::GPRAReportRenderer.new(Rook::Demo::Report.gpra(population: population), provenance: provenance).to_text

      assert_equal Rook::Demo::ReportRenderer.new(Rook::Demo::Report.uds(population: legacy), provenance: provenance).to_text,
        uds, name
      assert_equal Rook::Demo::GPRAReportRenderer.new(Rook::Demo::Report.gpra(population: legacy), provenance: provenance).to_text,
        gpra, name
      refute_includes uds, REASON_TEXT, name
      refute_includes gpra, REASON_TEXT, name
    end
  end

  def test_default_fixture_text_has_no_incomplete_line
    population = Rook::Demo::SyntheticPopulation.default

    uds = Rook::Demo::ReportRenderer.new(Rook::Demo::Report.uds(population: population), provenance: fixed_provenance).to_text
    gpra = Rook::Demo::GPRAReportRenderer.new(Rook::Demo::Report.gpra(population: population),
      provenance: fixed_provenance).to_text

    refute_match(/^Incomplete/, uds)
    refute_match(/^Incomplete/, gpra)
  end

  private

  # One frozen clock reading and commit, so rendered outputs compare exactly.
  def fixed_provenance
    @fixed_provenance ||= Rook::Provenance.new(
      source_ids: [ "demo-fhir" ], data_set: "synthetic-demo",
      clock: -> { Time.utc(2026, 1, 15, 12, 0, 0) }, git: -> { "abc1234" }, env: {}
    )
  end

  def fixture_populations
    {
      "default" => Rook::Demo::SyntheticPopulation.default,
      "epic" => Rook::Demo::SyntheticPopulation.epic,
      "greenway" => Rook::Demo::SyntheticPopulation.greenway,
      "cerner" => Rook::Demo::SyntheticPopulation.cerner
    }
  end

  def extracted_population
    Rook::Demo::SyntheticPopulation.new(resources: [ patient, extracted(screening("obs-phq9")) ])
  end

  def patient
    {
      "resourceType" => "Patient",
      "id" => PATIENT_ID,
      "name" => [ { "family" => "ZZTEST", "given" => [ "ALPHA" ] } ],
      "gender" => "female",
      "birthDate" => "1980-05-01",
      "meta" => { "source" => FHIR_SOURCE }
    }
  end

  def screening(id)
    {
      "resourceType" => "Observation",
      "id" => id,
      "status" => "final",
      "code" => { "coding" => [ { "system" => "http://loinc.org", "code" => "44261-6" } ] },
      "valueQuantity" => { "value" => 4 },
      "subject" => { "reference" => "Patient/#{PATIENT_ID}" },
      "effectiveDateTime" => "2025-04-01",
      "meta" => { "source" => FHIR_SOURCE }
    }
  end

  def extracted(resource)
    resource.merge("meta" => { "source" => DOCS_SOURCE, "tag" => [ EXTRACTED_TAG.dup ] })
  end
end
