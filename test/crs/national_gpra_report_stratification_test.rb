# frozen_string_literal: true

require "test_helper"
require "date"

begin
  require "rook/stratification"
rescue LoadError
  nil
end

# rook#133: the National GPRA report stratifies every measure by AI/AN race
# (alone / in combination / not AI/AN / unknown) and tribal affiliation.
# Beneficiary class still alone decides the GPRA denominator: stratification
# never changes who is counted.
class NationalGpraReportStratificationTest < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  POOR = "Poor Glycemic Control"

  RACE_URL = "http://hl7.org/fhir/us/core/StructureDefinition/us-core-race"
  TRIBAL_URL = "http://hl7.org/fhir/us/core/StructureDefinition/us-core-tribal-affiliation"
  OMB = "urn:oid:2.16.840.1.113883.6.238"
  TRIBAL_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-TribalEntityUS"
  COND_CAT = "http://terminology.hl7.org/CodeSystem/condition-category"
  ACT = "http://terminology.hl7.org/CodeSystem/v3-ActCode"

  # The issue's four synthetic patients. p1 is AI/AN by race but beneficiary
  # class 04, so the GPRA User Population (class 01 only) leaves p1 out.
  PATIENTS = [
    { id: "strat-p1", races: %w[1002-5], tribe: "TE-DEMO-A", beneficiary: "04", a1c: 10.2 },
    { id: "strat-p2", races: %w[1002-5 2106-3], tribe: "TE-DEMO-B", beneficiary: "01", a1c: 9.6 },
    { id: "strat-p3", races: %w[2106-3], tribe: nil, beneficiary: "01", a1c: 7.1 },
    { id: "strat-p4", races: [], tribe: nil, beneficiary: "01", a1c: nil }
  ].freeze

  def setup
    @resources = PATIENTS.flat_map { |spec| diabetic_resources(**spec) }
    @report = Rook::Crs::NationalGpraReport.new(resources: @resources, period: PERIOD)
  end

  def test_fixture_puts_class_01_patients_in_the_diabetes_denominator
    # Guards the fixture itself (passes before the feature exists).
    assert @report.in_denominator?("strat-p2", POOR)
    assert @report.in_denominator?("strat-p3", POOR)
    assert @report.in_denominator?("strat-p4", POOR)
    refute @report.in_denominator?("strat-p1", POOR)
  end

  def test_patient_record_exposes_the_fhir_patient
    patient_hash = @resources.find { |r| r["resourceType"] == "Patient" && r["id"] == "strat-p2" }
    record = @report.patient_records.find { |r| r.id == "strat-p2" }

    assert_equal patient_hash, record.fhir_patient
  end

  def test_every_result_carries_race_and_tribal_stratifiers
    @report.results.each do |result|
      codes = result.stratifier_codes

      assert_includes codes, "race-aian", result.measure.id
      assert_includes codes, "tribal-affiliation", result.measure.id
      refute_includes codes, "site", "one site per run: no site stratifier on #{result.measure.id}"
    end
  end

  def test_strata_sum_to_group_totals
    @report.results.each do |result|
      result.stratifier_codes.each do |code|
        strata = result.stratifier(code)
        label = "#{result.measure.id} #{code}"

        if %w[race-aian site].include?(code)
          assert_equal result.denominator, strata.values.sum { |c| c[:denominator] }, "#{label} denominators"
          assert_equal result.numerator, strata.values.sum { |c| c[:numerator] }, "#{label} numerators"
        elsif code == "tribal-affiliation"
          strata.each do |key, counts|
            assert_operator counts[:denominator], :<=, result.denominator, "#{label} #{key} denominator"
            assert_operator counts[:numerator], :<=, result.numerator, "#{label} #{key} numerator"
          end
          assert_operator strata.values.sum { |c| c[:denominator] }, :>=, result.denominator,
            "#{label} strata cover every denominator patient"
        end
      end
    end
  end

  def test_diabetes_race_strata_keep_aian_in_combination_separate
    race = poor_result.stratifier("race-aian")

    assert_equal({ denominator: 1, numerator: 1 }, race.fetch("aian-in-combination"))
    assert_equal({ denominator: 1, numerator: 0 }, race.fetch("not-aian"))
    assert_equal({ denominator: 1, numerator: 0 }, race.fetch("unknown"))
    assert_equal 0, race.fetch("aian-alone", { denominator: 0 })[:denominator]
    refute race.key?("other")
    refute race.key?("multiracial")
    assert_empty race.keys - Rook::Stratification::RACE_AIAN_STRATA
  end

  def test_diabetes_tribal_strata
    tribal = poor_result.stratifier("tribal-affiliation")

    assert_equal({ denominator: 1, numerator: 1 }, tribal.fetch("TE-DEMO-B"))
    assert_equal({ denominator: 2, numerator: 0 }, tribal.fetch("not-recorded"))
    assert_equal 0, tribal.fetch("TE-DEMO-A", { denominator: 0 })[:denominator]
  end

  def test_stratification_does_not_change_the_gpra_denominator
    measure = Rook::Crs::Measures::PoorGlycemicControl.new
    records = @report.patient_records
    plain = measure.evaluate(records, PERIOD)
    stratified = measure.evaluate(records, PERIOD, stratifiers: [
      Rook::Stratification.race_aian_stratifier,
      Rook::Stratification.tribal_affiliation_stratifier
    ])

    assert_equal 3, plain.denominator
    assert_equal plain.denominator, stratified.denominator
    assert_equal plain.numerator, stratified.numerator
    assert_equal plain.denominator, poor_result.denominator
    assert_equal plain.numerator, poor_result.numerator
    assert_equal [], plain.stratifier_codes
  end

  def test_class_04_patient_is_aian_by_race_but_not_in_the_denominator
    p1 = @report.patient_records.find { |r| r.id == "strat-p1" }

    assert_equal "04", p1.beneficiary_class
    assert_equal "aian-alone", Rook::Stratification.race_aian_stratum(p1.fhir_patient)
    refute @report.in_denominator?("strat-p1", POOR)
    assert_equal 0, poor_result.stratifier("race-aian").fetch("aian-alone", { denominator: 0 })[:denominator]
  end

  private

  def poor_result
    @report.results.find { |r| r.measure.is_a?(Rook::Crs::Measures::PoorGlycemicControl) } ||
      flunk("no Poor Glycemic Control result")
  end

  def diabetic_resources(id:, races:, tribe:, beneficiary:, a1c:)
    extensions = [
      { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary },
      { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
    ]
    unless races.empty?
      coded = races.map { |code| { "url" => "ombCategory", "valueCoding" => { "system" => OMB, "code" => code } } }
      extensions << { "url" => RACE_URL, "extension" => coded }
    end
    if tribe
      extensions << { "url" => TRIBAL_URL, "extension" => [
        { "url" => "tribalAffiliation",
          "valueCodeableConcept" => { "coding" => [ { "system" => TRIBAL_SYSTEM, "code" => tribe } ] } }
      ] }
    end

    patient = { "resourceType" => "Patient", "id" => id, "gender" => "female",
                "birthDate" => "1970-03-15", "extension" => extensions }
    encounters = [ Date.new(2025, 3, 3), Date.new(2025, 8, 4) ].each_with_index.map do |date, index|
      { "resourceType" => "Encounter", "id" => "enc-#{id}-#{index + 1}", "status" => "finished",
        "class" => { "system" => ACT, "code" => "AMB" },
        "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => "01" } ] } ],
        "subject" => { "reference" => "Patient/#{id}" },
        "period" => { "start" => date.iso8601 } }
    end
    problem = { "resourceType" => "Condition", "id" => "pl-#{id}",
                "clinicalStatus" => { "coding" => [ { "code" => "active" } ] },
                "category" => [ { "coding" => [ { "system" => COND_CAT, "code" => "problem-list-item" } ] } ],
                "code" => { "coding" => [ { "system" => T::ICD10, "code" => "E11.9" } ] },
                "subject" => { "reference" => "Patient/#{id}" },
                "onsetDateTime" => "2018-05-01" }
    resources = [ patient, *encounters, problem ]
    if a1c
      resources << { "resourceType" => "Observation", "id" => "a1c-#{id}", "status" => "final",
                     "code" => { "coding" => [ { "system" => T::LOINC, "code" => "4548-4" } ] },
                     "subject" => { "reference" => "Patient/#{id}" },
                     "effectiveDateTime" => "2025-08-04",
                     "valueQuantity" => { "value" => a1c, "unit" => "%" } }
    end
    resources
  end
end
