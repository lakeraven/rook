# frozen_string_literal: true

require "test_helper"
require "date"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/seed_renderer"

class ShippedPopulationSeedingTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  SHIPPED_PATH = POP::DEFAULT_PATH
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

  def test_shipped_population_lab_refusals_are_rp008_rp014_rp015_only
    population = POP.load
    error = assert_raises(RENDERER::UnseedableFact) { RENDERER.new(population).render }
    lab_facts = error.facts.select { |_, fact| fact == "labs" }
    assert_equal [ [ "RP008", "labs" ], [ "RP014", "labs" ], [ "RP015", "labs" ] ], lab_facts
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
end
