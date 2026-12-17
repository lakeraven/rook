# frozen_string_literal: true

require "fileutils"
require "json"
require "test_helper"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

class PopulationEdgesTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  DM = "Diabetes: Glycemic Control"
  CBP = "Controlling High Blood Pressure"
  DEP12 = "Depression Screening 12-17"
  DEP18 = "Depression Screening 18+"
  GOOD = "Good Glycemic Control"
  FLU6 = "Influenza 6 months-17"
  FLU18 = "Influenza 18+"
  NO_A1C = "diabetic patients without a documented A1c"
  GOLDEN_MEMBERSHIP = {
    "RP001" => { denom: %w[DM DEP18 FLU18], numer: %w[DM], no_a1c: false },
    "RP002" => { denom: %w[CBP DEP18 FLU18], numer: %w[CBP], no_a1c: false },
    "RP003" => { denom: %w[DEP12 FLU6], numer: %w[DEP12], no_a1c: false },
    "RP004" => { denom: %w[DEP12 FLU6], numer: %w[DEP12], no_a1c: false },
    "RP005" => { denom: %w[DEP12 FLU6], numer: %w[DEP12], no_a1c: false },
    "RP006" => { denom: %w[CBP DEP18 FLU18], numer: [], no_a1c: false },
    "RP007" => { denom: [], numer: [], no_a1c: false },
    "RP008" => { denom: %w[DM DEP18 FLU18], numer: %w[GOOD], no_a1c: false },
    "RP009" => { denom: %w[DEP18 FLU18], numer: [], no_a1c: false },
    "RP010" => { denom: [], numer: [], no_a1c: false },
    "RP011" => { denom: %w[CBP DEP18 FLU18], numer: %w[CBP], no_a1c: false },
    "RP012" => { denom: [], numer: [], no_a1c: false },
    "RP013" => { denom: %w[DEP18 FLU18], numer: [], no_a1c: false },
    "RP014" => { denom: %w[DM DEP18 FLU18], numer: [], no_a1c: false },
    "RP015" => { denom: %w[DM DEP18 FLU18], numer: [], no_a1c: true },
    "RP016" => { denom: %w[DEP18 FLU18], numer: [], no_a1c: false },
    "RP017" => { denom: %w[DEP18 FLU18], numer: [], no_a1c: false },
    "RP018" => { denom: %w[DM DEP18 FLU18], numer: %w[DM], no_a1c: false },
    "RP019" => { denom: %w[CBP DEP18 FLU18], numer: %w[CBP], no_a1c: false },
    "RP020" => { denom: [], numer: [], no_a1c: false },
    "RP021" => { denom: %w[DEP18 FLU18], numer: %w[DEP18], no_a1c: false },
    "RP022" => { denom: %w[FLU6], numer: [], no_a1c: false },
    "RP023" => { denom: %w[DEP18 FLU18], numer: [], no_a1c: false },
    "RP024" => { denom: %w[DEP12 FLU6], numer: [], no_a1c: false },
    "RP025" => { denom: %w[FLU6], numer: [], no_a1c: false },
    "RP026" => { denom: %w[FLU6], numer: %w[FLU6], no_a1c: false },
    "RP027" => { denom: %w[DEP18 FLU18], numer: %w[FLU18], no_a1c: false },
    "RP028" => { denom: %w[DEP18 FLU18], numer: %w[FLU18], no_a1c: false },
    "RP029" => { denom: %w[DEP18 FLU18], numer: [], no_a1c: false },
    "RP030" => { denom: %w[FLU6], numer: [], no_a1c: false },
    "RP031" => { denom: %w[DEP18 FLU18], numer: %w[FLU18], no_a1c: false }
  }.freeze
  DENOM_LABEL = {
    "DM" => DM, "CBP" => CBP, "DEP12" => DEP12, "DEP18" => DEP18, "FLU6" => FLU6, "FLU18" => FLU18
  }.freeze
  NUMER_LABEL = DENOM_LABEL.merge("GOOD" => GOOD).freeze
  # Committed CRS golden master label for each hand-kept key. DM's denominator
  # is both glycemic lists; DM's numerator is CRS's poor-control list.
  CRS_DENOM_LABELS = {
    "DM" => [ "Poor Glycemic Control", "Good Glycemic Control" ],
    "CBP" => [ CBP ], "DEP12" => [ DEP12 ], "DEP18" => [ DEP18 ], "FLU6" => [ FLU6 ], "FLU18" => [ FLU18 ]
  }.freeze
  CRS_NUMER_LABEL = {
    "DM" => "Poor Glycemic Control", "GOOD" => GOOD, "CBP" => CBP,
    "DEP12" => DEP12, "DEP18" => DEP18, "FLU6" => FLU6, "FLU18" => FLU18
  }.freeze
  COMMERCIAL_PLATFORMS = (RENDERER::PLATFORMS - %w[rpms]).freeze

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
    period_start = @period.first
    period_end = @period.end
    rp004 = record("RP004")
    rp005 = record("RP005")
    rp006 = record("RP006")
    rp021 = record("RP021")

    assert_equal 17, rp004.crs_age_on(period_start)
    id004 = rpms_id("RP004")
    assert @report.in_denominator?(id004, DEP12)
    refute @report.in_denominator?(id004, DEP18)

    assert_equal 17, rp005.crs_age_on(period_start)
    assert @report.in_denominator?(rpms_id("RP005"), DEP12)
    refute @report.in_denominator?(rpms_id("RP005"), DEP18)

    assert_equal 18, rp021.crs_age_on(period_start)
    id021 = rpms_id("RP021")
    assert @report.in_denominator?(id021, DEP18)
    refute @report.in_denominator?(id021, DEP12)

    assert_equal 85, rp006.age_on(period_end)
  end

  def test_shipped_population_pins_depression_eighteen_boundary_at_period_start
    period_start = @population.period.first
    day_before = period_start - 1
    boundary_patient = @population.patients.find do |p|
      crs_age_on(period_start, p.dob) == 18 && crs_age_on(day_before, p.dob) == 17
    end
    refute_nil boundary_patient,
               "expected a parity patient at CRS depression-screening age 18 on the report period start"
    assert_includes Array(boundary_patient.cohorts), "age-boundary"
    assert_equal "RP021", boundary_patient.parity_id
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
    assert @report.in_denominator?(id, DM)
    assert @report.in_numerator?(id, GOOD)
  end

  def test_taxonomy_edge_rp009_outside_diabetes_denominator
    id = rpms_id("RP009")
    refute @report.in_denominator?(id, DM)
  end

  def test_taxonomy_edge_rp015_diabetic_without_documented_a1c
    id = rpms_id("RP015")
    assert @report.in_denominator?(id, DM)
    assert @report.on_patient_list?(id, NO_A1C)
  end

  def test_golden_report_membership_matches_committed_population
    assert_equal @population.parity_ids.sort, GOLDEN_MEMBERSHIP.keys.sort,
                 "golden table must list every committed parity id"

    @population.parity_ids.each do |parity_id|
      assert_golden_membership(parity_id, GOLDEN_MEMBERSHIP.fetch(parity_id))
    end

    rp010_encounters = record("RP010").encounters
    assert rp010_encounters.any? { |e| e.dig("class", "code") == "IMP" },
           "RP010 must carry a hospitalization (IMP) encounter"

    rp014 = record("RP014")
    assert_equal Date.new(2024, 11, 1), rp014.first_diabetes_evidence_date
    assert rp014.a1c_documented?(@period)
    assert_nil rp014.latest_a1c(@period)

    assert_equal Date.new(2025, 6, 1), record("RP016").first_diabetes_evidence_date

    assert_equal 86, record("RP017").age_on(@period.end)
  end

  # The hand-kept table is worked from the population and the measure rules;
  # the committed CRS recording must agree with it id by id (rook#257).
  def test_golden_membership_agrees_with_committed_crs_golden_master
    path = ParityHarness::ParityTable.crs_golden_path(@population)
    assert File.file?(path), "committed CRS golden master #{File.basename(path)} is missing"
    measures = JSON.parse(File.read(path, encoding: "UTF-8")).fetch("measures")

    CRS_DENOM_LABELS.each do |key, labels|
      expected = GOLDEN_MEMBERSHIP.select { |_id, row| row[:denom].include?(key) }.keys.sort
      refute_empty expected, "hand table lists no #{key} denominator member"
      labels.each do |label|
        assert_equal expected, measures.fetch(label).fetch("denominator").sort, "#{label} CRS denominator"
      end
    end
    CRS_NUMER_LABEL.each do |key, label|
      expected = GOLDEN_MEMBERSHIP.select { |_id, row| row[:numer].include?(key) }.keys.sort
      assert_equal expected, measures.fetch(label).fetch("numerator").sort, "#{label} CRS numerator"
    end
  end

  def test_commercial_platform_records_match_rpms_clinical_facts
    rpms_root = Dir.mktmpdir
    rpms_feeds = RENDERER.new(@population).render("rpms", root: rpms_root)
    rpms_population = Rook::Crs::Population.new(Rook::Ingest.load(*rpms_feeds))
    hy_window = (@period.first << 12)..@period.end

    COMMERCIAL_PLATFORMS.each do |platform|
      Dir.mktmpdir do |root|
        feeds = RENDERER.new(@population).render(platform, root: root)
        commercial = Rook::Crs::Population.new(Rook::Ingest.load(*feeds))

        @population.patients.each do |patient|
          parity_id = patient.parity_id
          rpms_rec = rpms_population.record(rpms_id(parity_id))
          comm_rec = commercial.record("#{platform}-#{parity_id.downcase}")

          assert_equal patient.visits.size, comm_rec.encounters.size,
                       "#{platform} #{parity_id} encounter count"
          assert_equal rpms_rec.qualifying_visit_dates.sort, comm_rec.qualifying_visit_dates.sort
          assert_equal rpms_rec.first_diabetes_evidence_date, comm_rec.first_diabetes_evidence_date
          assert_equal rpms_rec.diabetes_pov_visit_dates.sort, comm_rec.diabetes_pov_visit_dates.sort

          rpms_a1c = rpms_rec.latest_a1c(@period)
          comm_a1c = comm_rec.latest_a1c(@period)
          assert_equal rpms_a1c&.value, comm_a1c&.value
          assert_equal rpms_a1c&.date, comm_a1c&.date
          assert_equal rpms_rec.a1c_documented?(@period), comm_rec.a1c_documented?(@period)
          assert_equal rpms_rec.depression_screened?(@period), comm_rec.depression_screened?(@period)
          assert_equal rpms_rec.hypertension_dx_in?(hy_window), comm_rec.hypertension_dx_in?(hy_window)
          assert_equal rpms_rec.alive_on?(@period.end), comm_rec.alive_on?(@period.end)
          assert_equal rpms_rec.age_on(@period.end), comm_rec.age_on(@period.end)
        end
      end
    end
  ensure
    FileUtils.rm_rf(rpms_root) if rpms_root
  end

  private

  def assert_golden_membership(parity_id, expected)
    id = rpms_id(parity_id)
    DENOM_LABEL.each do |key, label|
      if expected[:denom].include?(key)
        assert @report.in_denominator?(id, label), "#{parity_id} expected in #{label} denominator"
      else
        refute @report.in_denominator?(id, label), "#{parity_id} expected outside #{label} denominator"
      end
    end

    NUMER_LABEL.each do |key, label|
      if expected[:numer].include?(key)
        assert @report.in_numerator?(id, label), "#{parity_id} expected in #{label} numerator"
      else
        refute @report.in_numerator?(id, label), "#{parity_id} expected outside #{label} numerator"
      end
    end

    if expected[:no_a1c]
      assert @report.on_patient_list?(id, NO_A1C), "#{parity_id} expected on #{NO_A1C}"
    else
      refute @report.on_patient_list?(id, NO_A1C), "#{parity_id} expected off #{NO_A1C}"
    end
  end

  def rpms_id(parity_id)
    "rpms-#{parity_id.downcase}"
  end

  def record(parity_id)
    @crs_population.record(rpms_id(parity_id))
  end

  def crs_age_on(date, dob)
    ((date - dob).to_i * 4) / 1461
  end
end
