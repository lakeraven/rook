# frozen_string_literal: true

require "test_helper"
require "rook/crs/population"
require "rook/reporting_period"
require "date"

# rook#141: every date a PatientRecord reads is a FHIR date or dateTime with
# at least a full day -- YYYY-MM-DD, optionally followed by
# Thh:mm:ss[.fff](Z|+hh:mm|-hh:mm). Anything else raises ArgumentError naming
# the patient, so a loose parse can never turn garbage into a date.
# Synthetic patients only.
class Rook::Crs::PatientRecordStrictDatesTest < Minitest::Test
  T = Rook::Crs::Terminology

  PERIOD = Rook::ReportingPeriod.wrap(Date.new(2025, 1, 1)..Date.new(2025, 12, 31))
  DAY = Date.new(2025, 6, 1)
  SAME_DAY = [
    "2025-06-01", "2025-06-01T10:00:00Z", "2025-06-01T23:30:00-08:00", "2025-06-01T00:15:00+09:00",
    "2025-06-01T10:00:00.123Z", "2025-06-01T10:00:00.5-07:00"
  ].freeze
  GARBAGE = [
    "June", "unknown 12", "2025/06/01", "20250601", "2025", "2025-06", "not-a-date",
    "2025-06-01T10:00:00", "2025-06-01T10:00Z", "2025-06-01 10:00:00Z", "2025-6-1", "06/01/2025",
    "2025-02-30", " 2025-06-01", "2025-06-01 ", "2025-06-01\n", "1 June 2025"
  ].freeze

  def test_birth_date_parses_a_full_fhir_date
    assert_equal Date.new(1980, 5, 5), record("birthDate" => "1980-05-05").birth_date
    SAME_DAY.each do |value|
      assert_equal DAY, record("birthDate" => value).birth_date, value
    end
  end

  def test_a_garbage_birth_date_raises_naming_the_patient
    GARBAGE.each do |value|
      assert_names_patient(value) { record("birthDate" => value).birth_date }
      assert_names_patient(value) { record("birthDate" => value).age_on(PERIOD.end_date) }
      assert_names_patient(value) { record("birthDate" => value).crs_age_on(PERIOD.start_date) }
    end
  end

  def test_a_birth_date_that_is_not_a_string_raises_naming_the_patient
    [ 19_800_505, Date.new(1980, 5, 5), [ "1980-05-05" ] ].each do |value|
      assert_names_patient(value) { record("birthDate" => value).birth_date }
    end
  end

  def test_alive_on_parses_a_full_fhir_date_or_date_time
    SAME_DAY.each do |value|
      deceased = record("deceasedDateTime" => value)

      assert deceased.alive_on?(DAY - 1), value
      refute deceased.alive_on?(DAY), value
    end
    assert record.alive_on?(DAY)
    refute record("deceasedBoolean" => true).alive_on?(DAY)
  end

  def test_a_garbage_deceased_date_raises_naming_the_patient
    GARBAGE.each do |value|
      assert_names_patient(value) { record("deceasedDateTime" => value).alive_on?(DAY) }
    end
  end

  def test_an_encounter_start_parses_a_full_fhir_date_or_date_time
    SAME_DAY.each do |value|
      visited = record
      visited.add_encounter(encounter(value))

      assert_equal [ DAY ], visited.qualifying_visit_dates, value
      assert_equal 1, visited.visits_during(PERIOD), value
    end
  end

  def test_a_garbage_encounter_start_raises_naming_the_patient
    GARBAGE.each do |value|
      visited = record
      visited.add_encounter(encounter(value))

      assert_names_patient(value) { visited.qualifying_visit_dates }
      assert_names_patient(value) { visited.user_population?(PERIOD) }
    end
  end

  def test_an_absent_encounter_start_is_still_undated
    undated = record
    undated.add_encounter(encounter(nil))
    undated.add_encounter(encounter("2025-06-01"))

    assert_equal [ DAY ], undated.qualifying_visit_dates
  end

  def test_a_lab_date_parses_a_full_fhir_date_or_date_time
    %w[effectiveDateTime issued].each do |field|
      SAME_DAY.each do |value|
        tested = record
        tested.add_observation(a1c(field => value))

        assert_equal DAY, tested.latest_a1c(PERIOD).date, "#{field} #{value}"
      end
    end
  end

  def test_a_garbage_lab_date_raises_naming_the_patient
    %w[effectiveDateTime issued].each do |field|
      GARBAGE.each do |value|
        tested = record
        tested.add_observation(a1c(field => value))

        assert_names_patient("#{field} #{value}") { tested.latest_a1c(PERIOD) }
        assert_names_patient("#{field} #{value}") { tested.a1c_documented?(PERIOD) }
      end
    end
  end

  def test_a_condition_date_parses_a_full_fhir_date_or_date_time
    SAME_DAY.each do |value|
      diagnosed = record
      diagnosed.add_condition(diabetes_pov("recordedDate" => value))

      assert_equal DAY, diagnosed.first_diabetes_evidence_date, value
      assert_equal [ DAY ], diagnosed.diabetes_pov_visit_dates, value
    end
  end

  def test_a_garbage_condition_date_raises_naming_the_patient
    GARBAGE.each do |value|
      diagnosed = record
      diagnosed.add_condition(diabetes_pov("recordedDate" => value))

      assert_names_patient(value) { diagnosed.first_diabetes_evidence_date }

      listed = record
      listed.add_condition(diabetes_pov("onsetDateTime" => value, "category" => category("problem-list-item")))

      assert_names_patient(value) { listed.first_diabetes_evidence_date }
    end
  end

  def test_a_procedure_date_parses_a_full_fhir_date_or_date_time
    SAME_DAY.each do |value|
      screened = record
      screened.add_procedure(screening("performedDateTime" => value))

      assert screened.depression_screened?(PERIOD), value
    end
  end

  def test_a_garbage_procedure_date_raises_naming_the_patient
    GARBAGE.each do |value|
      screened = record
      screened.add_procedure(screening("performedDateTime" => value))

      assert_names_patient(value) { screened.depression_screened?(PERIOD) }
    end
  end

  def test_the_error_names_the_patient_whose_date_it_is
    error = assert_raises(ArgumentError) { record("id" => "pt-042", "birthDate" => "June").birth_date }

    assert_includes error.message, "pt-042"
    refute_includes error.message, "pt-001"
  end

  private

  def record(overrides = {})
    Rook::Crs::PatientRecord.new({
      "resourceType" => "Patient", "id" => "pt-001", "gender" => "female", "birthDate" => "1980-05-05",
      "extension" => [
        { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
        { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
      ]
    }.merge(overrides))
  end

  def assert_names_patient(value, &block)
    error = assert_raises(ArgumentError, value.inspect, &block)

    assert_includes error.message, "pt-001", value.inspect
  end

  def encounter(start)
    resource = {
      "resourceType" => "Encounter", "id" => "enc-1", "status" => "finished",
      "class" => { "code" => "AMB" }, "subject" => { "reference" => "Patient/pt-001" }
    }
    resource["period"] = { "start" => start } unless start.nil?
    resource
  end

  def a1c(overrides)
    {
      "resourceType" => "Observation", "id" => "lab-1", "status" => "final",
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => "4548-4" } ] },
      "subject" => { "reference" => "Patient/pt-001" },
      "valueQuantity" => { "value" => 7.1, "unit" => "%" }
    }.merge(overrides)
  end

  def category(code)
    [ { "coding" => [ { "system" => "http://terminology.hl7.org/CodeSystem/condition-category", "code" => code } ] } ]
  end

  def diabetes_pov(overrides)
    {
      "resourceType" => "Condition", "id" => "cond-1", "category" => category("encounter-diagnosis"),
      "code" => { "coding" => [ { "system" => T::ICD10, "code" => "E11.9" } ] },
      "subject" => { "reference" => "Patient/pt-001" }
    }.merge(overrides)
  end

  def screening(overrides)
    {
      "resourceType" => "Procedure", "id" => "proc-1", "status" => "completed",
      "code" => { "coding" => [ { "code" => "G0444" } ] },
      "subject" => { "reference" => "Patient/pt-001" }
    }.merge(overrides)
  end
end
