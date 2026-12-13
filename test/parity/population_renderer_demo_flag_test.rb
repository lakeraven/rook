# frozen_string_literal: true

require "test_helper"
require "json"
require "tmpdir"
require "rook/crs/national_gpra_report"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"

# CRS 26.0 §1.2.1: no synthetic parity patient is in the RPMS Demo/Test
# Patient Search Template (DPST), and the rpms rendering says so on every
# Patient. DPST is an RPMS template, so no other platform carries the flag.
class PopulationRendererDemoFlagTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  # Literal on purpose: the test must load before the constant exists.
  DEMO_URL = "https://terminology.lakeraven.com/StructureDefinition/rpms-demo-patient"
  NON_RPMS = RENDERER::PLATFORMS - [ "rpms" ]

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
  end

  def test_demo_url_is_the_terminology_constant
    assert_equal DEMO_URL, Rook::Crs::Terminology::DEMO_PATIENT_EXT
  end

  def test_every_rpms_patient_carries_exactly_one_false_demo_flag
    patients = rendered_patients("rpms")

    assert_equal @population.parity_ids.size, patients.size
    patients.each do |patient|
      flags = demo_entries(patient)
      assert_equal [ { "url" => DEMO_URL, "valueBoolean" => false } ], flags,
        "rpms Patient #{patient["id"]} must carry exactly one DPST flag, false"
    end
  end

  def test_no_other_platform_carries_the_demo_flag
    refute_empty NON_RPMS
    NON_RPMS.each do |platform|
      Dir.mktmpdir do |root|
        resources = Rook::Ingest.load(*@renderer.render(platform, root: root))
        refute_empty resources
        refute JSON.generate(resources).include?(DEMO_URL), "#{platform} rendering carries the RPMS DPST flag"
      end
    end
  end

  def test_every_rpms_patient_reads_not_demo
    Dir.mktmpdir do |root|
      resources = Rook::Ingest.load(*@renderer.render("rpms", root: root))
      as_of = period_end
      statuses = Rook::Crs::Population.new(resources).patients.map { |patient| patient.demo_status(as_of) }

      assert_equal @population.parity_ids.size, statuses.size
      assert_equal [ :not_demo ], statuses.uniq
    end
  end

  def test_rpms_report_from_the_shipped_population_is_complete
    report = report_for("rpms")

    assert_equal true, report.complete?
    assert_equal 0, report.demo_status_unreadable_count
    assert_equal [], report.incomplete_reasons
  end

  # DPST is an RPMS template, so every epic Patient reads :unreadable. Only
  # those in a denominator count against the report (CRS 26.0 §1.2.1).
  def test_epic_report_counts_only_unreadable_patients_in_a_denominator
    Dir.mktmpdir do |root|
      resources = Rook::Ingest.load(*@renderer.render("epic", root: root))
      patients = Rook::Crs::Population.new(resources).patients
      report = Rook::Crs::NationalGpraReport.new(resources: resources, period: @population.period)

      assert_equal @population.parity_ids.size, patients.size
      as_of = period_end
      assert_equal [ :unreadable ], patients.map { |patient| patient.demo_status(as_of) }.uniq

      labels = Rook::Crs::NationalGpraReport::MEASURES.keys
      refute_empty labels
      counted = patients.count do |patient|
        labels.any? { |label| report.in_denominator?(patient.id, label) }
      end

      assert_equal counted, report.demo_status_unreadable_count
      assert_equal counted.zero?, report.complete?
      assert_equal counted.zero?, report.incomplete_reasons.empty?
    end
  end

  private

  # The end of the report period: the day demo_status reads name periods on.
  def period_end
    Rook::ReportingPeriod.wrap(@population.period).end
  end

  def rendered_patients(platform)
    Dir.mktmpdir do |root|
      resources = Rook::Ingest.load(*@renderer.render(platform, root: root))
      resources.select { |resource| resource["resourceType"] == "Patient" }
    end
  end

  def demo_entries(patient)
    patient.fetch("extension", []).select { |entry| entry["url"] == DEMO_URL }
  end

  def report_for(platform)
    Dir.mktmpdir do |root|
      resources = Rook::Ingest.load(*@renderer.render(platform, root: root))
      Rook::Crs::NationalGpraReport.new(resources: resources, period: @population.period)
    end
  end
end
