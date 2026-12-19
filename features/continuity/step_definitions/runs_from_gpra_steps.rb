# frozen_string_literal: true

require "date"
require "json"
require "rook/continuity"
require "rook/crs/terminology"

# rook#141, second slice: continuity runs built from National GPRA evaluations
# of two synthetic FHIR resource sets. The "the runs are compared", "the
# unexplained count is" and 'every measure reads "not determined"' steps are
# the ones in compare_runs_steps.rb; they read @before_run, @after_run and
# @comparison.
module GpraRunsWorld
  GPRA_FIXTURES = File.expand_path("../fixtures/gpra", __dir__)
  GPRA_PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  GPRA_KEY_SYSTEM = "https://example.test/synthetic/patient-key"

  def gpra_assert(condition, message)
    raise "continuity gpra assertion failed: #{message}" unless condition
  end

  def gpra_fixture(name)
    JSON.parse(File.read(File.join(GPRA_FIXTURES, name), encoding: "UTF-8"))
  end

  def gpra_patients(resources)
    resources.select { |resource| resource["resourceType"] == "Patient" }
  end

  def gpra_key(patient)
    values = patient.fetch("identifier").select { |entry| entry["system"] == GPRA_KEY_SYSTEM }.map { |entry| entry["value"] }
    gpra_assert values.size == 1, "fixture patient #{patient['id']} needs one synthetic key, saw #{values.inspect}"
    values.first
  end

  # Patient key => Patient resource.
  def gpra_patients_by_key(resources)
    gpra_patients(resources).to_h { |patient| [ gpra_key(patient), patient ] }
  end

  def gpra_encounters(resources, patient)
    resources.select do |resource|
      resource["resourceType"] == "Encounter" && resource.dig("subject", "reference") == "Patient/#{patient['id']}"
    end
  end

  def gpra_clinic_coded?(encounter)
    Array(encounter["type"]).any? do |concept|
      Array(concept["coding"]).any? do |coding|
        coding["system"] == Rook::Crs::Terminology::CLINIC_CODE_SYSTEM && coding["code"].is_a?(String) &&
          !coding["code"].empty?
      end
    end
  end

  def gpra_mapped_visits?(resources, patient)
    encounters = gpra_encounters(resources, patient)
    !encounters.empty? && encounters.all? { |encounter| encounter.key?("class") && gpra_clinic_coded?(encounter) }
  end

  def gpra_unmapped_visits?(resources, patient)
    encounters = gpra_encounters(resources, patient)
    !encounters.empty? && encounters.none? { |encounter| encounter.key?("class") || gpra_clinic_coded?(encounter) }
  end

  def gpra_beneficiary?(patient)
    Array(patient["extension"]).any? do |extension|
      extension["url"] == Rook::Crs::Terminology::IHS_BENEFICIARY_EXT && extension["valueCode"].is_a?(String) &&
        !extension["valueCode"].empty?
    end
  end

  # Keys of the patients present in both data sets for which the block holds.
  def gpra_shared_keys
    before = gpra_patients_by_key(@gpra_before_resources)
    after = gpra_patients_by_key(@gpra_after_resources)
    (before.keys & after.keys).select { |key| yield before.fetch(key), after.fetch(key) }.sort
  end

  def gpra_select(keys, count)
    gpra_assert keys.size == count, "expected #{count} affected patients in the fixtures, saw #{keys.inspect}"
    keys.each { |key| gpra_assert key.match?(/\Apt-\d{3}\z/), "patient key #{key.inspect} is not synthetic" }
    @gpra_affected_keys = keys
  end

  def gpra_build_run(resources, source)
    Rook::Continuity::Run.from_gpra(
      resources: resources, period: GPRA_PERIOD, source: source, patient_key: GPRA_KEY_SYSTEM
    )
  end

  def gpra_measure(label)
    gpra_assert @comparison, "the runs have not been compared"
    document = @comparison.to_h
    gpra_assert document["status"] == "determined",
      "expected a determined comparison, got #{document['status'].inspect} (#{document['reason'].inspect})"
    row = document["measures"].find { |entry| entry["measure"] == label }
    gpra_assert row, "expected measure #{label.inspect}"
    gpra_assert row["status"] == "determined", "expected #{label.inspect} to be determined"
    row
  end

  def gpra_affected_rows
    gpra_assert @gpra_affected_keys && !@gpra_affected_keys.empty?, "no affected patients were selected"
    gpra_assert @gpra_measure_label, "no measure was named"
    rows = gpra_measure(@gpra_measure_label)["differences"].select do |row|
      row["population"] == "denominator" && @gpra_affected_keys.include?(row["patient_key"])
    end
    gpra_assert rows.map { |row| row["patient_key"] }.sort == @gpra_affected_keys,
      "expected one denominator difference for each of #{@gpra_affected_keys.inspect}, got #{rows.inspect}"
    rows
  end
end

World(GpraRunsWorld)

Given("RPMS-sourced and Epic-sourced FHIR data for the same reporting period") do
  @gpra_before_resources = gpra_fixture("rpms-before.json")
  @gpra_after_resources = gpra_fixture("epic-after.json")
  [ @gpra_before_resources, @gpra_after_resources ].each do |resources|
    gpra_assert resources.is_a?(Array) && !gpra_patients(resources).empty?, "fixture must be an array with patients"
  end
end

Given("the Epic-sourced FHIR data has {int} patients whose encounters lost their IHS clinic code and class") do |count|
  keys = gpra_shared_keys do |before, after|
    gpra_mapped_visits?(@gpra_before_resources, before) && gpra_unmapped_visits?(@gpra_after_resources, after)
  end
  gpra_select(keys, count)
end

# rook#255: drops every beneficiary extension from +count+ Epic-sourced
# patients that had a beneficiary status before.
Given("the Epic-sourced FHIR data loses the beneficiary status of {int} patient") do |count|
  keys = gpra_shared_keys { |before, after| gpra_beneficiary?(before) && gpra_beneficiary?(after) }.first(count)
  gpra_select(keys, count)
  after = gpra_patients_by_key(@gpra_after_resources)
  keys.each do |key|
    after.fetch(key)["extension"].reject! { |extension| extension["url"] == Rook::Crs::Terminology::IHS_BENEFICIARY_EXT }
  end
end

Given("the Epic-sourced FHIR data has no Patient resource for {int} patient present before") do |count|
  before = gpra_patients_by_key(@gpra_before_resources)
  after = gpra_patients_by_key(@gpra_after_resources)
  gpra_select((before.keys - after.keys).sort, count)
end

Given("the Epic-sourced FHIR data has an unparseable date") do
  encounter = @gpra_after_resources.find { |resource| resource["resourceType"] == "Encounter" }
  gpra_assert encounter, "epic fixture needs an encounter"
  encounter["period"] = { "start" => "not-a-date" }
end

Given("the Epic-sourced FHIR data has an encounter that refers to its patient by a versioned reference") do
  ids = gpra_patients(@gpra_after_resources).map { |patient| patient["id"] }
  encounter = @gpra_after_resources.find do |resource|
    resource["resourceType"] == "Encounter" && ids.any? { |id| resource.dig("subject", "reference") == "Patient/#{id}" }
  end
  gpra_assert encounter, "epic fixture needs an encounter that refers to one of its patients"
  gpra_assert encounter["id"].is_a?(String) && !encounter["id"].empty?, "epic fixture encounter needs an id"
  encounter["subject"] = { "reference" => "#{encounter.dig('subject', 'reference')}/_history/2" }
  @gpra_versioned_encounter_id = encounter["id"]
end

When("a run is built from each FHIR data set") do
  @before_run = gpra_build_run(@gpra_before_resources, "rpms-before")
  @after_run = gpra_build_run(@gpra_after_resources, "epic-after")
  gpra_assert @before_run.readable?, "the RPMS-sourced run must be readable: #{@before_run.reason.inspect}"
end

Then("the Epic-sourced run built from the FHIR data is unreadable") do
  gpra_assert !@after_run.readable?, "expected the Epic-sourced run to be unreadable"
  gpra_assert @after_run.reason.is_a?(String) && !@after_run.reason.strip.empty?, "expected a reason"
end

Then("the Epic-sourced run's reason says {string}") do |text|
  reason = @after_run.reason.to_s
  gpra_assert reason.include?(text), "expected the reason to include #{text.inspect}, got #{reason.inspect}"
end

Then("the Epic-sourced run's reason names that encounter") do
  gpra_assert @gpra_versioned_encounter_id, "no encounter was given a versioned reference"
  reason = @after_run.reason.to_s
  gpra_assert reason.include?("Encounter") && reason.include?(@gpra_versioned_encounter_id),
    "expected the reason to name Encounter #{@gpra_versioned_encounter_id}, got #{reason.inspect}"
end

Then("the affected patients leave the {string} denominator") do |label|
  @gpra_measure_label = label
  gpra_assert @after_run.readable?, "the Epic-sourced run must be readable: #{@after_run.reason.inspect}"
  before_members = @before_run.population(label, "denominator")
  after_members = @after_run.population(label, "denominator")
  @gpra_affected_keys.each do |key|
    gpra_assert before_members.include?(key), "expected #{key} in the #{label} denominator before"
    gpra_assert !after_members.include?(key), "expected #{key} out of the #{label} denominator after"
  end
  gpra_affected_rows.each do |row|
    gpra_assert row["change"] == "left", "expected #{row['patient_key']} to leave, got #{row['change'].inspect}"
  end
end

Then("each affected patient's difference is explained and its reasons include {string}") do |reason|
  gpra_affected_rows.each do |row|
    gpra_assert row["explained"] == true, "expected an explained difference for #{row['patient_key']}"
    gpra_assert row["reasons"].include?(reason),
      "expected reasons for #{row['patient_key']} to include #{reason.inspect}, got #{row['reasons'].inspect}"
  end
end

Then("each affected patient's difference is unexplained") do
  gpra_affected_rows.each do |row|
    gpra_assert row["explained"] == false, "expected an unexplained difference for #{row['patient_key']}"
    gpra_assert row["reasons"].empty?, "expected no reasons for #{row['patient_key']}, got #{row['reasons'].inspect}"
    gpra_assert row["differing_facts"].empty?, "expected no differing facts for #{row['patient_key']}"
  end
end
