# frozen_string_literal: true

require "test_helper"
require "date"
require "tempfile"

class Rook::SiteProfileRound1Test < Minitest::Test
  DEPARTMENT = "https://example.org/synthetic-site/department"
  LOCATION = "https://example.org/synthetic-site/location"
  ENCOUNTER_TYPE = "https://example.org/synthetic-site/encounter-type"
  OTHER = "https://example.org/synthetic-site/other"
  VISIT_KIND = "https://example.org/synthetic-site/visit-kind"
  ACT = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  CLINIC = Rook::Crs::Terminology::CLINIC_CODE_SYSTEM
  UNDET = "https://terminology.lakeraven.com/StructureDefinition/site-profile-undetermined"
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  READING = { date: Date.new(2025, 6, 1), systolic: 128, diastolic: 78 }.freeze

  def test_applied_clinic_30_is_excluded_like_a_canonical_encounter
    canonical = bp_bundle("pt-canon", canonical_encounter("30"))
    control = bp_bundle("pt-control", canonical_encounter("01"))
    department = department_profile.apply(bp_bundle("pt-dept", department_encounter)).resources
    typed = encounter_type_profile.apply(bp_bundle("pt-et", encounter_type_encounter)).resources

    canonical_readings = bp_readings(canonical, "pt-canon")
    assert_empty canonical_readings
    assert_equal canonical_readings, bp_readings(department, "pt-dept")
    assert_equal canonical_readings, bp_readings(typed, "pt-et")
    assert_equal [ READING ], bp_readings(control, "pt-control")

    dept = department.find { |resource| resource["resourceType"] == "Encounter" }
    et = typed.find { |resource| resource["resourceType"] == "Encounter" }
    assert_clinic_prepended(dept, "OUTPT")
    assert_clinic_prepended(et, "ET-ER")
  end

  def test_unreadable_code_fails_closed_when_a_sibling_would_map
    profile = department_profile
    encounter = encounter_with_codings([
      { "system" => DEPARTMENT, "code" => "DEPT-ER" },
      { "system" => DEPARTMENT, "code" => 30 }
    ])
    application = profile.apply([ encounter ])

    assert_unreadable application
    assert_nil clinic_code(application.resources.first)
  end

  def test_missing_code_in_the_profile_system_fails_closed
    profile = department_profile
    encounter = encounter_with_codings([
      { "system" => DEPARTMENT, "code" => "DEPT-ER" },
      { "system" => DEPARTMENT }
    ])
    application = profile.apply([ encounter ])

    assert_unreadable application
  end

  def test_lone_non_string_code_is_unreadable_site_code
    profile = department_profile
    application = profile.apply([ encounter_with_codings([ { "system" => DEPARTMENT, "code" => 1 } ]) ])

    assert_unreadable application
  end

  def test_non_string_code_in_another_system_is_ignored
    profile = department_profile
    encounter = encounter_with_codings([
      { "system" => OTHER, "code" => 1 },
      { "system" => DEPARTMENT, "code" => "DEPT-ER" }
    ])
    result = profile.apply([ encounter ]).resources.first

    assert_equal "30", clinic_code(result)
    assert_nil undetermined_reason(result)
  end

  def test_unreadable_location_value_fails_closed_despite_a_sibling
    profile = location_profile
    [ { "system" => LOCATION, "value" => nil }, { "system" => LOCATION, "value" => 30 } ].each do |identifier|
      locations = [
        { "location" => { "identifier" => { "system" => LOCATION, "value" => "DEPT-ER" } } },
        { "location" => { "identifier" => identifier } }
      ]
      application = profile.apply([ encounter_with_locations(locations) ])

      assert_unreadable application
    end
  end

  def test_absent_location_value_fails_closed
    profile = location_profile
    locations = [
      { "location" => { "identifier" => { "system" => LOCATION, "value" => "DEPT-ER" } } },
      { "location" => { "identifier" => { "system" => LOCATION } } }
    ]
    application = profile.apply([ encounter_with_locations(locations) ])

    assert_unreadable application
  end

  def test_location_identifier_in_another_system_is_ignored
    profile = location_profile
    locations = [
      { "location" => { "identifier" => { "system" => OTHER, "value" => "DEPT-ER" } } }
    ]
    result = profile.apply([ encounter_with_locations(locations) ]).resources.first

    assert_equal "no site code", undetermined_reason(result)
  end

  def test_location_entry_without_an_identifier_is_ignored
    profile = location_profile
    locations = [
      { "location" => { "display" => "Front desk" } },
      "not-a-location",
      { "location" => { "identifier" => { "system" => LOCATION, "value" => "DEPT-ER" } } }
    ]
    result = profile.apply([ encounter_with_locations(locations) ]).resources.first

    assert_equal "30", clinic_code(result)
    assert_nil undetermined_reason(result)
  end

  def test_encounter_type_reads_a_site_code_on_a_later_concept
    profile = encounter_type_profile
    encounter = {
      "resourceType" => "Encounter",
      "id" => "enc-et-later",
      "status" => "finished",
      "type" => [
        { "coding" => [ { "system" => OTHER, "code" => "DEPT-ER" } ] },
        { "coding" => [ { "system" => ENCOUNTER_TYPE, "code" => "ET-ER" } ] }
      ]
    }
    result = profile.apply([ encounter ]).resources.first

    assert_equal "30", clinic_code(result)
    assert_equal CLINIC, result.dig("type", 0, "coding", 0, "system")
  end

  def test_unreadable_code_on_a_later_type_concept_fails_closed
    profile = encounter_type_profile
    encounter = {
      "resourceType" => "Encounter",
      "id" => "enc-et-bad",
      "status" => "finished",
      "type" => [
        { "coding" => [ { "system" => ENCOUNTER_TYPE, "code" => "ET-ER" } ] },
        { "coding" => [ { "system" => ENCOUNTER_TYPE, "code" => 1 } ] }
      ]
    }
    application = profile.apply([ encounter ])

    assert_unreadable application
    assert_nil clinic_code(application.resources.first)
  end

  def test_multiple_site_codes_strip_class_and_ihs_clinic
    profile = department_profile
    encounter = encounter_with_codings(
      [
        { "system" => DEPARTMENT, "code" => "DEPT-ER" },
        { "system" => DEPARTMENT, "code" => "DEPT-OTHER" }
      ],
      extras: prior_class_and_clinic
    )
    result = profile.apply([ encounter ]).resources.first

    assert_equal "multiple site codes", undetermined_reason(result)
    assert_nil result["class"]
    assert_nil clinic_code(result)
  end

  def test_in_hospital_strips_class_and_ihs_clinic
    profile = profile_for("department", DEPARTMENT, [
      entry("DEPT-IH", clinic: "05", category: "in-hospital")
    ])
    encounter = encounter_with_codings(
      [ { "system" => DEPARTMENT, "code" => "DEPT-IH" } ],
      extras: prior_class_and_clinic
    )
    result = profile.apply([ encounter ]).resources.first

    assert_equal "no canonical service category", undetermined_reason(result)
    assert_nil result["class"]
    assert_nil clinic_code(result)
  end

  def test_duplicate_ihs_clinic_key_is_rejected
    yaml = <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-ER
            ihs_clinic: "01"
            ihs_clinic: "30"
            service_category: ambulatory
    YAML
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_yaml(yaml))
    end

    assert_includes error.message, "duplicate key"
    assert_includes error.message, "ihs_clinic"
  end

  def test_duplicate_nested_source_key_is_rejected
    yaml = <<~YAML
      version: "1"
      clinic_map:
        source: department
        source: location
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-ER
            ihs_clinic: "30"
            service_category: ambulatory
    YAML
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_yaml(yaml))
    end

    assert_includes error.message, "duplicate key"
    assert_includes error.message, "source"
  end

  def test_multiple_yaml_documents_are_rejected
    yaml = "#{profile_yaml}---\nversion: \"2\"\n"
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_yaml(yaml))
    end

    assert_includes error.message, "more than one document"
  end

  def test_yaml_alias_under_a_valid_key_is_rejected
    yaml = <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-ER
            ihs_clinic: &clinic "30"
            service_category: ambulatory
          - code: DEPT-CARD
            ihs_clinic: *clinic
            service_category: ambulatory
    YAML
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_yaml(yaml))
    end

    refute_empty error.message
  end

  def test_system_uri_with_interior_whitespace_is_rejected
    hash = profile_hash("department", DEPARTMENT, [ entry("DEPT-ER") ])
    hash["clinic_map"]["system"] = "https://example.org/synthetic site/department"

    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.new(hash)
    end
    assert_includes error.message, "system"
  end

  def test_ihs_clinic_with_newline_or_lowercase_is_rejected
    [ "01\n", "ab" ].each do |clinic|
      hash = profile_hash("department", DEPARTMENT, [ entry("DEPT-ER", clinic: clinic) ])
      error = assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.new(hash) }
      assert_includes error.message, "ihs_clinic"
    end

    yaml = <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-ER
            ihs_clinic: "01\\n"
            service_category: ambulatory
    YAML
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_yaml(yaml))
    end
    assert_includes error.message, "ihs_clinic"
  end

  def test_determined_class_replaces_the_prior_class_hash
    encounter = encounter_with_codings(
      [ { "system" => DEPARTMENT, "code" => "DEPT-ER" } ],
      extras: {
        "class" => { "system" => ACT, "code" => "IMP", "display" => "old", "extra" => "stray" }
      }
    )
    result = department_profile.apply([ encounter ]).resources.first

    assert_equal %w[code extension system], result["class"].keys.sort
    assert_equal "AMB", result["class"]["code"]
    refute result["class"].key?("display")
    refute result["class"].key?("extra")
  end

  def test_corrected_profile_removes_the_undetermined_extension
    loose = profile_for("department", DEPARTMENT, [ entry("DEPT-FM", clinic: "01") ])
    encounter = encounter_with_codings(
      [ { "system" => DEPARTMENT, "code" => "DEPT-ER" } ],
      extras: {
        "extension" => [ { "url" => OTHER, "valueString" => "keep" } ],
        "class" => { "system" => ACT, "code" => "IMP", "display" => "old" },
        "type" => [ { "coding" => [ { "system" => CLINIC, "code" => "99" } ] } ]
      }
    )
    first = loose.apply([ encounter ]).resources.first
    assert_equal "unmapped", undetermined_reason(first)

    result = department_profile.apply([ first ]).resources.first

    assert_equal "30", clinic_code(result)
    assert_equal "AMB", result.dig("class", "code")
    assert_nil undetermined_reason(result)
    assert_equal [ { "url" => OTHER, "valueString" => "keep" } ], result["extension"]
    assert_equal "unmapped", undetermined_reason(first)
  end

  def test_applying_twice_replaces_the_undetermined_extension
    profile = department_profile
    encounter = bare_encounter.merge(
      "extension" => [ { "url" => OTHER, "valueString" => "keep" } ]
    )
    once = profile.apply([ encounter ]).resources.first
    twice = profile.apply([ once ]).resources.first
    undetermined = twice["extension"].select { |entry| entry["url"] == UNDET }

    assert_equal 1, undetermined.size
    assert_equal "no site code", undetermined[0]["valueString"]
    assert twice["extension"].any? { |entry| entry["url"] == OTHER && entry["valueString"] == "keep" }
    assert_equal "no site code", undetermined_reason(once)
  end

  def test_applying_determined_twice_keeps_one_clinic_concept
    profile = department_profile
    once = profile.apply([ encounter_with_codings([ { "system" => DEPARTMENT, "code" => "DEPT-ER" } ]) ]).resources.first
    twice = profile.apply([ once ]).resources.first

    assert_equal [ "30" ], clinic_codes(twice)
    assert_equal "AMB", twice.dig("class", "code")
    assert_nil undetermined_reason(twice)
    assert_equal [ "30" ], clinic_codes(once)
  end

  def test_load_nil_integer_and_nul_path_raise_invalid_profile_error
    [ nil, 3, "site-profile\0.yml" ].each do |path|
      assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.load(path) }
    end
  end

  def test_load_rejects_a_profile_larger_than_one_mib
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_yaml("x" * (1024 * 1024 + 1)))
    end

    assert_includes error.message, "profile is larger than 1 MiB"
  end

  def test_load_turns_deep_nesting_into_invalid_profile_error
    yaml = "#{"{a: " * 8000}1#{"}" * 8000}\n"
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_yaml(yaml))
    end

    assert_includes error.message, "stack level too deep"
  end

  def test_apply_requires_an_array
    profile = department_profile

    [ nil, { "resourceType" => "Encounter" }, "DEPT-ER" ].each do |resources|
      assert_raises(ArgumentError) { profile.apply(resources) }
    end
  end

  private

  def department_profile
    profile_for("department", DEPARTMENT, [ entry("DEPT-ER", clinic: "30") ])
  end

  def location_profile
    profile_for("location", LOCATION, [ entry("DEPT-ER", clinic: "30") ])
  end

  def encounter_type_profile
    profile_for("encounter_type", ENCOUNTER_TYPE, [ entry("ET-ER", clinic: "30") ])
  end

  def profile_for(source, system, entries)
    Rook::SiteProfile.new(profile_hash(source, system, entries))
  end

  def profile_hash(source, system, entries)
    {
      "version" => "1",
      "clinic_map" => {
        "source" => source,
        "system" => system,
        "entries" => entries
      }
    }
  end

  def entry(code, clinic: "30", category: "ambulatory")
    { "code" => code, "ihs_clinic" => clinic, "service_category" => category }
  end

  def profile_yaml
    <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-ER
            ihs_clinic: "30"
            service_category: ambulatory
    YAML
  end

  def bare_encounter
    {
      "resourceType" => "Encounter",
      "id" => "enc-round1",
      "status" => "finished",
      "subject" => { "reference" => "Patient/pt-0001" }
    }
  end

  def encounter_with_codings(codings, extras: {})
    bare_encounter.merge("serviceType" => { "coding" => codings }).merge(extras)
  end

  def encounter_with_locations(locations)
    bare_encounter.merge("location" => locations)
  end

  def prior_class_and_clinic
    {
      "class" => { "system" => ACT, "code" => "IMP", "display" => "old" },
      "type" => [ { "coding" => [ { "system" => CLINIC, "code" => "99" } ] } ]
    }
  end

  def canonical_encounter(clinic)
    {
      "resourceType" => "Encounter",
      "class" => { "system" => ACT, "code" => "AMB" },
      "type" => [ { "coding" => [ { "system" => CLINIC, "code" => clinic } ] } ]
    }
  end

  def department_encounter
    {
      "resourceType" => "Encounter",
      "serviceType" => { "coding" => [ { "system" => DEPARTMENT, "code" => "DEPT-ER" } ] },
      "type" => [ { "coding" => [ { "system" => VISIT_KIND, "code" => "OUTPT" } ] } ]
    }
  end

  def encounter_type_encounter
    {
      "resourceType" => "Encounter",
      "type" => [ { "coding" => [ { "system" => ENCOUNTER_TYPE, "code" => "ET-ER" } ] } ]
    }
  end

  def bp_bundle(patient_id, encounter)
    encounter = encounter.merge(
      "id" => "enc-#{patient_id}",
      "status" => "finished",
      "subject" => { "reference" => "Patient/#{patient_id}" }
    )
    [
      { "resourceType" => "Patient", "id" => patient_id, "birthDate" => "1980-01-01" },
      encounter,
      bp_observation(patient_id, encounter["id"])
    ]
  end

  def bp_observation(patient_id, encounter_id)
    {
      "resourceType" => "Observation",
      "id" => "bp-#{patient_id}",
      "status" => "final",
      "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::LOINC, "code" => "85354-9" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "encounter" => { "reference" => "Encounter/#{encounter_id}" },
      "effectiveDateTime" => "2025-06-01",
      "component" => [
        {
          "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::LOINC, "code" => "8480-6" } ] },
          "valueQuantity" => { "value" => 128 }
        },
        {
          "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::LOINC, "code" => "8462-4" } ] },
          "valueQuantity" => { "value" => 78 }
        }
      ]
    }
  end

  def bp_readings(resources, patient_id)
    Rook::Crs::Population.new(resources).record(patient_id).last_day_bps(PERIOD)
  end

  def assert_clinic_prepended(encounter, kept_code)
    assert_equal "AMB", encounter.dig("class", "code")
    assert_equal CLINIC, encounter.dig("type", 0, "coding", 0, "system")
    assert_equal "30", encounter.dig("type", 0, "coding", 0, "code")
    assert_equal kept_code, encounter.dig("type", 1, "coding", 0, "code")
  end

  def assert_unreadable(application)
    assert_equal "unreadable site code", undetermined_reason(application.resources.first)
    assert_equal [
      Rook::SiteProfile::Undetermined.new(code: nil, reason: "unreadable site code", count: 1)
    ], application.undetermined
  end

  def clinic_code(encounter)
    clinic_codes(encounter).first
  end

  def clinic_codes(encounter)
    Array(encounter["type"]).flat_map { |concept| concept.is_a?(Hash) ? Array(concept["coding"]) : [] }
      .select { |coding| coding.is_a?(Hash) && coding["system"] == CLINIC }
      .map { |coding| coding["code"] }
  end

  def undetermined_reason(encounter)
    ext = Array(encounter["extension"]).find { |entry| entry.is_a?(Hash) && entry["url"] == UNDET }
    ext && ext["valueString"]
  end

  def write_yaml(yaml)
    file = Tempfile.new([ "site-profile-round1", ".yml" ])
    file.binmode
    file.write(yaml)
    file.close
    @yaml_files ||= []
    @yaml_files << file
    file.path
  end
end
