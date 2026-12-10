# frozen_string_literal: true

require "test_helper"
require "rook/site_profile"
require "rook/crs/terminology"

class Rook::SiteProfileApplicationTest < Minitest::Test
  SYNTHETIC_FIXTURE = File.expand_path("../fixtures/site_profiles/synthetic_site.yml", __dir__)

  DEPARTMENT_SYSTEM = "https://example.org/synthetic-site/department"
  ACT_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  CLINIC_SYSTEM = Rook::Crs::Terminology::CLINIC_CODE_SYSTEM
  PROV_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-version"
  UNDET_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-undetermined"

  CATEGORY_CLASS = {
    "ambulatory" => "AMB",
    "day surgery" => "SS",
    "observation" => "OBSENC",
    "hospitalization" => "IMP",
    "telemedicine" => "VR"
  }.freeze

  DEPT_BY_CATEGORY = {
    "ambulatory" => "DEPT-FM",
    "day surgery" => "DEPT-SDS",
    "observation" => "DEPT-OBS",
    "hospitalization" => "DEPT-INP",
    "telemedicine" => "DEPT-TELE"
  }.freeze

  def test_mapped_department_sets_clinic_code_and_ambulatory_class
    profile = Rook::SiteProfile.load(SYNTHETIC_FIXTURE)
    input = [ encounter_with_department("DEPT-FM") ]
    application = profile.apply(input)
    encounter = application.resources.first

    assert_equal "1", application.version
    assert_clinic_code(encounter, "01")
    assert_class_code(encounter, "AMB")
    assert_provenance(encounter, "1")
    assert_empty application.undetermined
  end

  CATEGORY_CLASS.each do |category, class_code|
    define_method(:"test_service_category_#{category.tr(" ", "_")}_maps_to_#{class_code}") do
      profile = Rook::SiteProfile.load(SYNTHETIC_FIXTURE)
      dept = DEPT_BY_CATEGORY.fetch(category)
      application = profile.apply([ encounter_with_department(dept) ])
      encounter = application.resources.first

      assert_class_code(encounter, class_code)
      refute_equal "IMP", class_code if category == "day surgery"
      refute_equal "AMB", class_code if category == "observation"
    end
  end

  def test_in_hospital_entry_is_undetermined_without_canonical_class
    profile = Rook::SiteProfile.load(SYNTHETIC_FIXTURE)
    application = profile.apply([ encounter_with_department("DEPT-IH") ])
    encounter = application.resources.first

    assert_nil encounter["class"]
    assert_empty clinic_codings(encounter)
    assert_undetermined_extension(encounter, "no canonical service category")
    assert_equal [ Rook::SiteProfile::Undetermined.new(code: "DEPT-IH", reason: "no canonical service category", count: 1) ],
                 application.undetermined
  end

  def test_unmapped_department_is_undetermined
    profile = minimal_profile
    application = profile.apply([ encounter_with_department("DEPT-XX") ])
    encounter = application.resources.first

    assert_nil encounter["class"]
    assert_empty clinic_codings(encounter)
    assert_undetermined_extension(encounter, "unmapped")
    assert_equal [ Rook::SiteProfile::Undetermined.new(code: "DEPT-XX", reason: "unmapped", count: 1) ],
                 application.undetermined
  end

  def test_encounter_without_site_code_is_undetermined
    profile = minimal_profile
    application = profile.apply([ bare_encounter ])
    encounter = application.resources.first

    assert_undetermined_extension(encounter, "no site code")
    assert_equal [ Rook::SiteProfile::Undetermined.new(code: nil, reason: "no site code", count: 1) ],
                 application.undetermined
  end

  def test_multiple_distinct_site_codes_are_undetermined
    profile = minimal_profile
    encounter = encounter_with_department("DEPT-FM").merge(
      "serviceType" => {
        "coding" => [
          { "system" => DEPARTMENT_SYSTEM, "code" => "DEPT-FM" },
          { "system" => DEPARTMENT_SYSTEM, "code" => "DEPT-OTHER" }
        ]
      }
    )
    application = profile.apply([ encounter ])
    result = application.resources.first

    assert_undetermined_extension(result, "multiple site codes")
    assert_equal [ Rook::SiteProfile::Undetermined.new(code: nil, reason: "multiple site codes", count: 1) ],
                 application.undetermined
  end

  def test_undetermined_strips_pre_existing_clinic_code_and_class
    profile = minimal_profile
    encounter = encounter_with_department("DEPT-XX", extras: {
      "class" => { "system" => ACT_SYSTEM, "code" => "AMB" },
      "type" => [ { "coding" => [ { "system" => CLINIC_SYSTEM, "code" => "99" } ] } ]
    })
    application = profile.apply([ encounter ])
    result = application.resources.first

    assert_nil result["class"]
    assert_empty clinic_codings(result)
    assert_undetermined_extension(result, "unmapped")
  end

  def test_determined_replaces_prior_ihs_clinic_coding_and_keeps_other_type_codings
    profile = minimal_profile
    other_system = "https://example.org/synthetic-site/other"
    encounter = encounter_with_department("DEPT-FM", extras: {
      "type" => [
        { "coding" => [ { "system" => CLINIC_SYSTEM, "code" => "99" } ] },
        { "coding" => [ { "system" => other_system, "code" => "X" } ] }
      ]
    })
    application = profile.apply([ encounter ])
    result = application.resources.first

    assert_equal 2, result["type"].size
    assert_empty(result["type"].flat_map { |c| c["coding"] || [] }.select { |coding| coding["system"] == CLINIC_SYSTEM && coding["code"] == "99" })
    assert_clinic_code(result, "01")
    assert result["type"].any? { |concept| (concept["coding"] || []).any? { |c| c["system"] == other_system } }
  end

  def test_site_department_coding_is_preserved
    profile = minimal_profile
    application = profile.apply([ encounter_with_department("DEPT-FM") ])
    coding = application.resources.first.dig("serviceType", "coding", 0)

    assert_equal DEPARTMENT_SYSTEM, coding["system"]
    assert_equal "DEPT-FM", coding["code"]
  end

  def test_meta_source_is_unchanged
    profile = minimal_profile
    encounter = encounter_with_department("DEPT-FM", extras: { "meta" => { "source" => "https://example.org/extract/1" } })
    application = profile.apply([ encounter ])

    assert_equal "https://example.org/extract/1", application.resources.first.dig("meta", "source")
  end

  def test_encounter_type_source_reads_type_codings
    profile = profile_with_source("encounter_type", "https://example.org/synthetic-site/encounter-type")
    encounter = {
      "resourceType" => "Encounter",
      "id" => "enc-et",
      "status" => "finished",
      "type" => [ { "coding" => [ { "system" => "https://example.org/synthetic-site/encounter-type", "code" => "DEPT-FM" } ] } ]
    }
    application = profile.apply([ encounter ])

    assert_clinic_code(application.resources.first, "01")
  end

  def test_location_source_reads_location_identifier
    profile = profile_with_source("location", "https://example.org/synthetic-site/location")
    encounter = {
      "resourceType" => "Encounter",
      "id" => "enc-loc",
      "status" => "finished",
      "location" => [
        { "location" => { "identifier" => { "system" => "https://example.org/synthetic-site/location", "value" => "DEPT-FM" } } }
      ]
    }
    application = profile.apply([ encounter ])

    assert_clinic_code(application.resources.first, "01")
  end

  def test_codings_in_other_systems_are_ignored_for_department_source
    profile = minimal_profile
    encounter = encounter_with_department("DEPT-FM").merge(
      "serviceType" => { "coding" => [ { "system" => "https://example.org/other", "code" => "DEPT-XX" } ] }
    )
    application = profile.apply([ encounter ])
    result = application.resources.first

    assert_undetermined_extension(result, "no site code")
  end

  def test_non_encounter_resources_pass_through_unchanged
    profile = minimal_profile
    patient = { "resourceType" => "Patient", "id" => "pt-0001", "gender" => "unknown" }
    application = profile.apply([ patient, encounter_with_department("DEPT-FM") ])

    assert_equal patient, application.resources.first
  end

  def test_resource_order_is_preserved
    profile = minimal_profile
    first = encounter_with_department("DEPT-FM", id: "enc-a")
    second = { "resourceType" => "Patient", "id" => "pt-0001" }
    third = encounter_with_department("DEPT-XX", id: "enc-b")
    application = profile.apply([ first, second, third ])

    assert_equal %w[enc-a pt-0001 enc-b], application.resources.map { |r| r["id"] }
  end

  def test_apply_does_not_mutate_input_resources
    profile = minimal_profile
    input = [ encounter_with_department("DEPT-FM") ]
    snapshot = deep_dup(input)

    profile.apply(input)

    assert_equal snapshot, input
  end

  def test_undetermined_list_aggregates_counts_and_sorts
    profile = minimal_profile
    resources = [
      encounter_with_department("DEPT-XX", id: "enc-1"),
      encounter_with_department("DEPT-XX", id: "enc-2"),
      encounter_with_department("DEPT-YY", id: "enc-3"),
      bare_encounter(id: "enc-4")
    ]
    application = profile.apply(resources)

    undetermined = application.undetermined
    assert undetermined.frozen?
    assert_equal [
      Rook::SiteProfile::Undetermined.new(code: nil, reason: "no site code", count: 1),
      Rook::SiteProfile::Undetermined.new(code: "DEPT-XX", reason: "unmapped", count: 2),
      Rook::SiteProfile::Undetermined.new(code: "DEPT-YY", reason: "unmapped", count: 1)
    ], undetermined
  end

  private

  def minimal_profile
    Rook::SiteProfile.new(
      "version" => "1",
      "clinic_map" => {
        "source" => "department",
        "system" => DEPARTMENT_SYSTEM,
        "entries" => [
          { "code" => "DEPT-FM", "ihs_clinic" => "01", "service_category" => "ambulatory" }
        ]
      }
    )
  end

  def profile_with_source(source, system)
    Rook::SiteProfile.new(
      "version" => "1",
      "clinic_map" => {
        "source" => source,
        "system" => system,
        "entries" => [
          { "code" => "DEPT-FM", "ihs_clinic" => "01", "service_category" => "ambulatory" }
        ]
      }
    )
  end

  def encounter_with_department(code, id: "enc-1", extras: {})
    {
      "resourceType" => "Encounter",
      "id" => id,
      "status" => "finished",
      "serviceType" => {
        "coding" => [ { "system" => DEPARTMENT_SYSTEM, "code" => code } ]
      },
      "subject" => { "reference" => "Patient/pt-0001" }
    }.merge(extras)
  end

  def bare_encounter(id: "enc-bare")
    {
      "resourceType" => "Encounter",
      "id" => id,
      "status" => "finished",
      "subject" => { "reference" => "Patient/pt-0001" }
    }
  end

  def clinic_codings(encounter)
    (encounter["type"] || []).flat_map { |concept| concept["coding"] || [] }
      .select { |coding| coding["system"] == CLINIC_SYSTEM }
  end

  def assert_clinic_code(encounter, code)
    codings = clinic_codings(encounter)
    assert_equal 1, codings.size
    assert_equal code, codings.first["code"]
    assert_equal CLINIC_SYSTEM, codings.first["system"]
  end

  def assert_class_code(encounter, code)
    assert_equal ACT_SYSTEM, encounter.dig("class", "system")
    assert_equal code, encounter.dig("class", "code")
  end

  def assert_provenance(encounter, version)
    prov = { "url" => PROV_EXT, "valueString" => version }
    clinic_ext = clinic_codings(encounter).flat_map { |c| c["extension"] || [] }
      .find { |ext| ext["url"] == PROV_EXT }
    class_ext = (encounter.dig("class", "extension") || []).find { |ext| ext["url"] == PROV_EXT }
    assert_equal prov, clinic_ext
    assert_equal prov, class_ext
  end

  def assert_undetermined_extension(encounter, reason)
    ext = (encounter["extension"] || []).find { |entry| entry["url"] == UNDET_EXT }
    assert ext, "expected undetermined extension"
    assert_equal reason, ext["valueString"]
  end

  def deep_dup(object)
    Marshal.load(Marshal.dump(object))
  end
end
