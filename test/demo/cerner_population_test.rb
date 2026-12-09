# frozen_string_literal: true

require "test_helper"
require "rook/demo"
require "rook/crs"

# DEMO / REFERENCE ONLY — the Oracle Health-labelled (Cerner platform) synthetic
# bulk export loads through the same ingest seam as the other demo populations and
# feeds the CRS-faithful NationalGpraReport engine (non-zero denominators).
class Rook::Demo::CernerPopulationTest < Minitest::Test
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
    resources = Rook::Ingest.load(*feeds)
    Rook::Crs::NationalGpraReport.new(
      resources: resources,
      period: Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
    )
  end

  # ---------------------------------------------------------------------------
  # Ingest seam and provenance
  # ---------------------------------------------------------------------------

  def test_cerner_descriptors_carry_the_cerner_platform
    primary = Rook::Demo::SyntheticPopulation::CERNER_PRIMARY_SOURCE
    supplemental = Rook::Demo::SyntheticPopulation::CERNER_SUPPLEMENTAL_SOURCE

    assert_equal "demo-cerner-fhir", primary.id
    assert_equal :cerner, primary.platform
    assert primary.primary?

    assert_equal "demo-cerner-supplemental", supplemental.id
    assert_equal :cerner, supplemental.platform
    assert supplemental.supplemental?
  end

  def test_loads_the_cerner_population_through_the_ingest_seam
    refute_empty @population.patients
  end

  def test_cerner_patient_ids_are_prefixed
    @population.patients.each do |patient|
      assert patient.id.start_with?("cerner-"),
        "expected id to start with cerner-, got #{patient.id}"
    end
  end

  def test_resources_carry_per_channel_cerner_provenance
    observations = @population.patients.flat_map(&:observations)
    supplemental, clinical = observations.partition(&:supplemental_attribute?)

    refute_empty clinical
    assert(clinical.all? { |o| o.source_id == "demo-cerner-fhir" })
    refute_empty supplemental
    assert(supplemental.all? { |o| o.source_id == "demo-cerner-supplemental" })

    coverages = @population.patients.flat_map(&:coverages)
    refute_empty coverages
    assert(coverages.all? { |c| c.source_id == "demo-cerner-supplemental" })
  end

  def test_all_four_populations_are_disjoint_by_resource_identity
    fixtures = Rook::Demo::SyntheticPopulation::FIXTURES_DIR
    sp = Rook::Demo::SyntheticPopulation
    rpms_patients = sp.default.patients.size
    epic_patients = sp.epic.patients.size
    greenway_patients = sp.greenway.patients.size
    cerner_patients = sp.cerner.patients.size

    feeds = [
      [ File.join(fixtures, "primary_fhir"), sp::PRIMARY_SOURCE ],
      [ File.join(fixtures, "supplemental"), sp::SUPPLEMENTAL_SOURCE ],
      [ File.join(fixtures, "epic", "primary_fhir"), sp::EPIC_PRIMARY_SOURCE ],
      [ File.join(fixtures, "epic", "supplemental"), sp::EPIC_SUPPLEMENTAL_SOURCE ],
      [ File.join(fixtures, "greenway", "primary_fhir"), sp::GREENWAY_PRIMARY_SOURCE ],
      [ File.join(fixtures, "greenway", "supplemental"), sp::GREENWAY_SUPPLEMENTAL_SOURCE ],
      [ File.join(fixtures, "cerner", "primary_fhir"), sp::CERNER_PRIMARY_SOURCE ],
      [ File.join(fixtures, "cerner", "supplemental"), sp::CERNER_SUPPLEMENTAL_SOURCE ]
    ].map { |dir, source| Rook::Ingest::NdjsonFeed.directory(dir, source: source) }

    resources = Rook::Ingest.load(*feeds)
    expected = rpms_patients + epic_patients + greenway_patients + cerner_patients
    assert_equal expected, resources.count { |r| r["resourceType"] == "Patient" }
  end

  def test_cerner_clinic_label_names_oracle_health_without_shaped_wording
    label = Rook::Demo::Report::CERNER_CLINIC_LABEL

    assert_includes label, "Oracle Health-labelled source"
    assert_includes label, "synthetic"
    refute_match(/shaped/i, label)
  end

  def test_reports_render_over_the_cerner_population
    label = Rook::Demo::Report::CERNER_CLINIC_LABEL
    uds = Rook::Demo::Report.uds(population: @population, clinic_label: label)
    gpra = Rook::Demo::Report.gpra(population: @population, clinic_label: label)

    [ Rook::Demo::ReportRenderer.new(uds).to_html,
      Rook::Demo::GPRAReportRenderer.new(gpra).to_html ].each do |html|
      assert_includes html, label
    end
  end

  # ---------------------------------------------------------------------------
  # CRS engine over the cerner fixture set
  # ---------------------------------------------------------------------------

  def test_crs_national_gpra_report_counts_every_measure
    report = cerner_crs_report

    assert_operator report.results.size, :>=, 5
    report.results.each do |result|
      assert_operator result.denominator, :>, 0,
        "measure #{result.measure.id} has zero denominator"
    end
  end

  def test_crs_poor_glycemic_control_mixes_controlled_and_uncontrolled_diabetics
    report = cerner_crs_report
    poor = result_for(report, "crs-v26-diabetes-poor-glycemic-control")

    assert_operator poor.numerator, :>, 0
    assert_operator poor.numerator, :<, poor.denominator
  end
end
