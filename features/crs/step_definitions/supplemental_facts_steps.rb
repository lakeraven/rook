# frozen_string_literal: true

# Steps for features/crs/supplemental_facts.feature (rook#255). They drive the
# real ingest seam, Rook::Crs::NationalGpraReport and the parity table. Patient
# ids are invented (RP001...); nothing here describes a real person or site.

require "date"
require "json"
require "tmpdir"
require "rook/crs"
require "rook/ingest"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/population_renderer"
require_relative "../../parity/support/parity_table"

module SupplementalFactsWorld
  SF_FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
  SF_BENEFICIARY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
  SF_ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  SF_EXTENSION_SOURCE = "Patient.extension"
  # CRS's numerators for these are empty on the twin, and an empty numerator
  # never reads "matches CRS" (rook#150).
  SF_EMPTY_NUMERATOR_MEASURES = [ "Dental Sealants", "Topical Fluoride" ].freeze

  def sf_assert(condition, message)
    raise "supplemental facts assertion failed: #{message}" unless condition
  end

  def sf_terms = Rook::Crs::Terminology

  def sf_primary = (@sf_primary ||= [])

  def sf_supplemental = (@sf_supplemental ||= [])

  def sf_patient(id)
    found = sf_primary.find { |r| r["resourceType"] == "Patient" && r["id"] == id }
    return found if found

    patient = { "resourceType" => "Patient", "id" => id, "gender" => "female", "birthDate" => "1980-05-05" }
    sf_primary << patient
    patient
  end

  # A finished ambulatory visit inside the three years before the period end.
  def sf_visit(id)
    sf_patient(id)
    encounter_id = "enc-#{id}"
    return if sf_primary.any? { |r| r["resourceType"] == "Encounter" && r["id"] == encounter_id }

    sf_primary << {
      "resourceType" => "Encounter", "id" => encounter_id, "status" => "finished",
      "class" => { "system" => SF_ACT_CODE, "code" => "AMB" },
      "subject" => { "reference" => "Patient/#{id}" }, "period" => { "start" => "2025-06-01" }
    }
  end

  def sf_fact(id, code, value)
    {
      "resourceType" => "Observation", "id" => "#{code}-#{id}", "status" => "final",
      "code" => { "coding" => [ { "system" => SF_FACT_SYSTEM, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{id}" }
    }.merge(value)
  end

  def sf_beneficiary_fact(id, code)
    sf_fact(id, "beneficiary-class",
      "valueCodeableConcept" => { "coding" => [ { "system" => SF_BENEFICIARY_SYSTEM, "code" => code } ] })
  end

  def sf_community_fact(id)
    sf_fact(id, "gpra-community", "valueBoolean" => true)
  end

  def sf_record(id)
    record = @sf_report.patient_records.find { |r| r.id == id }
    sf_assert record, "no patient record for #{id}"
    record
  end

  def sf_in_user_population?(id)
    !@sf_report.undetermined_patients.include?(id) && sf_record(id).user_population?(@sf_report.period)
  end

  def sf_parity_rows(platform_list)
    platforms = platform_list.split(/,\s*|\s+and\s+/).map(&:strip)
    sf_assert platforms.sort == ParityHarness::PopulationRenderer::PLATFORMS.sort,
      "expected every platform, got #{platforms.inspect}"
    rows = @sf_table.fetch("measures")
    sf_assert rows.map { |row| row.fetch("measure") } == ParityHarness::ParityTable::MEASURES,
      "expected one row per implemented measure"
    [ rows, platforms ]
  end
end

World(SupplementalFactsWorld)

Given("a primary FHIR feed and a supplemental feed for platform {string}") do |platform|
  @sf_primary_source = Rook::SourceDescriptor.new(
    id: "synthetic-#{platform}-fhir", platform: platform, channel: :primary_fhir
  )
  @sf_supplemental_source = Rook::SourceDescriptor.new(
    id: "synthetic-#{platform}-supplemental", platform: platform, channel: :supplemental
  )
end

Given("patient {string} has a qualifying ambulatory visit in the last three years") do |id|
  sf_visit(id)
end

Given("the supplemental feed says {string} has beneficiary class {string}") do |id, code|
  sf_patient(id)
  sf_supplemental << sf_beneficiary_fact(id, code)
end

Given("the supplemental feed says {string} lives in a GPRA community") do |id|
  sf_patient(id)
  sf_supplemental << sf_community_fact(id)
end

# Otherwise qualifying: a visit and a GPRA community fact, but no beneficiary
# class from any source.
Given("the supplemental feed has no beneficiary class for {string}") do |id|
  sf_visit(id)
  sf_supplemental << sf_community_fact(id)
end

# RPMS-style extensions: the beneficiary class given and a GPRA community of true.
Given("{string} carries a beneficiary extension {string}") do |id, code|
  sf_visit(id)
  sf_patient(id)["extension"] = [
    { "url" => sf_terms::IHS_BENEFICIARY_EXT, "valueCode" => code },
    { "url" => sf_terms::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
  ]
end

# The beneficiary class arrives as a supplemental fact, but on the primary
# FHIR feed; the GPRA community fact arrives on the supplemental feed.
Given("a supplemental-fact Observation for {string} arrives on the primary_fhir channel") do |id|
  sf_visit(id)
  sf_primary << sf_beneficiary_fact(id, "01")
  sf_supplemental << sf_community_fact(id)
  @sf_misrouted_patient = id
end

When("the CRS population is built for the {int} report period") do |year|
  resources = Rook::Ingest.load(
    Rook::Ingest::ResourceFeed.new(resources: sf_primary, source: @sf_primary_source),
    Rook::Ingest::ResourceFeed.new(resources: sf_supplemental, source: @sf_supplemental_source)
  )
  @sf_report = Rook::Crs::NationalGpraReport.new(
    period: Date.new(year, 1, 1)..Date.new(year, 12, 31),
    resources: resources,
    sources: [ @sf_primary_source, @sf_supplemental_source ]
  )
end

Then("{string} is in the User Population") do |id|
  sf_assert sf_in_user_population?(id), "expected #{id} in the User Population"
  sf_assert @sf_report.in_denominator?(id, "Depression Screening 18+"),
    "expected #{id} in the Depression Screening 18+ denominator"
end

Then("{string} is not in the User Population") do |id|
  sf_assert !sf_in_user_population?(id), "expected #{id} out of the User Population"
  @sf_report.memberships.each do |label, sets|
    sf_assert !sets.fetch(:denominator).include?(id), "expected #{id} out of the #{label} denominator"
  end
end

Then("the run counts {int} patient(s) whose beneficiary class could not be determined") do |count|
  counts = @sf_report.undetermined_fact_counts
  sf_assert counts.fetch("beneficiary-class") == count,
    "expected #{count} undetermined beneficiary classes, got #{counts.inspect}"
  held_out = @sf_report.undetermined_patients
  sf_assert held_out.size == count, "expected #{count} held-out patients, got #{held_out.inspect}"
end

Then("{string} is held out as could not determine, naming both sources") do |id|
  determination = sf_record(id).fact_determination("beneficiary-class")
  sf_assert determination.status == :conflict, "expected a conflict, got #{determination.status.inspect}"
  sf_assert determination.value.nil?, "a conflict has no value, got #{determination.value.inspect}"
  expected = [ SupplementalFactsWorld::SF_EXTENSION_SOURCE, @sf_supplemental_source.id ].sort
  sf_assert determination.sources.sort == expected,
    "expected sources #{expected.inspect}, got #{determination.sources.inspect}"
  sf_assert @sf_report.undetermined_patients.include?(id), "expected #{id} held out"
  sf_assert @sf_report.undetermined_fact_counts.fetch("beneficiary-class") == 1,
    "expected the conflict to be counted, got #{@sf_report.undetermined_fact_counts.inspect}"
  sf_assert !sf_in_user_population?(id), "expected #{id} out of the User Population"
end

Then("that Observation is not used and is counted as ignored") do
  id = @sf_misrouted_patient
  determination = sf_record(id).fact_determination("beneficiary-class")
  sf_assert determination.status == :missing, "expected the misrouted fact unused, got #{determination.status.inspect}"
  sf_assert @sf_report.ignored_supplemental_facts == 1,
    "expected 1 ignored supplemental fact, got #{@sf_report.ignored_supplemental_facts.inspect}"
  sf_assert !sf_in_user_population?(id), "expected #{id} out of the User Population"
end

When("the parity table is regenerated from the CRS 26.0 golden master") do
  population = ParityHarness::ParityPopulation.load
  renderer = ParityHarness::PopulationRenderer.new(population)
  causes = File.expand_path("../../parity/mismatch_causes.yml", __dir__)
  @sf_golden_path = ParityHarness::ParityTable.crs_golden_path(population)
  Dir.mktmpdir("supplemental-facts-parity-") do |root|
    ParityHarness::PopulationRenderer::PLATFORMS.each { |platform| renderer.render(platform, root: root) }
    @sf_table = ParityHarness::ParityTable.generate(
      population: population, renderings_root: root,
      golden_master_path: @sf_golden_path, causes_path: causes
    ).to_h
  end
end

Then(/^every implemented measure whose CRS numerator is not empty reads "([^"]*)" for (.+)$/) do |text, platform_list|
  sf_parity_rows(platform_list)
  golden = JSON.parse(File.read(@sf_golden_path, encoding: "UTF-8")).fetch("measures")
  rows = @sf_table.fetch("measures").reject do |row|
    golden.fetch(row.fetch("measure")).fetch("numerator").empty?
  end
  sf_assert rows.map { |row| row.fetch("measure") } ==
            ParityHarness::ParityTable::MEASURES - SupplementalFactsWorld::SF_EMPTY_NUMERATOR_MEASURES,
    "expected only #{SupplementalFactsWorld::SF_EMPTY_NUMERATOR_MEASURES.inspect} to have an empty CRS numerator"
  rows.each do |row|
    sf_assert row.fetch("crs_parity") == text, "#{row.fetch('measure')} reads #{row.fetch('crs_parity').inspect}"
  end
end

Then(/^"([^"]*)" and "([^"]*)" read "([^"]*)" for (.+)$/) do |first, second, text, platform_list|
  sf_assert [ first, second ] == SupplementalFactsWorld::SF_EMPTY_NUMERATOR_MEASURES,
    "expected the empty-numerator dental measures, got #{[ first, second ].inspect}"
  sf_parity_rows(platform_list)
  golden = JSON.parse(File.read(@sf_golden_path, encoding: "UTF-8")).fetch("measures")
  [ first, second ].each do |measure|
    sf_assert golden.fetch(measure).fetch("numerator").empty?, "#{measure} has a non-empty CRS numerator"
    row = @sf_table.fetch("measures").find { |item| item.fetch("measure") == measure }
    sf_assert row, "the parity table lacks #{measure}"
    sf_assert row.fetch("crs_parity") == text, "#{measure} reads #{row.fetch('crs_parity').inspect}"
  end
end

Then(/^every cell is determined with 0 mismatches for (.+)$/) do |platform_list|
  rows, platforms = sf_parity_rows(platform_list)
  rows.each do |row|
    measure = row.fetch("measure")
    platforms.each do |platform|
      cell = row.fetch("cells").fetch(platform)
      sf_assert cell.fetch("status") == "determined", "#{measure} #{platform} is #{cell.fetch('status')}"
      sf_assert cell.fetch("mismatch_count").zero?,
        "#{measure} #{platform} has #{cell.fetch('mismatch_count')} mismatched patients"
    end
  end
end
