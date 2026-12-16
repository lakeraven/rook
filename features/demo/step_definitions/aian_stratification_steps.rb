# frozen_string_literal: true

require "date"
require "rook/crs"

begin
  require "rook/stratification"
rescue LoadError
  nil
end

# rook#133: AI/AN stratification in measure results. Synthetic patients only;
# tribal codes TE-DEMO-A / TE-DEMO-B and sites site-1 / site-2 are made up.
module AianStratificationSteps
  RACE_URL = "http://hl7.org/fhir/us/core/StructureDefinition/us-core-race"
  TRIBAL_URL = "http://hl7.org/fhir/us/core/StructureDefinition/us-core-tribal-affiliation"
  OMB = "urn:oid:2.16.840.1.113883.6.238"
  TRIBAL_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-TribalEntityUS"
  COND_CAT = "http://terminology.hl7.org/CodeSystem/condition-category"
  ACT = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  STRATIFIER_CODES = %w[race-aian tribal-affiliation site].freeze

  # One row of the Background table: the FHIR Patient plus its site label.
  StratifiedPatient = Struct.new(:id, :fhir_patient, :site, keyword_init: true)

  # A tiny measure: every patient is in the denominator; p2 meets the numerator.
  class EveryoneMeasure < Rook::MeasureDefinition
    def id = "demo-aian-stratification"
    def title = "AI/AN stratification demo measure"
    def interpretation = "Higher is better."
    def in_denominator?(_patient, _period) = true
    def in_numerator?(patient, _period) = patient.id == "p2"
    def care_gap?(_patient, _period) = false
    def gap_reason(_patient, _period) = "none"
  end

  def strat_assert(condition, message)
    raise "BDD assertion failed: #{message}" unless condition
  end

  def fhir_patient_for(row, beneficiary: "01")
    races = row.fetch("races").split(",").map(&:strip).reject(&:empty?)
    tribe = row.fetch("tribal affiliation").strip
    extensions = [
      { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary },
      { "url" => Rook::Crs::Terminology::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
    ]
    unless races.empty?
      coded = races.map { |code| { "url" => "ombCategory", "valueCoding" => { "system" => OMB, "code" => code } } }
      extensions << { "url" => RACE_URL, "extension" => coded }
    end
    unless tribe.empty?
      concept = { "coding" => [ { "system" => TRIBAL_SYSTEM, "code" => tribe } ] }
      extensions << { "url" => TRIBAL_URL,
                      "extension" => [ { "url" => "tribalAffiliation", "valueCodeableConcept" => concept } ] }
    end
    { "resourceType" => "Patient", "id" => row.fetch("patient"), "gender" => "female",
      "birthDate" => "1970-03-15", "extension" => extensions }
  end

  def standard_stratifiers
    sites = @strat_rows.to_h { |row| [ row.fetch("patient"), row.fetch("site") ] }
    [
      Rook::Stratification.race_aian_stratifier,
      Rook::Stratification.tribal_affiliation_stratifier,
      Rook::Stratification.site_stratifier { |patient| sites.fetch(patient.id) }
    ]
  end

  def stratifier_counts(code)
    strat_assert(@strat_result, "build the MeasureReport first")
    strata = @strat_result.stratifier(code)
    strat_assert(strata, "MeasureReport has no #{code.inspect} stratifier (has #{@strat_result.stratifier_codes.inspect})")
    strata
  end

  def assert_strata(code, expected_text)
    expected = expected_text.scan(/"([^"]+)" (\d+)/).to_h { |key, count| [ key, Integer(count) ] }
    strata = stratifier_counts(code)
    expected.each do |key, count|
      actual = strata.fetch(key, { denominator: 0 })[:denominator]
      strat_assert(actual == count, "#{code} stratum #{key.inspect}: expected #{count}, got #{actual}")
    end
    extra = strata.reject { |key, counts| expected.key?(key) || counts[:denominator].zero? }
    strat_assert(extra.empty?, "#{code} has unexpected non-empty strata #{extra.keys.inspect}")
  end

  # Diabetic GPRA facts for one table row: two 2025 ambulatory visits and a
  # diabetes problem-list entry with onset before the period.
  def diabetic_resources(row, beneficiary)
    id = row.fetch("patient")
    encounters = [ "2025-03-03", "2025-08-04" ].each_with_index.map do |date, index|
      { "resourceType" => "Encounter", "id" => "enc-#{id}-#{index + 1}", "status" => "finished",
        "class" => { "system" => ACT, "code" => "AMB" },
        "type" => [ { "coding" => [ { "system" => Rook::Crs::Terminology::CLINIC_CODE_SYSTEM, "code" => "01" } ] } ],
        "subject" => { "reference" => "Patient/#{id}" }, "period" => { "start" => date } }
    end
    problem = { "resourceType" => "Condition", "id" => "pl-#{id}",
                "clinicalStatus" => { "coding" => [ { "code" => "active" } ] },
                "category" => [ { "coding" => [ { "system" => COND_CAT, "code" => "problem-list-item" } ] } ],
                "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::ICD10, "code" => "E11.9" } ] },
                "subject" => { "reference" => "Patient/#{id}" }, "onsetDateTime" => "2018-05-01" }
    [ fhir_patient_for(row, beneficiary: beneficiary), *encounters, problem ]
  end
end

World(AianStratificationSteps)

Given("a measure run over these synthetic patients") do |table|
  @strat_rows = table.hashes
  @beneficiary_classes = {}
  @strat_patients = @strat_rows.map do |row|
    AianStratificationSteps::StratifiedPatient.new(id: row.fetch("patient"), fhir_patient: fhir_patient_for(row),
      site: row.fetch("site"))
  end
end

When("the MeasureReport is built") do
  @strat_result = AianStratificationSteps::EveryoneMeasure.new.evaluate(
    @strat_patients, AianStratificationSteps::PERIOD, stratifiers: standard_stratifiers
  )
end

Then(/^the race stratifier has strata (.+)$/) do |expected|
  assert_strata("race-aian", expected)
end

Then("no stratum is named {string} or {string}") do |first, second|
  stratifier_codes = @strat_result.stratifier_codes
  strat_assert(!stratifier_codes.empty?, "MeasureReport has no stratifiers")
  stratifier_codes.each do |code|
    keys = @strat_result.stratifier(code).keys
    strat_assert(!keys.include?(first) && !keys.include?(second),
      "stratifier #{code} has a forbidden stratum: #{keys.inspect}")
  end
end

Then(/^the tribal affiliation stratifier has strata (.+)$/) do |expected|
  assert_strata("tribal-affiliation", expected)
end

Then("each stratifier's denominators sum to the group denominator") do
  AianStratificationSteps::STRATIFIER_CODES.each do |code|
    strata = stratifier_counts(code)
    denominators = strata.values.sum { |counts| counts[:denominator] }
    numerators = strata.values.sum { |counts| counts[:numerator] }
    strat_assert(denominators == @strat_result.denominator,
      "#{code} denominators sum to #{denominators}, group denominator is #{@strat_result.denominator}")
    strat_assert(numerators == @strat_result.numerator,
      "#{code} numerators sum to #{numerators}, group numerator is #{@strat_result.numerator}")
  end
end

Given(/^(p\d+) has beneficiary class "([^"]*)" and (p\d+) has beneficiary class "([^"]*)"$/) do |a, a_class, b, b_class|
  @beneficiary_classes[a] = a_class
  @beneficiary_classes[b] = b_class
end

When("the CRS diabetes measure is computed") do
  resources = @strat_rows.flat_map do |row|
    diabetic_resources(row, @beneficiary_classes.fetch(row.fetch("patient"), "01"))
  end
  records = Rook::Crs::Population.new(resources).patients
  measure = Rook::Crs::Measures::PoorGlycemicControl.new
  @crs_records = records
  @crs_plain = measure.evaluate(records, AianStratificationSteps::PERIOD)
  @crs_stratified = measure.evaluate(records, AianStratificationSteps::PERIOD, stratifiers: standard_stratifiers)
  @crs_denominator_ids = measure.denominator(records, AianStratificationSteps::PERIOD).map(&:id)
end

Then("the denominator is the same with and without stratifiers") do
  strat_assert(@crs_denominator_ids == %w[p2 p3 p4],
    "GPRA denominator should be p2, p3, p4 (beneficiary class 01), got #{@crs_denominator_ids.inspect}")
  strat_assert(@crs_plain.denominator == @crs_stratified.denominator,
    "denominator #{@crs_plain.denominator} without stratifiers, #{@crs_stratified.denominator} with")
  strat_assert(@crs_plain.numerator == @crs_stratified.numerator,
    "numerator #{@crs_plain.numerator} without stratifiers, #{@crs_stratified.numerator} with")
  p1 = @crs_records.find { |record| record.id == "p1" }
  strat_assert(Rook::Stratification.race_aian_stratum(p1.fhir_patient) == "aian-alone",
    "p1 is still AI/AN alone by race")
  race = @crs_stratified.stratifier("race-aian")
  strat_assert(race, "stratified CRS result has no race-aian stratifier")
  strat_assert(race.values.sum { |counts| counts[:denominator] } == @crs_plain.denominator,
    "race strata do not sum to the GPRA denominator")
end
