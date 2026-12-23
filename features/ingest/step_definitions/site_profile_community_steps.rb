# frozen_string_literal: true

require "rook/site_profile"
require "rook/crs/terminology"

# rook#175: GPRA community matching from a patient's address. Reuses
# "synthetic patients only" and "the profile is applied" from the existing
# steps; the profile YAML is written through SiteProfileWorld#write_profile_yaml.
module SiteProfileCommunityWorld
  GPRA_EXT = Rook::Crs::Terminology::GPRA_COMMUNITY_EXT
  COMMUNITY_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-gpra-community"
  COMMUNITY_PROFILE_VERSION = "1"

  def community_profile_hash
    default_profile_hash(version: COMMUNITY_PROFILE_VERSION, code: "DEPT-FM", ihs_clinic: "01",
                         service_category: "ambulatory")
      .merge("communities" => @communities)
  end

  def load_community_profile
    write_profile_yaml(community_profile_hash)
    @profile = Rook::SiteProfile.load(@profile_path)
  end

  def applied_patient
    site_assert @application, "expected profile application result"
    patients = @application.resources.select { |r| r["resourceType"] == "Patient" }
    site_assert patients.size == 1, "expected one Patient, got #{patients.size}"
    patients.first
  end

  def patient_extensions(patient, url)
    Array(patient["extension"]).select { |ext| ext.is_a?(Hash) && ext["url"] == url }
  end

  def community_parts(patient)
    found = patient_extensions(patient, COMMUNITY_EXT)
    site_assert found.size == 1, "expected exactly one community extension, got #{found.inspect}"
    Array(found.first["extension"]).map { |part| [ part["url"], part["valueString"] ] }
  end

  def assert_not_placed(patient)
    gpra = patient_extensions(patient, GPRA_EXT)
    site_assert gpra.empty?, "an undetermined patient must carry no GPRA community fact, got #{gpra.inspect}"
  end
end

World(SiteProfileCommunityWorld)

Given(%(a site profile with community {string} matching ZIP {string})) do |name, zip|
  @communities = [ { "name" => name, "zips" => [ zip ] } ]
  load_community_profile
end

Given(%(a second community {string} also matching ZIP {string})) do |name, zip|
  site_assert @communities, "a first community must be set up before a second"
  @communities += [ { "name" => name, "zips" => [ zip ] } ]
  load_community_profile
end

Given(%(a patient whose address ZIP is {string})) do |zip|
  @resources = [
    {
      "resourceType" => "Patient",
      "id" => "pt-0001",
      "address" => [
        { "use" => "home", "line" => [ "1 Synthetic Way" ], "city" => "Example Town", "state" => "ZZ",
          "postalCode" => zip }
      ]
    }
  ]
end

Given("a patient with no address") do
  @resources = [ { "resourceType" => "Patient", "id" => "pt-0001" } ]
end

Then(%(the patient's GPRA community is {string}, sourced to the profile)) do |name|
  patient = applied_patient
  gpra = patient_extensions(patient, SiteProfileCommunityWorld::GPRA_EXT)
  site_assert gpra == [ { "url" => SiteProfileCommunityWorld::GPRA_EXT, "valueBoolean" => true } ],
              "expected one GPRA community fact valueBoolean true, got #{gpra.inspect}"
  site_assert community_parts(patient) == [ [ "community", name ], [ "source", @profile.version ] ],
              "expected community #{name.inspect} sourced to profile #{@profile.version.inspect}, " \
              "got #{community_parts(patient).inspect}"
  site_assert @application.community_undetermined.empty?,
              "expected no undetermined patients, got #{@application.community_undetermined.inspect}"
end

Then(%(the patient's community is {string}, naming both)) do |status|
  patient = applied_patient
  assert_not_placed(patient)
  names = @communities.map { |community| community["name"] }.sort
  expected = [ [ "status", status ], [ "reason", "multiple communities" ] ] +
             names.map { |name| [ "candidate", name ] } +
             [ [ "source", @profile.version ] ]
  site_assert community_parts(patient) == expected,
              "expected #{expected.inspect}, got #{community_parts(patient).inspect}"
  rows = @application.community_undetermined
  site_assert rows.map { |row| [ row.reason, row.communities, row.count ] } == [ [ "multiple communities", names, 1 ] ],
              "expected one multiple-communities row naming both, got #{rows.inspect}"
end

Then(%(the patient's community is {string})) do |status|
  patient = applied_patient
  assert_not_placed(patient)
  expected = [ [ "status", status ], [ "reason", "no address" ], [ "source", @profile.version ] ]
  site_assert community_parts(patient) == expected,
              "expected #{expected.inspect}, got #{community_parts(patient).inspect}"
  rows = @application.community_undetermined
  site_assert rows.map { |row| [ row.reason, row.communities, row.count ] } == [ [ "no address", [], 1 ] ],
              "expected one no-address row, got #{rows.inspect}"
end
