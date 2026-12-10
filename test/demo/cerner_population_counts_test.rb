# frozen_string_literal: true

require "date"
require "json"
require "test_helper"
require "rook/demo"
require "rook/crs"

# Pinned, hand-authored counts for the Oracle Health-labelled synthetic
# population. Patient labels C01..C24 follow examples/generate_cerner_population.rb.
class Rook::Demo::CernerPopulationCountsTest < Minitest::Test
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  def setup
    @population = Rook::Demo::SyntheticPopulation.cerner
  end

  def result_for(report, measure_id)
    report.results.find { |r| r.measure.id == measure_id } ||
      flunk("no result for #{measure_id}")
  end

  def cerner_crs_report
    fixtures = Rook::Demo::SyntheticPopulation::FIXTURES_DIR
    sp = Rook::Demo::SyntheticPopulation
    feeds = [
      Rook::Ingest::NdjsonFeed.directory(File.join(fixtures, "cerner", "primary_fhir"),
        source: sp::CERNER_PRIMARY_SOURCE),
      Rook::Ingest::NdjsonFeed.directory(File.join(fixtures, "cerner", "supplemental"),
        source: sp::CERNER_SUPPLEMENTAL_SOURCE)
    ]
    Rook::Crs::NationalGpraReport.new(resources: Rook::Ingest.load(*feeds), period: PERIOD)
  end

  def test_patient_count
    # C01..C24.
    assert_equal 24, @population.patients.size
  end

  def test_demo_uds_counts
    report = Rook::Demo::Report.uds(population: @population,
      clinic_label: Rook::Demo::Report::CERNER_CLINIC_LABEL)

    diabetes = result_for(report, "uds-6b-diabetes-hba1c-poor-control")
    # C01-C08 and C16: age 18-75 with a diabetes code.
    assert_equal 9, diabetes.denominator
    # C01 A1c 11, C03 no A1c, C04 A1c 10, C07 A1c 12, C16 A1c 10.
    assert_equal 5, diabetes.numerator

    bp = result_for(report, "uds-6b-controlling-high-blood-pressure")
    # C01, C05, C09-C15, and C17: age 18-85 with hypertension.
    assert_equal 10, bp.denominator
    # C01, C09, C11, C13, C14, C15, C17: latest BP below 140/90.
    assert_equal 7, bp.numerator
  end

  def test_demo_gpra_counts
    report = Rook::Demo::Report.gpra(population: @population,
      clinic_label: Rook::Demo::Report::CERNER_CLINIC_LABEL)

    diabetes = result_for(report, "demo-gpra-diabetes-poor-glycemic-control")
    # Same 18-75 diabetics as UDS: C01-C08 and C16.
    assert_equal 9, diabetes.denominator
    # Same poor-control set as UDS: C01, C03, C04, C07, C16.
    assert_equal 5, diabetes.numerator

    bp = result_for(report, "demo-gpra-controlling-high-blood-pressure")
    # Same 18-85 hypertension set as UDS: C01, C05, C09-C15, C17.
    assert_equal 10, bp.denominator
    # Same controlled set as UDS: C01, C09, C11, C13, C14, C15, C17.
    assert_equal 7, bp.numerator

    screening = result_for(report, "demo-gpra-depression-screening")
    # Every patient except C21 (age 8).
    assert_equal 23, screening.denominator
    # PHQ-9 in period: C01, C02, C04, C06, C07, C09, C11, C13, C15, C16, C18, C20, C22, C24.
    assert_equal 14, screening.numerator
  end

  def test_crs_national_gpra_counts
    report = cerner_crs_report

    poor = result_for(report, "crs-v26-diabetes-poor-glycemic-control")
    # C01-C06: user population, diabetes before the period, two visits in 2025.
    # C07's A1c 12 and PHQ-9 sit on its only visit (2025-03-10), so it stays out.
    assert_equal 6, poor.denominator
    # C01 A1c 11 and C04 A1c 10. C03 has no resulted A1c, so is not poor control.
    assert_equal 2, poor.numerator

    good = result_for(report, "crs-v26-diabetes-good-glycemic-control")
    # Same user-pop diabetic denominator as poor control: C01-C06.
    assert_equal 6, good.denominator
    # C02 A1c 7 and C06 A1c 6.
    assert_equal 2, good.numerator

    bp = result_for(report, "crs-v26-controlling-high-blood-pressure")
    # C01, C05, C09-C12: user population, hypertension in the lookback, not ESRD or pregnant.
    assert_equal 6, bp.denominator
    # C01, C09, C11: a last-day reading below 140/90.
    assert_equal 3, bp.numerator

    adolescents = result_for(report, "crs-v26-depression-screening-12-17")
    # C18 and C19: user population, CRS age 15 and 13 at period start
    # (calendar 16 and 14 at period end). C20 is calendar 12 at period end
    # (born 2013-07-01) and CRS age 11 at period start, so outside 12-17.
    assert_equal 2, adolescents.denominator
    # C18 has a PHQ-9 in the period. C19 does not. C20's PHQ-9 is outside the denominator.
    assert_equal 1, adolescents.numerator

    adults = result_for(report, "crs-v26-depression-screening-18-")
    # C01-C15 and C22-C24: user population, age 18 or older.
    assert_equal 18, adults.denominator
    # Screened members of that denominator: C01, C02, C04, C06, C07, C09, C11, C13, C15, C22, C24.
    assert_equal 11, adults.numerator
  end

  def test_primary_observations_reference_a_same_day_encounter
    primary = File.join(Rook::Demo::SyntheticPopulation::FIXTURES_DIR, "cerner", "primary_fhir")
    observations = ndjson(File.join(primary, "Observation.ndjson"))
    encounters = ndjson(File.join(primary, "Encounter.ndjson")).to_h { |enc| [ enc["id"], enc ] }

    refute_empty observations
    observations.each do |obs|
      ref = obs.dig("encounter", "reference")
      assert ref, "#{obs['id']} does not reference an encounter"
      encounter = encounters[ref.split("/").last]
      assert encounter, "#{obs['id']} references #{ref}, which is not an Encounter"
      assert_equal obs.dig("subject", "reference"), encounter.dig("subject", "reference"),
        "#{obs['id']} encounter belongs to a different patient"
      assert_equal Date.parse(encounter.dig("period", "start").to_s),
        Date.parse(obs.fetch("effectiveDateTime").to_s),
        "#{obs['id']} effective date does not match its encounter start"
    end
  end

  def ndjson(path)
    File.readlines(path, chomp: true).reject(&:empty?).map { |line| JSON.parse(line) }
  end
end
