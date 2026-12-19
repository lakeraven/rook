# frozen_string_literal: true

require "rook/site_profile"
require "rook/crs/terminology"

# Steps for rook#174. Reuses "synthetic patients only" and "the profile is
# applied" (which reads @profile and @resources) from the other ingest steps.
module SiteProfileBeneficiaryWorld
  BEN_EXT = Rook::Crs::Terminology::IHS_BENEFICIARY_EXT
  SOURCE_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-beneficiary-source"
  UNDETERMINED_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-beneficiary-undetermined"
  FIELD_URL_BASE = "https://example.org/synthetic-site/registration/"
  PATIENT_ID = "pt-0001"
  ROSTER_RULE = "SITE-ROSTER"

  def beneficiary_profile_hash(rules)
    default_profile_hash(version: "1", code: "DEPT-FM", ihs_clinic: "01", service_category: "ambulatory")
      .merge("beneficiary" => { "rules" => rules })
  end

  def registration_rule(field, value)
    {
      "name" => field,
      "source" => "registration_field",
      "url" => "#{FIELD_URL_BASE}#{field}",
      "values" => { value => value }
    }
  end

  def load_beneficiary_profile(rules)
    write_profile_yaml(beneficiary_profile_hash(rules))
    @profile = Rook::SiteProfile.load(@profile_path)
  end

  def beneficiary_patient(extensions)
    patient = { "resourceType" => "Patient", "id" => PATIENT_ID, "birthDate" => "1980-01-01" }
    patient["extension"] = extensions unless extensions.empty?
    patient
  end

  def applied_patient
    site_assert @application, "expected profile application result"
    patient = @application.resources.find { |r| r["resourceType"] == "Patient" && r["id"] == PATIENT_ID }
    site_assert patient, "expected Patient #{PATIENT_ID} in application results"
    patient
  end

  def patient_extensions(patient)
    ext = patient["extension"]
    ext = [ ext ] if ext.is_a?(Hash)
    Array(ext)
  end

  def extension_pairs(extension)
    Array(extension["extension"]).map { |sub| [ sub["url"], sub["valueString"] ] }
  end

  def beneficiary_codes(patient)
    patient_extensions(patient).select { |ext| ext["url"] == BEN_EXT }.map { |ext| ext["valueCode"] }
  end

  def assert_could_not_determine(patient, status)
    site_assert beneficiary_codes(patient).empty?,
                "expected no canonical beneficiary fact, got #{beneficiary_codes(patient).inspect}"
    site_assert patient_extensions(patient).none? { |ext| ext["url"] == SOURCE_EXT },
                "expected no beneficiary source extension"
    markers = patient_extensions(patient).select { |ext| ext["url"] == UNDETERMINED_EXT }
    site_assert markers.size == 1, "expected one beneficiary undetermined extension, got #{markers.inspect}"
    pairs = extension_pairs(markers.first)
    site_assert pairs.include?([ "status", status ]), "expected status #{status.inspect}, got #{pairs.inspect}"
    site_assert pairs.include?([ "version", "1" ]), "expected profile version 1, got #{pairs.inspect}"
    pairs
  end
end

World(SiteProfileBeneficiaryWorld)

Given(%(a site profile whose beneficiary rule reads registration field {string} value {string})) do |field, value|
  @beneficiary_rules = [ registration_rule(field, value) ]
  @beneficiary_field = field
  load_beneficiary_profile(@beneficiary_rules)
end

Given(%(a patient with {string} {string})) do |field, value|
  url = "#{SiteProfileBeneficiaryWorld::FIELD_URL_BASE}#{field}"
  @resources = [ beneficiary_patient([ { "url" => url, "valueString" => value } ]) ]
end

Given(%(the patient has {string} {string})) do |field, value|
  url = "#{SiteProfileBeneficiaryWorld::FIELD_URL_BASE}#{field}"
  @resources = [ beneficiary_patient([ { "url" => url, "valueString" => value } ]) ]
end

Given(%(a patient with no {string} value)) do |_field|
  @resources = [ beneficiary_patient([]) ]
end

Given("a profile with a second rule from a roster that lists the patient as non-beneficiary") do
  site_assert @beneficiary_rules, "expected a background beneficiary rule"
  roster = {
    "name" => SiteProfileBeneficiaryWorld::ROSTER_RULE,
    "source" => "roster",
    "entries" => [ { "patient" => SiteProfileBeneficiaryWorld::PATIENT_ID, "classification" => "02" } ]
  }
  @beneficiary_rules += [ roster ]
  load_beneficiary_profile(@beneficiary_rules)
end

Then(%(the patient is Beneficiary 01, sourced to rule {string})) do |rule|
  patient = applied_patient
  codes = beneficiary_codes(patient)
  site_assert codes == [ "01" ], "expected exactly one canonical beneficiary fact 01, got #{codes.inspect}"

  sources = patient_extensions(patient).select { |ext| ext["url"] == SiteProfileBeneficiaryWorld::SOURCE_EXT }
  site_assert sources.size == 1, "expected one beneficiary source extension, got #{sources.inspect}"
  pairs = extension_pairs(sources.first)
  expected = [ [ "rule", rule ], [ "source", "registration_field" ], [ "version", "1" ] ]
  site_assert pairs == expected, "expected source #{expected.inspect}, got #{pairs.inspect}"
  site_assert patient_extensions(patient).none? { |ext| ext["url"] == SiteProfileBeneficiaryWorld::UNDETERMINED_EXT },
              "expected no beneficiary undetermined extension"
  site_assert @application.beneficiary_undetermined.empty?,
              "expected nothing undetermined, got #{@application.beneficiary_undetermined.inspect}"
end

Then(%(the patient's beneficiary status is {string})) do |status|
  pairs = assert_could_not_determine(applied_patient, status)
  site_assert pairs.include?([ "reason", "no matching rule" ]),
              "expected reason \"no matching rule\", got #{pairs.inspect}"
end

Then(%(the report counts {int} patient as could not determine)) do |count|
  rows = @application.beneficiary_undetermined
  total = rows.sum(&:count)
  site_assert total == count, "expected #{count} undetermined patient(s), got #{rows.inspect}"
  site_assert rows.all? { |row| row.is_a?(Rook::SiteProfile::BeneficiaryUndetermined) },
              "expected BeneficiaryUndetermined rows, got #{rows.inspect}"
end

Then(%(the patient's beneficiary status is {string}, naming both sources)) do |status|
  pairs = assert_could_not_determine(applied_patient, status)
  site_assert pairs.include?([ "reason", "rules disagree" ]), "expected reason \"rules disagree\", got #{pairs.inspect}"
  named = pairs.select { |key, _| key == "rule" }.map(&:last)
  expected = [ @beneficiary_field, SiteProfileBeneficiaryWorld::ROSTER_RULE ]
  site_assert named == expected, "expected rules #{expected.inspect} named, got #{named.inspect}"
  rows = @application.beneficiary_undetermined
  site_assert rows.map { |row| [ row.reason, row.count ] } == [ [ "rules disagree", 1 ] ],
              "expected one \"rules disagree\" row, got #{rows.inspect}"
end
