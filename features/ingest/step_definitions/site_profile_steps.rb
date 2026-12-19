# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "yaml"

require "rook/site_profile"
require "rook/crs/terminology"

module SiteProfileWorld
  DEPARTMENT_SYSTEM = "https://example.org/synthetic-site/department"
  ACT_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  CLINIC_SYSTEM = Rook::Crs::Terminology::CLINIC_CODE_SYSTEM
  PROV_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-version"
  UNDET_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-undetermined"

  SERVICE_TO_CLASS = {
    "ambulatory" => "AMB",
    "day surgery" => "SS",
    "observation" => "OBSENC",
    "hospitalization" => "IMP",
    "telemedicine" => "VR"
  }.freeze

  def site_assert(condition, message)
    raise "site profile assertion failed: #{message}" unless condition
  end

  def write_profile_yaml(hash)
    @profile_dir ||= Dir.mktmpdir("site_profile")
    path = File.join(@profile_dir, "profile.yml")
    File.write(path, YAML.dump(hash))
    @profile_path = path
    path
  end

  def default_profile_hash(version:, code:, ihs_clinic:, service_category:)
    {
      "version" => version,
      "clinic_map" => {
        "source" => "department",
        "system" => DEPARTMENT_SYSTEM,
        "entries" => [
          {
            "code" => code,
            "ihs_clinic" => ihs_clinic,
            "service_category" => service_category
          }
        ]
      }
    }
  end

  def encounter_with_department(code, id:)
    {
      "resourceType" => "Encounter",
      "id" => id,
      "status" => "finished",
      "serviceType" => {
        "coding" => [ { "system" => DEPARTMENT_SYSTEM, "code" => code } ]
      },
      "subject" => { "reference" => "Patient/pt-0001" }
    }
  end

  def clinic_codings(encounter)
    (encounter["type"] || []).flat_map { |concept| concept["coding"] || [] }
      .select { |coding| coding["system"] == CLINIC_SYSTEM }
  end

  def profile_source_extension(coding)
    (coding["extension"] || []).find { |ext| ext["url"] == PROV_EXT }
  end
end

World(SiteProfileWorld)

After do
  FileUtils.remove_entry(@profile_dir) if @profile_dir && Dir.exist?(@profile_dir)
end

Given(%(a site profile version {string} mapping department {string} to IHS clinic {string} {word})) do |version, code, ihs_clinic, service_category|
  write_profile_yaml(default_profile_hash(version: version, code: code, ihs_clinic: ihs_clinic,
                                           service_category: service_category))
  @profile = Rook::SiteProfile.load(@profile_path)
end

Given(%(an Encounter at department {string})) do |department|
  @resources = [ encounter_with_department(department, id: "enc-1") ]
end

Given(%(2 Encounters at department {string})) do |department|
  pre_existing_class = {
    "system" => SiteProfileWorld::ACT_SYSTEM,
    "code" => "AMB"
  }
  pre_existing_type = [
    { "coding" => [ { "system" => SiteProfileWorld::CLINIC_SYSTEM, "code" => "01" } ] }
  ]
  @resources = %w[enc-1 enc-2].map do |id|
    encounter_with_department(department, id: id).merge(
      "class" => pre_existing_class,
      "type" => pre_existing_type
    )
  end
end

Given("a site profile with no version") do
  write_profile_yaml(
    "clinic_map" => {
      "source" => "department",
      "system" => SiteProfileWorld::DEPARTMENT_SYSTEM,
      "entries" => [
        { "code" => "DEPT-FM", "ihs_clinic" => "01", "service_category" => "ambulatory" }
      ]
    }
  )
end

When("the profile is applied") do
  site_assert @profile, "profile must be loaded before apply"
  site_assert @resources, "resources must be set before apply"
  @application = @profile.apply(@resources)
end

# One step text, two features: a scenario that staged an Excel report
# extract (excel_report_extract_steps.rb) loads that extract; any other
# scenario loads the site profile.
When("it is loaded") do
  if @excel_extract_path
    load_excel_extract
  else
    @load_error = nil
    @profile = Rook::SiteProfile.load(@profile_path)
  end
rescue Rook::SiteProfile::InvalidProfileError => e
  @load_error = e
  @profile = nil
end

Then(%(the Encounter has IHS clinic code {string} and service category {string})) do |ihs_code, category|
  site_assert @application, "expected profile application result"
  encounter = @application.resources.find { |r| r["resourceType"] == "Encounter" }
  site_assert encounter, "expected an Encounter in application results"

  codings = clinic_codings(encounter)
  site_assert codings.size == 1, "expected exactly one IHS clinic coding, got #{codings.inspect}"
  site_assert codings.first["code"] == ihs_code,
               "expected IHS clinic #{ihs_code.inspect}, got #{codings.first["code"].inspect}"

  expected_class = SiteProfileWorld::SERVICE_TO_CLASS.fetch(category)
  site_assert encounter.dig("class", "code") == expected_class,
               "expected class #{expected_class}, got #{encounter.dig("class", "code").inspect}"
end

Then(%(the code records site profile version {string} as its source)) do |version|
  site_assert @application, "expected profile application result"
  encounter = @application.resources.find { |r| r["resourceType"] == "Encounter" }
  site_assert encounter, "expected an Encounter"

  clinic_ext = clinic_codings(encounter).flat_map { |c| c["extension"] || [] }
    .find { |ext| ext["url"] == SiteProfileWorld::PROV_EXT }
  site_assert clinic_ext, "expected site-profile-version extension on clinic coding"
  site_assert clinic_ext["valueString"] == version,
               "expected profile version #{version.inspect} on clinic coding"

  class_ext = (encounter.dig("class", "extension") || []).find { |ext| ext["url"] == SiteProfileWorld::PROV_EXT }
  site_assert class_ext, "expected site-profile-version extension on class"
  site_assert class_ext["valueString"] == version,
               "expected profile version #{version.inspect} on class"
end

Then("neither Encounter has an IHS clinic code") do
  site_assert @application, "expected profile application result"
  encounters = @application.resources.select { |r| r["resourceType"] == "Encounter" }
  site_assert encounters.size == 2, "expected 2 Encounters, got #{encounters.size}"
  encounters.each do |encounter|
    site_assert clinic_codings(encounter).empty?,
                 "expected no IHS clinic coding on #{encounter["id"]}, got #{clinic_codings(encounter).inspect}"
    site_assert encounter["class"].nil?, "expected class removed on #{encounter["id"]}"
  end
end

Then(%(the unmapped list shows {string} with count {int})) do |code, count|
  site_assert @application, "expected profile application result"
  undetermined = @application.undetermined
  match = undetermined.find { |entry| entry.code == code && entry.reason == "unmapped" }
  site_assert match, "expected undetermined unmapped entry for #{code.inspect}, got #{undetermined.inspect}"
  site_assert match.count == count, "expected count #{count}, got #{match.count}"
end

Then("loading fails naming the missing field") do
  site_assert @load_error.is_a?(Rook::SiteProfile::InvalidProfileError),
               "expected InvalidProfileError, got #{@load_error.inspect}"
  site_assert @load_error.message.include?("version"),
               "expected error to name version, got #{@load_error.message.inspect}"
end
