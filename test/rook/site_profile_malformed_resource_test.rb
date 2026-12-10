# frozen_string_literal: true

require "test_helper"
require "rook/site_profile"
require "rook/crs/terminology"

class Rook::SiteProfileMalformedResourceTest < Minitest::Test
  DEPARTMENT_SYSTEM = "https://example.org/synthetic-site/department"
  LOCATION_SYSTEM = "https://example.org/synthetic-site/location"
  ENCOUNTER_TYPE_SYSTEM = "https://example.org/synthetic-site/encounter-type"
  CLINIC_SYSTEM = Rook::Crs::Terminology::CLINIC_CODE_SYSTEM
  OTHER_EXT = "https://example.org/synthetic-site/other"
  UNDET_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-undetermined"

  def test_repeated_department_code_maps_once
    application = profile.apply([ encounter_with_codings([ "DEPT-FM", "DEPT-FM" ]) ])

    assert_equal "01", clinic_code(application.resources.first)
    assert_empty application.undetermined
  end

  def test_malformed_service_type_is_no_site_code
    encounter = bare_encounter.merge("serviceType" => "not-a-hash")
    application = profile.apply([ encounter ])

    assert_equal "no site code", undetermined_reason(application.resources.first)
  end

  def test_coding_not_an_array_is_no_site_code
    encounter = bare_encounter.merge("serviceType" => { "coding" => { "system" => DEPARTMENT_SYSTEM, "code" => "DEPT-FM" } })
    application = profile.apply([ encounter ])

    assert_equal "no site code", undetermined_reason(application.resources.first)
  end

  def test_non_string_code_in_the_profile_system_is_unreadable
    encounter = bare_encounter.merge(
      "serviceType" => { "coding" => [ { "system" => DEPARTMENT_SYSTEM, "code" => 1 } ] }
    )
    application = profile.apply([ encounter ])

    assert_equal "unreadable site code", undetermined_reason(application.resources.first)
    assert_equal [
      Rook::SiteProfile::Undetermined.new(code: nil, reason: "unreadable site code", count: 1)
    ], application.undetermined
  end

  def test_blank_site_code_is_unmapped
    encounter = bare_encounter.merge(
      "serviceType" => { "coding" => [ { "system" => DEPARTMENT_SYSTEM, "code" => "" } ] }
    )
    application = profile.apply([ encounter ])

    assert_equal [ Rook::SiteProfile::Undetermined.new(code: "", reason: "unmapped", count: 1) ],
                 application.undetermined
  end

  def test_mapped_department_replaces_a_malformed_type
    encounter = encounter_with_codings([ "DEPT-FM" ]).merge("type" => "not-an-array")
    application = profile.apply([ encounter ])
    result = application.resources.first

    assert_equal "01", clinic_code(result)
    assert_equal "AMB", result.dig("class", "code")
  end

  def test_strip_removes_only_well_formed_clinic_codings
    encounter = bare_encounter.merge(
      "class" => { "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode", "code" => "IMP" },
      "type" => [
        "not-a-concept",
        { "coding" => "not-an-array" },
        { "text" => "kept" },
        {
          "coding" => [
            "not-a-coding",
            { "system" => CLINIC_SYSTEM, "code" => "99" },
            { "system" => OTHER_EXT, "code" => "X" }
          ]
        }
      ]
    )
    result = profile.apply([ encounter ]).resources.first

    assert_nil result["class"]
    assert_equal "not-a-concept", result["type"][0]
    assert_equal "not-an-array", result["type"][1]["coding"]
    assert_equal "kept", result["type"][2]["text"]
    kept = result["type"][3]["coding"]
    assert_equal [ "not-a-coding", { "system" => OTHER_EXT, "code" => "X" } ], kept
    assert_equal "no site code", undetermined_reason(result)
  end

  def test_existing_extension_is_kept_when_undetermined
    encounter = bare_encounter.merge(
      "extension" => [ { "url" => OTHER_EXT, "valueString" => "keep" } ]
    )
    extensions = profile.apply([ encounter ]).resources.first["extension"]

    assert_equal OTHER_EXT, extensions[0]["url"]
    assert_equal UNDET_EXT, extensions[1]["url"]
  end

  def test_apply_result_does_not_share_structure_with_input
    input = [ encounter_with_codings([ "DEPT-FM" ]) ]
    result = profile.apply(input).resources.first
    result["serviceType"]["coding"][0]["code"] = "CHANGED"
    result["status"] << "x"

    assert_equal "DEPT-FM", input[0]["serviceType"]["coding"][0]["code"]
    assert_equal "finished", input[0]["status"]
    refute_same input[0], result
  end

  def test_non_hash_resource_passes_through
    application = profile.apply([ "not-a-resource", bare_encounter ])

    assert_equal "not-a-resource", application.resources.first
    assert_equal "no site code", undetermined_reason(application.resources.last)
  end

  def test_location_source_skips_malformed_entries_and_maps_the_identifier
    location_profile = profile_with_source("location", LOCATION_SYSTEM)
    encounter = bare_encounter.merge(
      "location" => [
        "not-a-location",
        { "location" => "not-a-reference" },
        { "location" => { "identifier" => "not-an-identifier" } },
        { "location" => { "identifier" => { "system" => LOCATION_SYSTEM, "value" => "DEPT-FM" } } }
      ]
    )
    result = location_profile.apply([ encounter ]).resources.first

    assert_equal "01", clinic_code(result)
  end

  def test_two_location_identifiers_are_multiple_site_codes
    location_profile = profile_with_source("location", LOCATION_SYSTEM)
    encounter = bare_encounter.merge(
      "location" => [
        { "location" => { "identifier" => { "system" => LOCATION_SYSTEM, "value" => "DEPT-FM" } } },
        { "location" => { "identifier" => { "system" => LOCATION_SYSTEM, "value" => "DEPT-OTHER" } } }
      ]
    )
    application = location_profile.apply([ encounter ])

    assert_equal [ Rook::SiteProfile::Undetermined.new(code: nil, reason: "multiple site codes", count: 1) ],
                 application.undetermined
  end

  def test_encounter_type_coding_not_an_array_is_no_site_code
    type_profile = profile_with_source("encounter_type", ENCOUNTER_TYPE_SYSTEM)
    encounter = bare_encounter.merge(
      "type" => [ { "coding" => { "system" => ENCOUNTER_TYPE_SYSTEM, "code" => "DEPT-FM" } } ]
    )
    application = type_profile.apply([ encounter ])

    assert_equal "no site code", undetermined_reason(application.resources.first)
  end

  def test_in_hospital_strips_a_preexisting_imp_class
    hash = profile_hash
    hash["clinic_map"]["entries"] << {
      "code" => "DEPT-IH", "ihs_clinic" => "05", "service_category" => "in-hospital"
    }
    site = Rook::SiteProfile.new(hash)
    encounter = encounter_with_codings([ "DEPT-IH" ]).merge(
      "class" => { "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode", "code" => "IMP" }
    )
    result = site.apply([ encounter ]).resources.first

    assert_nil result["class"]
    assert_nil clinic_code(result)
    assert_equal "no canonical service category", undetermined_reason(result)
  end

  private

  def profile
    @profile ||= Rook::SiteProfile.new(profile_hash)
  end

  def profile_with_source(source, system)
    hash = profile_hash
    hash["clinic_map"]["source"] = source
    hash["clinic_map"]["system"] = system
    Rook::SiteProfile.new(hash)
  end

  def profile_hash
    {
      "version" => "1",
      "clinic_map" => {
        "source" => "department",
        "system" => DEPARTMENT_SYSTEM,
        "entries" => [
          { "code" => "DEPT-FM", "ihs_clinic" => "01", "service_category" => "ambulatory" }
        ]
      }
    }
  end

  def bare_encounter
    {
      "resourceType" => "Encounter",
      "id" => "enc-m",
      "status" => "finished",
      "subject" => { "reference" => "Patient/pt-0001" }
    }
  end

  def encounter_with_codings(codes)
    bare_encounter.merge(
      "serviceType" => {
        "coding" => codes.map { |code| { "system" => DEPARTMENT_SYSTEM, "code" => code } }
      }
    )
  end

  def clinic_code(encounter)
    codings = (encounter["type"] || []).flat_map do |concept|
      next [] unless concept.is_a?(Hash)
      next [] unless concept["coding"].is_a?(Array)

      concept["coding"]
    end
    match = codings.find { |coding| coding.is_a?(Hash) && coding["system"] == CLINIC_SYSTEM }
    match && match["code"]
  end

  def undetermined_reason(encounter)
    ext = (encounter["extension"] || []).find { |entry| entry.is_a?(Hash) && entry["url"] == UNDET_EXT }
    ext && ext["valueString"]
  end
end
