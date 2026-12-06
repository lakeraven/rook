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
  ALLOWED_COHORT_TAGS = %w[
    baseline age-boundary taxonomy-edge mid-period-change visit-window-boundary beneficiary-fence
  ].freeze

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
    %w[age-boundary taxonomy-edge mid-period-change visit-window-boundary].each do |tag|
      assert_includes cohorts, tag, "expected a patient tagged #{tag}"
    end
    population.patients.each do |patient|
      Array(patient.cohorts).each do |tag|
        assert_includes ALLOWED_COHORT_TAGS, tag, "#{patient.parity_id} has disallowed cohort #{tag.inspect}"
      end
    end
    assert population.patients.any? { |p| Array(p.cohorts).include?("visit-window-boundary") },
      "expected a visit-window-boundary patient"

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

  def test_valid_population_fixture_loads
    Dir.mktmpdir do |dir|
      path = File.join(dir, "population.yml")
      File.write(path, YAML.dump(valid_population))
      population = POP.load(path)
      assert_equal 1, population.patients.size
      assert_equal "RP000", population.patients.first.parity_id
    end
  end

  def test_duplicate_parity_id_raises_argument_error
    one = valid_patient(parity_id: "RP001", name: "ZZROOKPARITY,ONE")
    two = valid_patient(
      parity_id: "RP001", name: "ZZROOKPARITY,TWO", sex: "M", dob: Date.new(1980, 1, 1),
      visits: [ valid_visit(key: "v2", date: Date.new(2025, 4, 1)) ]
    )
    data = valid_population
    data["patients"] = [ one, two ]
    assert_invalid_population(data, /repeat|duplicate/i)
  end

  def test_name_without_parity_prefix_raises_argument_error
    data = dup_population
    data["patients"][0]["name"] = "WRONG,ADA"
    data["patients"][0]["parity_id"] = "RP002"
    assert_invalid_population(data, /name/i)
  end

  def test_community_not_listed_raises_argument_error
    data = dup_population
    data["patients"][0]["parity_id"] = "RP003"
    data["patients"][0]["community"] = "ZZROOKPARITY UNKNOWN"
    assert_invalid_population(data, /community/i)
  end

  def test_pov_referencing_missing_visit_raises_argument_error
    data = dup_population
    data["patients"][0]["parity_id"] = "RP004"
    data["patients"][0]["povs"] = [ { "code" => "E11.9", "visit" => "missing" } ]
    assert_invalid_population(data, /visit/i)
  end

  def test_unknown_service_category_raises_argument_error
    data = dup_population
    data["patients"][0]["parity_id"] = "RP005"
    data["patients"][0]["visits"] = [ valid_visit(service_category: "X") ]
    assert_invalid_population(data, /service category/i)
  end

  def test_community_missing_gpra_taxonomy_raises_argument_error
    data = dup_population(parity_id: "RP101")
    data["communities"] = [ { "name" => "ZZROOKPARITY ALPHA" } ]
    assert_invalid_population(data, /gpra_taxonomy/i)
  end

  def test_community_gpra_taxonomy_non_boolean_raises_argument_error
    data = dup_population(parity_id: "RP102")
    data["communities"] = [ { "name" => "ZZROOKPARITY ALPHA", "gpra_taxonomy" => "yes" } ]
    assert_invalid_population(data, /gpra_taxonomy/i)
  end

  def test_community_gpra_taxonomy_null_raises_argument_error
    data = dup_population(parity_id: "RP103")
    data["communities"] = [ { "name" => "ZZROOKPARITY ALPHA", "gpra_taxonomy" => nil } ]
    assert_invalid_population(data, /gpra_taxonomy/i)
  end

  def test_beneficiary_integer_raises_argument_error
    data = dup_population(parity_id: "RP104")
    data["patients"][0]["beneficiary"] = 1
    assert_invalid_population(data, /beneficiary/i)
  end

  def test_beneficiary_single_digit_string_raises_argument_error
    data = dup_population(parity_id: "RP105")
    data["patients"][0]["beneficiary"] = "1"
    assert_invalid_population(data, /beneficiary/i)
  end

  def test_visit_without_clinic_raises_argument_error
    data = dup_population(parity_id: "RP106")
    visit = valid_visit
    visit.delete("clinic")
    data["patients"][0]["visits"] = [ visit ]
    assert_invalid_population(data, /clinic/i)
  end

  def test_visit_clinic_integer_raises_argument_error
    data = dup_population(parity_id: "RP107")
    data["patients"][0]["visits"] = [ valid_visit(clinic: 1) ]
    assert_invalid_population(data, /clinic/i)
  end

  def test_unknown_patient_key_raises_argument_error
    data = dup_population(parity_id: "RP108")
    data["patients"][0]["decesed"] = Date.new(2025, 6, 30)
    assert_invalid_population(data, /unknown key|decesed/i)
  end

  def test_unknown_lab_fact_key_raises_argument_error
    data = dup_population(parity_id: "RP109")
    lab = valid_lab
    lab.delete("value")
    lab["valu"] = 9.5
    data["patients"][0]["labs"] = [ lab ]
    assert_invalid_population(data, /unknown key|valu/i)
  end

  def test_misspelled_problems_collection_raises_argument_error
    data = dup_population(parity_id: "RP110")
    patient = data["patients"][0]
    patient["problms"] = patient.delete("problems")
    assert_invalid_population(data, /problms|unknown key/i)
  end

  def test_lab_value_string_raises_argument_error
    data = dup_population(parity_id: "RP111")
    data["patients"][0]["labs"] = [ valid_lab("value" => "<7") ]
    assert_invalid_population(data, /value/i)
  end

  def test_lab_without_unit_raises_argument_error
    data = dup_population(parity_id: "RP112")
    lab = valid_lab
    lab.delete("unit")
    data["patients"][0]["labs"] = [ lab ]
    assert_invalid_population(data, /unit/i)
  end

  def test_lab_resulted_without_utc_offset_raises_argument_error
    data = dup_population(parity_id: "RP113")
    data["patients"][0]["labs"] = [ valid_lab("resulted" => "2025-05-01T09:00:00") ]
    assert_invalid_population(data, /offset|resulted/i)
  end

  def test_parity_id_invalid_raises_argument_error
    data = dup_population(parity_id: "RP/1 x")
    assert_invalid_population(data, /parity id|parity_id/i)
  end

  def test_name_empty_given_raises_argument_error
    data = dup_population(parity_id: "RP114")
    data["patients"][0]["name"] = "ZZROOKPARITY,"
    assert_invalid_population(data, /given/i)
  end

  def test_pov_code_invalid_raises_argument_error
    data = dup_population(parity_id: "RP115")
    data["patients"][0]["povs"] = [ { "code" => " e11.9", "visit" => "v1" } ]
    assert_invalid_population(data, /code/i)
  end

  def test_unknown_cohort_tag_raises_argument_error
    data = dup_population(parity_id: "RP116")
    data["patients"][0]["cohorts"] = [ "not-a-real-cohort" ]
    assert_invalid_population(data, /cohort/i)
  end

  def test_duplicate_community_names_raises_argument_error
    data = dup_population(parity_id: "RP117")
    data["communities"] = [
      { "name" => "ZZROOKPARITY ALPHA", "gpra_taxonomy" => true },
      { "name" => "ZZROOKPARITY ALPHA", "gpra_taxonomy" => false }
    ]
    assert_invalid_population(data, /repeat|duplicate/i)
  end

  def test_period_start_after_end_raises_argument_error
    data = dup_population(parity_id: "RP118")
    data["period"] = { "start" => Date.new(2025, 12, 31), "end" => Date.new(2025, 1, 1) }
    assert_invalid_population(data, /period/i)
  end

  private

  def age_on(date, dob)
    years = date.year - dob.year
    years -= 1 if date < dob.next_year(years)
    years
  end

  def valid_population(parity_id: "RP000")
    {
      "period" => {
        "start" => Date.new(2025, 1, 1),
        "end" => Date.new(2025, 12, 31)
      },
      "communities" => [
        { "name" => "ZZROOKPARITY ALPHA", "gpra_taxonomy" => true }
      ],
      "patients" => [ valid_patient(parity_id: parity_id) ]
    }
  end

  def dup_population(parity_id: "RP000")
    Marshal.load(Marshal.dump(valid_population(parity_id: parity_id)))
  end

  def valid_patient(parity_id: "RP000", **overrides)
    patient = {
      "parity_id" => parity_id,
      "name" => "ZZROOKPARITY,ADA",
      "sex" => "F",
      "dob" => Date.new(1975, 7, 1),
      "beneficiary" => "01",
      "community" => "ZZROOKPARITY ALPHA",
      "cohorts" => [],
      "visits" => [ valid_visit ],
      "povs" => [],
      "problems" => [],
      "labs" => [ valid_lab ],
      "vitals" => []
    }
    overrides.each { |key, value| patient[key.to_s] = value }
    patient
  end

  def valid_visit(key: "v1", date: Date.new(2025, 3, 1), service_category: "A", clinic: "01")
    {
      "key" => key,
      "date" => date,
      "service_category" => service_category,
      "clinic" => clinic
    }
  end

  def valid_lab(**overrides)
    {
      "loinc" => "4548-4",
      "value" => 9.5,
      "unit" => "%",
      "resulted" => "2025-05-01T09:00:00Z"
    }.merge(overrides.transform_keys(&:to_s))
  end

  def assert_invalid_population(data, pattern)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "population.yml")
      File.write(path, YAML.dump(data))
      error = assert_raises(ArgumentError) { POP.load(path) }
      refute_empty error.message
      assert_match pattern, error.message
    end
  end
end
