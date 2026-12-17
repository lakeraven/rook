# frozen_string_literal: true

require "test_helper"
require "date"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/parity_population"

# Influenza facts in the parity population (rook#257). Three optional list
# keys (absent = empty list):
#
#   immunizations:     { cvx:, visit: }
#   contraindications: { cvx:, reason:, date: }
#   refusals:          { cvx:, reason:, date: }
#
# cvx matches /\A[1-9]\d{0,2}\z/. reason on contraindications is the BI
# TABLE CONTRA REASON name; on refusals one of R N F P U S. date is a Date
# not before dob. visit names one of the patient's visits. cohort influenza.
class ParityPopulationInfluenzaTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  CVX = /\A[1-9]\d{0,2}\z/
  REFUSAL_CODES = %w[R N F P U S].freeze

  SHIPPED_EXPECTED = {
    "RP026" => {
      name: "ZZROOKPARITY,ZEST", sex: "F", dob: Date.new(2019, 4, 1), community: "ZZROOKPARITY ALPHA",
      cohorts: %w[influenza], visit_date: Date.new(2025, 10, 15),
      immunizations: [ { "cvx" => "150", "visit" => "v1" } ],
      contraindications: [], refusals: []
    },
    "RP027" => {
      name: "ZZROOKPARITY,ASH", sex: "M", dob: Date.new(1984, 3, 1), community: "ZZROOKPARITY BRAVO",
      cohorts: %w[influenza], visit_date: Date.new(2025, 2, 10),
      contraindications: [ { "cvx" => "150", "reason" => "Anaphylaxis", "date" => Date.new(2019, 3, 1) } ],
      immunizations: [], refusals: []
    },
    "RP028" => {
      name: "ZZROOKPARITY,BIRCH", sex: "F", dob: Date.new(1979, 5, 1), community: "ZZROOKPARITY ALPHA",
      cohorts: %w[influenza], visit_date: Date.new(2025, 6, 12),
      refusals: [ { "cvx" => "150", "reason" => "N", "date" => Date.new(2025, 10, 1) } ],
      immunizations: [], contraindications: []
    },
    "RP029" => {
      name: "ZZROOKPARITY,CEDAR", sex: "M", dob: Date.new(1990, 8, 1), community: "ZZROOKPARITY BRAVO",
      cohorts: %w[influenza], visit_date: Date.new(2025, 7, 1),
      refusals: [ { "cvx" => "150", "reason" => "R", "date" => Date.new(2025, 10, 1) } ],
      immunizations: [], contraindications: []
    },
    "RP030" => {
      name: "ZZROOKPARITY,DUNE", sex: "F", dob: Date.new(2014, 9, 1), community: "ZZROOKPARITY ALPHA",
      cohorts: %w[influenza],
      visits: [
        { "key" => "v1", "date" => Date.new(2024, 11, 1), "service_category" => "A", "clinic" => "28" },
        { "key" => "v2", "date" => Date.new(2025, 4, 2), "service_category" => "A", "clinic" => "28" }
      ],
      immunizations: [ { "cvx" => "150", "visit" => "v1" } ],
      contraindications: [], refusals: []
    },
    "RP031" => {
      name: "ZZROOKPARITY,FROST", sex: "M", dob: Date.new(1960, 1, 1), community: "ZZROOKPARITY BRAVO",
      cohorts: %w[influenza], visit_date: Date.new(2025, 11, 3),
      immunizations: [ { "cvx" => "141", "visit" => "v1" } ],
      contraindications: [], refusals: []
    }
  }.freeze

  def test_shipped_population_carries_the_six_influenza_patients
    population = POP.load
    SHIPPED_EXPECTED.each do |parity_id, expected|
      patient = shipped(population, parity_id)
      assert_equal expected.fetch(:name), patient.name, parity_id
      assert_equal expected.fetch(:sex), patient.sex, parity_id
      assert_equal expected.fetch(:dob), patient.dob, parity_id
      assert_equal "01", patient.beneficiary, parity_id
      assert_equal expected.fetch(:community), patient.community, parity_id
      assert_equal expected.fetch(:cohorts), patient.cohorts, parity_id
      assert_equal [], patient.povs, parity_id
      assert_equal [], patient.problems, parity_id
      assert_equal [], patient.labs, parity_id
      assert_equal [], patient.vitals, parity_id
      assert_nil patient.deceased, parity_id
    end
  end

  def test_shipped_influenza_patients_carry_clinic_28_visits_and_facts
    population = POP.load
    SHIPPED_EXPECTED.each do |parity_id, expected|
      patient = shipped(population, parity_id)
      if expected.key?(:visits)
        assert_equal expected.fetch(:visits), patient.visits, parity_id
      else
        visits = patient.visits
        assert_equal 1, visits.size, parity_id
        assert_equal "v1", visits.first.fetch("key")
        assert_equal expected.fetch(:visit_date), visits.first.fetch("date")
        assert_equal "A", visits.first.fetch("service_category")
        assert_equal "28", visits.first.fetch("clinic")
      end
      assert_equal expected.fetch(:immunizations), patient.immunizations, parity_id
      assert_equal expected.fetch(:contraindications), patient.contraindications, parity_id
      assert_equal expected.fetch(:refusals), patient.refusals, parity_id
    end
  end

  def test_only_influenza_cohort_patients_carry_influenza_facts
    population = POP.load
    with_facts = population.patients.select { |patient|
      patient.immunizations.any? || patient.contraindications.any? || patient.refusals.any?
    }.map(&:parity_id).sort
    assert_equal SHIPPED_EXPECTED.keys.sort, with_facts
  end

  def test_influenza_is_an_allowed_cohort_value
    patient = load_patient(cohorts: [ "influenza" ])
    assert_equal [ "influenza" ], patient.patients.first.cohorts
  end

  def test_patient_members_include_influenza_fact_arrays
    members = POP::Patient.members
    assert_includes members, :immunizations
    assert_includes members, :contraindications
    assert_includes members, :refusals
  end

  def test_influenza_rows_load_with_string_keys_and_are_frozen
    population = load_patient(
      immunizations: [ { "cvx" => "150", "visit" => "v1" } ],
      contraindications: [ { "cvx" => "141", "reason" => "Anaphylaxis", "date" => Date.new(2020, 1, 1) } ],
      refusals: [ { "cvx" => "150", "reason" => "N", "date" => Date.new(2025, 6, 1) } ]
    )
    patient = population.patients.first
    assert_equal [ { "cvx" => "150", "visit" => "v1" } ], patient.immunizations
    assert_equal [ { "cvx" => "141", "reason" => "Anaphylaxis", "date" => Date.new(2020, 1, 1) } ],
      patient.contraindications
    assert_equal [ { "cvx" => "150", "reason" => "N", "date" => Date.new(2025, 6, 1) } ], patient.refusals
    assert patient.immunizations.frozen?
    assert patient.contraindications.frozen?
    assert patient.refusals.frozen?
  end

  def test_absent_influenza_keys_are_empty_lists
    patient = load_patient.patients.first
    assert_equal [], patient.immunizations
    assert_equal [], patient.contraindications
    assert_equal [], patient.refusals
  end

  def test_content_hash_changes_when_an_immunization_row_is_added
    plain = dup_population
    with_imm = dup_population
    with_imm["patients"][0]["immunizations"] = [ { "cvx" => "150", "visit" => "v1" } ]
    refute_equal POP.new(plain).content_hash, POP.new(with_imm).content_hash
  end

  # -- refusals: immunizations ---------------------------------------------------

  def test_immunizations_not_a_list_raises_naming_the_parity_id
    assert_refused("immunizations", { "cvx" => "150", "visit" => "v1" }, /RP000/)
  end

  def test_immunization_row_with_unknown_key_raises_naming_the_parity_id
    assert_refused("immunizations", [ { "cvx" => "150", "visit" => "v1", "lot" => "X" } ], /RP000.*lot/)
  end

  def test_immunization_cvx_with_leading_zero_raises_naming_the_parity_id
    assert_refused("immunizations", [ { "cvx" => "015", "visit" => "v1" } ], /RP000.*015/)
  end

  def test_immunization_integer_cvx_raises_naming_the_parity_id
    assert_refused("immunizations", [ { "cvx" => 150, "visit" => "v1" } ], /RP000/)
  end

  def test_immunization_unknown_visit_raises_naming_the_parity_id_and_visit
    assert_refused("immunizations", [ { "cvx" => "150", "visit" => "v9" } ], /RP000.*v9/)
  end

  # -- refusals: contraindications -----------------------------------------------

  def test_contraindication_date_before_dob_raises_naming_the_parity_id
    assert_refused("contraindications",
      [ { "cvx" => "150", "reason" => "Anaphylaxis", "date" => Date.new(2014, 8, 31) } ],
      /RP000.*date|before.*dob/i)
  end

  def test_contraindication_empty_reason_raises_naming_the_parity_id
    assert_refused("contraindications", [ { "cvx" => "150", "reason" => "", "date" => Date.new(2020, 1, 1) } ],
      /RP000/)
  end

  # -- refusals: refusals --------------------------------------------------------

  def test_refusal_reason_outside_pcc_codes_raises_naming_the_parity_id
    assert_refused("refusals", [ { "cvx" => "150", "reason" => "X", "date" => Date.new(2025, 10, 1) } ],
      /RP000.*X|reason/i)
  end

  def test_refusal_date_before_dob_raises_naming_the_parity_id
    assert_refused("refusals", [ { "cvx" => "150", "reason" => "N", "date" => Date.new(2014, 8, 31) } ],
      /RP000.*date|before.*dob/i)
  end

  REFUSAL_CODES.each do |code|
    define_method("test_refusal_reason_#{code}_loads") do
      patient = load_patient(refusals: [ { "cvx" => "150", "reason" => code, "date" => Date.new(2025, 10, 1) } ])
        .patients.first
      assert_equal code, patient.refusals.first.fetch("reason")
    end
  end

  private

  def shipped(population, parity_id)
    population.patients.find { |patient| patient.parity_id == parity_id } ||
      flunk("shipped population lacks #{parity_id}")
  end

  def load_patient(**facts)
    data = dup_population
    facts.each { |key, rows| data["patients"][0][key.to_s] = rows }
    Dir.mktmpdir do |dir|
      path = File.join(dir, "population.yml")
      File.write(path, YAML.dump(data))
      return POP.load(path)
    end
  end

  VALID_ROWS = {
    "immunizations" => [ { "cvx" => "150", "visit" => "v1" } ],
    "contraindications" => [ { "cvx" => "150", "reason" => "Anaphylaxis", "date" => Date.new(2020, 1, 1) } ],
    "refusals" => [ { "cvx" => "150", "reason" => "N", "date" => Date.new(2025, 10, 1) } ]
  }.freeze

  def assert_refused(key, value, pattern)
    control = dup_population
    control["patients"][0][key] = Marshal.load(Marshal.dump(VALID_ROWS.fetch(key)))
    POP.new(control)

    data = dup_population
    data["patients"][0][key] = value
    error = assert_raises(ArgumentError) { POP.new(data) }
    assert_match pattern, error.message
  end

  def dup_population
    {
      "period" => { "start" => Date.new(2025, 1, 1), "end" => Date.new(2025, 12, 31) },
      "communities" => [ { "name" => "ZZROOKPARITY ALPHA", "gpra_taxonomy" => true } ],
      "patients" => [
        {
          "parity_id" => "RP000",
          "name" => "ZZROOKPARITY,IZA",
          "sex" => "F",
          "dob" => Date.new(2015, 9, 1),
          "beneficiary" => "01",
          "community" => "ZZROOKPARITY ALPHA",
          "cohorts" => [ "influenza" ],
          "visits" => [ { "key" => "v1", "date" => Date.new(2025, 10, 15), "service_category" => "A", "clinic" => "28" } ],
          "povs" => [],
          "problems" => [],
          "labs" => [],
          "vitals" => []
        }
      ]
    }
  end
end
