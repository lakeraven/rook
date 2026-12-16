# frozen_string_literal: true

require "test_helper"
require "date"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/parity_population"

# Dental facts in the parity population (rook#150). Two optional patient
# keys, each a list (absent = empty list):
#
#   dentals: { code:, visit: }  code is the four-digit RPMS Dental/ADA code
#                               as the twin stores it ("0180")
#   exams:   { code:, visit: }  code is the PCC exam code ("30")
#
# visit names one of the patient's visit keys. Anything else raises
# ArgumentError naming the parity id. Synthetic patients only.
class ParityPopulationDentalTest < Minitest::Test
  POP = ParityHarness::ParityPopulation

  # -- shipped population --------------------------------------------------------

  def test_shipped_population_carries_the_four_dental_patients
    population = POP.load
    expected = {
      "RP022" => [ "ZZROOKPARITY,VESPER", "F", Date.new(2015, 6, 1), "ZZROOKPARITY ALPHA", %w[dental] ],
      "RP023" => [ "ZZROOKPARITY,WREN", "M", Date.new(1988, 7, 1), "ZZROOKPARITY BRAVO", %w[dental] ],
      "RP024" => [ "ZZROOKPARITY,XARA", "F", Date.new(2009, 6, 1), "ZZROOKPARITY ALPHA", %w[age-boundary dental] ],
      "RP025" => [ "ZZROOKPARITY,YARROW", "M", Date.new(2023, 9, 1), "ZZROOKPARITY BRAVO", %w[age-boundary dental] ]
    }
    expected.each do |parity_id, (name, sex, dob, community, cohorts)|
      patient = shipped(population, parity_id)
      assert_equal name, patient.name, parity_id
      assert_equal sex, patient.sex, parity_id
      assert_equal dob, patient.dob, parity_id
      assert_equal "01", patient.beneficiary, parity_id
      assert_equal community, patient.community, parity_id
      assert_equal cohorts, patient.cohorts, parity_id
      assert_nil patient.deceased, parity_id
    end
  end

  def test_shipped_dental_patients_have_one_clinic_28_ambulatory_visit_each
    population = POP.load
    { "RP022" => Date.new(2025, 5, 20), "RP023" => Date.new(2025, 4, 10),
      "RP024" => Date.new(2025, 8, 15), "RP025" => Date.new(2025, 3, 3) }.each do |parity_id, date|
      visits = shipped(population, parity_id).visits
      assert_equal [ { "key" => "v1", "date" => date, "service_category" => "A", "clinic" => "28" } ], visits,
        parity_id
    end
  end

  def test_shipped_rp022_carries_one_v_dental_0180_on_its_visit_and_no_exam
    patient = shipped(POP.load, "RP022")
    assert_equal [ { "code" => "0180", "visit" => "v1" } ], patient.dentals
    assert_equal [], patient.exams
  end

  def test_shipped_rp023_carries_one_v_exam_30_on_its_visit_and_no_dental
    patient = shipped(POP.load, "RP023")
    assert_equal [ { "code" => "30", "visit" => "v1" } ], patient.exams
    assert_equal [], patient.dentals
  end

  def test_shipped_rp024_and_rp025_carry_no_dental_fact
    population = POP.load
    %w[RP024 RP025].each do |parity_id|
      patient = shipped(population, parity_id)
      assert_equal [], patient.dentals, parity_id
      assert_equal [], patient.exams, parity_id
    end
  end

  # The twin's ADA and CPT files hold no sealant or fluoride code (rook#150):
  # only 0180 (DVADA range) is seeded as a V DENTAL code in this slice.
  def test_shipped_population_seeds_no_dental_code_the_twin_lacks
    codes = POP.load.patients.flat_map { |patient| patient.dentals.map { |row| row.fetch("code") } }
    assert_equal [ "0180" ], codes.uniq
  end

  def test_shipped_patients_without_dental_keys_answer_empty_lists
    population = POP.load
    patient = shipped(population, "RP001")
    assert_equal [], patient.dentals
    assert_equal [], patient.exams
  end

  def test_patient_members_include_dentals_and_exams
    members = POP::Patient.members
    assert_includes members, :dentals
    assert_includes members, :exams
  end

  def test_rp024_turns_16_inside_the_period_and_is_crs_age_15_at_period_start
    population = POP.load
    patient = shipped(population, "RP024")
    start = population.period.begin
    assert_equal 15, crs_age_on(start, patient.dob)
    birthday = Date.new(2025, 6, 1)
    assert population.period.cover?(birthday)
    assert_equal 16, crs_age_on(birthday, patient.dob)
  end

  # -- loading -------------------------------------------------------------------

  def test_dental_and_exam_rows_load_with_string_keys_and_are_frozen
    population = load_patient(dentals: [ { "code" => "0180", "visit" => "v1" } ],
      exams: [ { "code" => "30", "visit" => "v1" } ])
    patient = population.patients.first
    assert_equal [ { "code" => "0180", "visit" => "v1" } ], patient.dentals
    assert_equal [ { "code" => "30", "visit" => "v1" } ], patient.exams
    assert patient.dentals.frozen?
    assert patient.exams.frozen?
  end

  def test_symbol_keyed_dental_rows_load_with_string_keys
    data = dup_population
    data["patients"][0]["dentals"] = [ { code: "0180", visit: "v1" } ]
    assert_equal [ { "code" => "0180", "visit" => "v1" } ], POP.new(data).patients.first.dentals
  end

  def test_absent_dental_keys_are_empty_lists
    patient = load_patient.patients.first
    assert_equal [], patient.dentals
    assert_equal [], patient.exams
  end

  def test_content_hash_changes_when_a_dental_code_changes
    one = dup_population
    one["patients"][0]["dentals"] = [ { "code" => "0180", "visit" => "v1" } ]
    two = dup_population
    two["patients"][0]["dentals"] = [ { "code" => "0190", "visit" => "v1" } ]
    refute_equal POP.new(one).content_hash, POP.new(two).content_hash
  end

  def test_content_hash_changes_when_an_exam_row_is_added
    plain = dup_population
    with_exam = dup_population
    with_exam["patients"][0]["exams"] = [ { "code" => "30", "visit" => "v1" } ]
    refute_equal POP.new(plain).content_hash, POP.new(with_exam).content_hash
  end

  # -- refusals: dentals ---------------------------------------------------------

  def test_dentals_not_a_list_raises_naming_the_parity_id
    assert_refused("dentals", { "code" => "0180", "visit" => "v1" }, /RP000.*dentals|dentals.*RP000/)
  end

  def test_dental_row_not_a_record_raises_naming_the_parity_id
    assert_refused("dentals", [ "0180" ], /RP000/)
  end

  def test_dental_row_with_unknown_key_raises_naming_the_parity_id
    assert_refused("dentals", [ { "code" => "0180", "visit" => "v1", "surface" => "O" } ], /RP000.*surface/)
  end

  def test_dental_integer_code_raises_naming_the_parity_id
    assert_refused("dentals", [ { "code" => 180, "visit" => "v1" } ], /RP000.*180/)
  end

  def test_dental_three_digit_code_raises_naming_the_parity_id
    assert_refused("dentals", [ { "code" => "180", "visit" => "v1" } ], /RP000.*"180"/)
  end

  def test_dental_five_digit_code_raises_naming_the_parity_id
    assert_refused("dentals", [ { "code" => "01800", "visit" => "v1" } ], /RP000.*01800/)
  end

  def test_dental_cdt_d_code_raises_naming_the_parity_id
    assert_refused("dentals", [ { "code" => "D1351", "visit" => "v1" } ], /RP000.*D1351/)
  end

  def test_dental_code_with_trailing_newline_raises_naming_the_parity_id
    assert_refused("dentals", [ { "code" => "0180\n", "visit" => "v1" } ], /RP000/)
  end

  def test_dental_missing_code_raises_naming_the_parity_id
    assert_refused("dentals", [ { "visit" => "v1" } ], /RP000/)
  end

  def test_dental_unknown_visit_raises_naming_the_parity_id_and_visit
    assert_refused("dentals", [ { "code" => "0180", "visit" => "v9" } ], /RP000.*v9/)
  end

  def test_dental_missing_visit_raises_naming_the_parity_id
    assert_refused("dentals", [ { "code" => "0180" } ], /RP000/)
  end

  # -- refusals: exams -----------------------------------------------------------

  def test_exams_not_a_list_raises_naming_the_parity_id
    assert_refused("exams", "30", /RP000.*exams|exams.*RP000/)
  end

  def test_exam_row_with_unknown_key_raises_naming_the_parity_id
    assert_refused("exams", [ { "code" => "30", "visit" => "v1", "result" => "N" } ], /RP000.*result/)
  end

  def test_exam_integer_code_raises_naming_the_parity_id
    assert_refused("exams", [ { "code" => 30, "visit" => "v1" } ], /RP000.*30/)
  end

  def test_exam_code_with_letters_raises_naming_the_parity_id
    assert_refused("exams", [ { "code" => "3A", "visit" => "v1" } ], /RP000.*3A/)
  end

  def test_exam_empty_code_raises_naming_the_parity_id
    assert_refused("exams", [ { "code" => "", "visit" => "v1" } ], /RP000/)
  end

  def test_exam_unknown_visit_raises_naming_the_parity_id_and_visit
    assert_refused("exams", [ { "code" => "30", "visit" => "v2" } ], /RP000.*v2/)
  end

  private

  def shipped(population, parity_id)
    population.patients.find { |patient| patient.parity_id == parity_id } ||
      flunk("shipped population lacks #{parity_id}")
  end

  def crs_age_on(date, dob) = ((date - dob).to_i * 4) / 1461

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
    "dentals" => [ { "code" => "0180", "visit" => "v1" } ],
    "exams" => [ { "code" => "30", "visit" => "v1" } ]
  }.freeze

  # The same patient with a valid row loads, so the refusal is about the row
  # and not about the key itself.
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
          "name" => "ZZROOKPARITY,ADA",
          "sex" => "F",
          "dob" => Date.new(2015, 6, 1),
          "beneficiary" => "01",
          "community" => "ZZROOKPARITY ALPHA",
          "cohorts" => [ "dental" ],
          "visits" => [ { "key" => "v1", "date" => Date.new(2025, 5, 20), "service_category" => "A", "clinic" => "28" } ],
          "povs" => [],
          "problems" => [],
          "labs" => [],
          "vitals" => []
        }
      ]
    }
  end
end
