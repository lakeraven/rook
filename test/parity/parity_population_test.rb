# frozen_string_literal: true

require "test_helper"
require "date"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/community_taxonomy_setup"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"

class ParityPopulationTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  TAXONOMY_COMMUNITIES = ParityHarness::CommunityTaxonomySetup::COMMUNITIES
  T = Rook::Crs::Terminology

  def test_committed_population_loads_with_valid_identity_and_communities
    population = POP.load
    assert_equal Date.new(2025, 1, 1)..Date.new(2025, 12, 31), population.period
    ids = population.parity_ids
    assert_equal ids.uniq.sort, ids.sort, "parity ids must be unique"
    population.patients.each do |patient|
      assert patient.name.start_with?("ZZROOKPARITY,"), patient.name
      assert patient.community.start_with?("ZZROOKPARITY "), patient.community
      assert_includes population.communities, patient.community
      assert_includes TAXONOMY_COMMUNITIES, patient.community
    end
    population.communities.each do |name|
      assert name.start_with?("ZZROOKPARITY "), name
    end
  end

  def test_committed_population_includes_edge_cohort_tags_and_substance
    population = POP.load
    period_end = population.period.end
    cohorts = population.patients.flat_map { |p| p.cohorts }
    %w[age-boundary taxonomy-edge mid-period-change].each do |tag|
      assert_includes cohorts, tag, "expected a patient tagged #{tag}"
    end

    ages_at_end = population.patients.map { |p| age_on(period_end, p.dob) }
    assert_includes ages_at_end, 18, "expected a patient who is exactly 18 on period end"
    assert_includes ages_at_end, 17, "expected a patient who is 17 on period end (day-after boundary)"

    assert population.patients.any? { |p| p.deceased && population.period.cover?(p.deceased) },
      "expected a patient deceased inside the report period"

    pov_codes = population.patients.flat_map do |patient|
      patient.povs.map { |pov| pov.fetch("code") }
    end
    taxonomy_edge_pov = pov_codes.find do |code|
      code.to_s.start_with?("E0") && !T.diabetes_code?(T::ICD10, code)
    end
    refute_nil taxonomy_edge_pov, "expected a POV with an E0* code outside the diabetes code set"
  end

  def test_duplicate_parity_id_raises_argument_error
    assert_invalid_population(<<~YAML)
      #{minimal_yaml_prefix}
      patients:
        - parity_id: RP001
          name: ZZROOKPARITY,ONE
          sex: F
          dob: 1975-07-01
          beneficiary: "01"
          community: ZZROOKPARITY ALPHA
          cohorts: []
          visits: [{ key: v1, date: 2025-03-01, service_category: A, clinic: "01" }]
          povs: []
          problems: []
          labs: []
          vitals: []
        - parity_id: RP001
          name: ZZROOKPARITY,TWO
          sex: M
          dob: 1980-01-01
          beneficiary: "01"
          community: ZZROOKPARITY ALPHA
          cohorts: []
          visits: [{ key: v2, date: 2025-04-01, service_category: A, clinic: "01" }]
          povs: []
          problems: []
          labs: []
          vitals: []
    YAML
  end

  def test_name_without_parity_prefix_raises_argument_error
    assert_invalid_population(<<~YAML)
      #{minimal_yaml_prefix}
      patients:
        - parity_id: RP002
          name: WRONG,ADA
          sex: F
          dob: 1975-07-01
          beneficiary: "01"
          community: ZZROOKPARITY ALPHA
          cohorts: []
          visits: [{ key: v1, date: 2025-03-01, service_category: A, clinic: "01" }]
          povs: []
          problems: []
          labs: []
          vitals: []
    YAML
  end

  def test_community_not_listed_raises_argument_error
    assert_invalid_population(<<~YAML)
      #{minimal_yaml_prefix}
      patients:
        - parity_id: RP003
          name: ZZROOKPARITY,ADA
          sex: F
          dob: 1975-07-01
          beneficiary: "01"
          community: ZZROOKPARITY UNKNOWN
          cohorts: []
          visits: [{ key: v1, date: 2025-03-01, service_category: A, clinic: "01" }]
          povs: []
          problems: []
          labs: []
          vitals: []
    YAML
  end

  def test_pov_referencing_missing_visit_raises_argument_error
    assert_invalid_population(<<~YAML)
      #{minimal_yaml_prefix}
      patients:
        - parity_id: RP004
          name: ZZROOKPARITY,ADA
          sex: F
          dob: 1975-07-01
          beneficiary: "01"
          community: ZZROOKPARITY ALPHA
          cohorts: []
          visits: [{ key: v1, date: 2025-03-01, service_category: A, clinic: "01" }]
          povs: [{ code: E11.9, visit: missing }]
          problems: []
          labs: []
          vitals: []
    YAML
  end

  def test_unknown_service_category_raises_argument_error
    assert_invalid_population(<<~YAML)
      #{minimal_yaml_prefix}
      patients:
        - parity_id: RP005
          name: ZZROOKPARITY,ADA
          sex: F
          dob: 1975-07-01
          beneficiary: "01"
          community: ZZROOKPARITY ALPHA
          cohorts: []
          visits: [{ key: v1, date: 2025-03-01, service_category: X, clinic: "01" }]
          povs: []
          problems: []
          labs: []
          vitals: []
    YAML
  end

  private

  def age_on(date, dob)
    years = date.year - dob.year
    years -= 1 if date < dob.next_year(years)
    years
  end

  def minimal_yaml_prefix
    <<~YAML
      period: { start: 2025-01-01, end: 2025-12-31 }
      communities:
        - { name: ZZROOKPARITY ALPHA, gpra_taxonomy: true }
    YAML
  end

  def assert_invalid_population(yaml)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "population.yml")
      File.write(path, yaml)
      error = assert_raises(ArgumentError) { POP.load(path) }
      refute_empty error.message
    end
  end
end
