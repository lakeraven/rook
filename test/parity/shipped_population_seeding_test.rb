# frozen_string_literal: true

require "fileutils"
require "test_helper"
require "date"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/seed_renderer"
require_relative "../../features/parity/support/community_taxonomy_setup"
require_relative "../../features/parity/support/population_renderer"

class ShippedPopulationSeedingTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  COMMUNITY_SETUP = ParityHarness::CommunityTaxonomySetup
  POPULATION_RENDERER = ParityHarness::PopulationRenderer
  SHIPPED_PATH = POP::DEFAULT_PATH
  CHARLIE = "ZZROOKPARITY CHARLIE"
  DM = "Diabetes: Glycemic Control"
  CBP = "Controlling High Blood Pressure"
  DEP18 = "Depression Screening 18+"
  # Stops 28 and 30 are TYPE C hospital locations on the twin (live probe, openrpms bcer-9.0-20261203-78e84d9-ydb).
  def test_shipped_visits_use_twin_clinic_stops_only
    population = POP.load
    population.patients.each do |patient|
      patient.visits.each do |visit|
        clinic = visit.fetch("clinic")
        assert_includes %w[28 30], clinic,
                        "#{patient.parity_id} visit #{visit.fetch("key")} clinic #{clinic.inspect} must be 28 or 30"
        refute_equal "01", clinic, "#{patient.parity_id} must not use clinic stop 01"
      end
    end
  end

  def test_shipped_every_lab_names_a_visit
    population = POP.load
    population.patients.each do |patient|
      Array(patient.labs).each do |lab|
        assert lab.key?("visit"), "#{patient.parity_id} lab must carry visit"
        assert patient.visits.any? { |v| v.fetch("key") == lab.fetch("visit") },
               "#{patient.parity_id} lab visit #{lab.fetch("visit").inspect} must be a patient visit key"
      end
    end
  end

  def test_shipped_population_renders_with_no_unseedable_fact
    population = POP.load
    calls = RENDERER.new(population).render
    refute_empty calls
  end

  def test_shipped_rp008_renders_seed_lab_17856_on_v2
    calls = render_shipped
    lab = calls.find { |c| c.fetch(:ref) == "RP008/labs/1" && c.fetch(:method) == :seed_lab }
    refute_nil lab
    assert_equal "17856-6", lab.fetch(:args).fetch(:loinc)
    assert_equal 7.2, lab.fetch(:args).fetch(:value)
    assert_equal({ ref: "RP008/v2" }, lab.fetch(:args).fetch(:visit_ien))
  end

  def test_shipped_rp015_renders_seed_lab_59261_on_v2
    calls = render_shipped
    lab = calls.find { |c| c.fetch(:ref) == "RP015/labs/1" && c.fetch(:method) == :seed_lab }
    refute_nil lab
    assert_equal "59261-8", lab.fetch(:args).fetch(:loinc)
    assert_equal 64, lab.fetch(:args).fetch(:value)
    assert_equal({ ref: "RP015/v2" }, lab.fetch(:args).fetch(:visit_ien))
  end

  def test_shipped_rp014_renders_seed_lab_with_nil_value_on_v2
    calls = render_shipped
    lab = calls.find { |c| c.fetch(:ref) == "RP014/labs/1" && c.fetch(:method) == :seed_lab }
    refute_nil lab
    assert_equal "4548-4", lab.fetch(:args).fetch(:loinc)
    assert_nil lab.fetch(:args).fetch(:value)
    assert_equal({ ref: "RP014/v2" }, lab.fetch(:args).fetch(:visit_ien))
  end

  def test_shipped_rp020_patient_community_and_seed_patient
    population = POP.load
    patient = population.patients.find { |p| p.parity_id == "RP020" }
    refute_nil patient, "shipped population must include RP020"
    assert_equal "ZZROOKPARITY,TANSY", patient.name
    assert_equal CHARLIE, patient.community
    refute population.gpra_communities.include?(CHARLIE)
    calls = RENDERER.new(population).render
    seed = calls.find { |c| c.fetch(:parity_id) == "RP020" && c.fetch(:method) == :seed_patient }
    refute_nil seed
    assert_equal CHARLIE, seed.fetch(:args).fetch(:community)
  end

  def test_shipped_population_communities_match_taxonomy_setup
    assert COMMUNITY_SETUP.const_defined?(:OUTSIDE_COMMUNITIES),
           "CommunityTaxonomySetup must define OUTSIDE_COMMUNITIES"
    outside = COMMUNITY_SETUP.const_get(:OUTSIDE_COMMUNITIES)
    data = YAML.safe_load_file(SHIPPED_PATH, permitted_classes: [ Date ], aliases: false)
    names = data.fetch("communities").map { |row| row.fetch("name") }
    filed = COMMUNITY_SETUP::COMMUNITIES + outside
    assert_equal filed.sort, names.sort
    data.fetch("communities").each do |row|
      name = row.fetch("name")
      in_taxonomy = row.fetch("gpra_taxonomy")
      if COMMUNITY_SETUP::COMMUNITIES.include?(name)
        assert in_taxonomy, "#{name} must be in the GPRA taxonomy"
      elsif outside.include?(name)
        refute in_taxonomy, "#{name} must be outside the GPRA taxonomy"
      else
        flunk "unknown community #{name}"
      end
    end
  end

  def test_rp020_is_in_no_rook_measure_denominator
    population = POP.load
    refute_nil population.patients.find { |p| p.parity_id == "RP020" }, "shipped population must include RP020"
    refute_nil population.patients.find { |p| p.parity_id == "RP018" }, "shipped population must include RP018"

    root = Dir.mktmpdir
    feeds = POPULATION_RENDERER.new(population).render("rpms", root: root)
    resources = Rook::Ingest.load(*feeds)
    rp020_patient = resources.find { |r| r["resourceType"] == "Patient" && r["id"] == "rpms-rp020" }
    refute_nil rp020_patient, "loaded resources must include Patient rpms-rp020"

    report = Rook::Crs::NationalGpraReport.new(resources: resources, period: population.period)
    id_rp018 = "rpms-rp018"
    assert report.in_denominator?(id_rp018, DM), "RP018 must be in #{DM} denominator"
    assert report.in_denominator?(id_rp018, DEP18), "RP018 must be in #{DEP18} denominator"

    id_rp020 = "rpms-rp020"
    [ DM, CBP, DEP18 ].each do |label|
      refute report.in_denominator?(id_rp020, label), "RP020 must be outside #{label} denominator"
    end
  ensure
    FileUtils.rm_rf(root) if root
  end

  def test_rp004_has_phq9_vital_and_no_povs
    patient = POP.load.patients.find { |p| p.parity_id == "RP004" }
    refute_nil patient
    assert_empty Array(patient.povs)
    phq9 = Array(patient.vitals).find { |v| v.fetch("type") == "PHQ9" }
    refute_nil phq9, "RP004 must carry a PHQ9 vital"
    assert_equal 4, phq9.fetch("score")
    assert_equal "v1", phq9.fetch("visit")
  end

  def test_rp018_and_rp019_carry_expected_clinical_facts
    population = POP.load
    rp018 = population.patients.find { |p| p.parity_id == "RP018" }
    rp019 = population.patients.find { |p| p.parity_id == "RP019" }
    refute_nil rp018
    refute_nil rp019
    assert_equal "ZZROOKPARITY,RUNE", rp018.name
    assert_equal "ZZROOKPARITY,SABLE", rp019.name

    rp018_lab = Array(rp018.labs).first
    refute_nil rp018_lab
    assert_equal "4548-4", rp018_lab.fetch("loinc")
    assert_equal 10, rp018_lab.fetch("value")
    assert_equal "v2", rp018_lab.fetch("visit")

    rp019_vital = Array(rp019.vitals).find { |v| v.fetch("type") == "BP" }
    refute_nil rp019_vital
    assert_equal 128, rp019_vital.fetch("systolic")
    assert_equal 78, rp019_vital.fetch("diastolic")
    assert_equal "v2", rp019_vital.fetch("visit")
    assert_empty Array(rp019.labs)
  end

  def test_rp001_rp018_rp019_subset_renders_seed_lab_and_bp_measurement
    data = YAML.safe_load_file(SHIPPED_PATH, permitted_classes: [ Date ], aliases: false)
    keep = %w[RP001 RP018 RP019]
    data["patients"] = data.fetch("patients").select { |row| keep.include?(row.fetch("parity_id")) }
    population = POP.new(data)
    calls = RENDERER.new(population).render

    rp001_lab = calls.find { |c| c.fetch(:ref) == "RP001/labs/1" && c.fetch(:method) == :seed_lab }
    refute_nil rp001_lab
    assert_equal({ ref: "RP001/v2" }, rp001_lab.fetch(:args).fetch(:visit_ien))

    rp018_lab = calls.find { |c| c.fetch(:ref) == "RP018/labs/1" && c.fetch(:method) == :seed_lab }
    refute_nil rp018_lab
    assert_equal 10, rp018_lab.fetch(:args).fetch(:value)
    assert_equal({ ref: "RP018/v2" }, rp018_lab.fetch(:args).fetch(:visit_ien))

    rp019_bp = calls.find { |c| c.fetch(:ref) == "RP019/vitals/1" && c.fetch(:method) == :seed_measurement }
    refute_nil rp019_bp
    assert_equal "BP", rp019_bp.fetch(:args).fetch(:type)
    assert_equal "128/78", rp019_bp.fetch(:args).fetch(:value)
  end

  private

  def render_shipped
    RENDERER.new(POP.load).render
  end
end
