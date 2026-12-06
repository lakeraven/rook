# frozen_string_literal: true

require "fileutils"
require "test_helper"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"

class PopulationEdgesTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer

  def setup
    @population = POP.load
    @root = Dir.mktmpdir
    @feeds = RENDERER.new(@population).render("rpms", root: @root)
    @resources = Rook::Ingest.load(*@feeds)
    @period = @population.period
    @crs_population = Rook::Crs::Population.new(@resources)
    @report = Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period)
  end

  def teardown
    FileUtils.rm_rf(@root) if @root
  end

  def test_visit_window_boundary_qualifies_only_rp013
    refute record("RP012").user_population?(@period)
    assert record("RP013").user_population?(@period)
  end

  def test_age_boundaries_for_depression_screening_strata
    period_end = @period.end
    rp004 = record("RP004")
    rp005 = record("RP005")
    rp006 = record("RP006")

    assert_equal 18, rp004.age_on(period_end)
    id004 = rpms_id("RP004")
    assert @report.in_denominator?(id004, "Depression Screening 18+")
    refute @report.in_denominator?(id004, "Depression Screening 12-17")

    assert_equal 17, rp005.age_on(period_end)
    id005 = rpms_id("RP005")
    assert @report.in_denominator?(id005, "Depression Screening 12-17")
    refute @report.in_denominator?(id005, "Depression Screening 18+")

    assert_equal 85, rp006.age_on(period_end)
  end

  def test_mid_period_deceased_excluded_from_user_population
    rp010 = record("RP010")
    refute rp010.alive_on?(@period.end)
    refute rp010.user_population?(@period)
  end

  def test_beneficiary_fence_excluded_from_user_population
    refute record("RP007").user_population?(@period)
  end

  def test_er_clinic_bp_excluded_from_last_day_readings
    rp002 = record("RP002")
    readings = rp002.last_day_bps(@period)
    assert_equal 1, readings.size
    reading = readings.fetch(0)
    assert_equal Date.new(2025, 9, 1), reading[:date]
    assert_equal 128, reading[:systolic]
    assert_equal 78, reading[:diastolic]
    refute readings.any? { |r| r[:systolic] == 160 && r[:diastolic] == 100 }
  end

  def test_taxonomy_edge_rp008_in_diabetes_good_control
    id = rpms_id("RP008")
    assert @report.in_denominator?(id, "Diabetes: Glycemic Control")
    assert @report.in_numerator?(id, "Good Glycemic Control")
  end

  def test_taxonomy_edge_rp009_outside_diabetes_denominator
    id = rpms_id("RP009")
    refute @report.in_denominator?(id, "Diabetes: Glycemic Control")
  end

  def test_taxonomy_edge_rp015_diabetic_without_documented_a1c
    id = rpms_id("RP015")
    assert @report.in_denominator?(id, "Diabetes: Glycemic Control")
    assert @report.on_patient_list?(id, "diabetic patients without a documented A1c")
  end

  private

  def rpms_id(parity_id)
    "rpms-#{parity_id.downcase}"
  end

  def record(parity_id)
    @crs_population.record(rpms_id(parity_id))
  end
end
