# frozen_string_literal: true

require "test_helper"
require "rook/site_profile"
require "rook/crs/population"
require "rook/crs/terminology"
require "yaml"
require "tempfile"

# Specifies rook#174: a site profile's +beneficiary+ section declares which
# site facts establish beneficiary status, and fails closed when they don't.
class Rook::SiteProfileBeneficiaryTest < Minitest::Test
  BEN_EXT = Rook::Crs::Terminology::IHS_BENEFICIARY_EXT
  SOURCE_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-beneficiary-source"
  UNDETERMINED_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-beneficiary-undetermined"
  BEN_CLASS_URL = "https://example.org/synthetic-site/registration/BEN_CLASS"
  OTHER_URL = "https://example.org/synthetic-site/registration/OTHER"
  DEPARTMENT_SYSTEM = "https://example.org/synthetic-site/department"

  REFERENCE_YAML = <<~YAML
    version: "1"
    clinic_map:
      source: department
      system: https://example.org/synthetic-site/department
      entries:
        - code: DEPT-FM
          ihs_clinic: "01"
          service_category: ambulatory
    beneficiary:
      rules:
        - name: BEN_CLASS
          source: registration_field
          url: https://example.org/synthetic-site/registration/BEN_CLASS
          values:
            "01": "01"
            "07": "07"
        - name: SITE-ROSTER
          source: roster
          entries:
            - patient: pt-0002
              classification: "02"
  YAML

  # -- Constants -----------------------------------------------------------

  def test_constants
    assert_equal SOURCE_EXT, Rook::SiteProfile::BENEFICIARY_SOURCE_EXT
    assert_equal UNDETERMINED_EXT, Rook::SiteProfile::BENEFICIARY_UNDETERMINED_EXT
    assert_equal "could not determine", Rook::SiteProfile::BENEFICIARY_STATUS_UNDETERMINED
  end

  def test_beneficiary_undetermined_row_shape
    row = Rook::SiteProfile::BeneficiaryUndetermined.new(reason: "no matching rule", count: 2)

    assert_equal "no matching rule", row.reason
    assert_equal 2, row.count
  end

  # -- Loading -------------------------------------------------------------

  def test_load_accepts_beneficiary_section
    profile = Rook::SiteProfile.load(write_profile_file(REFERENCE_YAML))

    assert_equal "1", profile.version
    assert_equal "department", profile.source
  end

  def test_new_accepts_beneficiary_section
    profile = Rook::SiteProfile.new(valid_hash)

    assert_equal "1", profile.version
  end

  # -- Decisions -------------------------------------------------------------

  def test_matching_registration_field_sets_beneficiary_01_with_source
    patient = apply_one(patient_with_field("01"))

    assert_equal [ "01" ], beneficiary_codes(patient)
    assert_equal [ [ "rule", "BEN_CLASS" ], [ "source", "registration_field" ], [ "version", "1" ] ],
                 source_pairs(patient)
    assert_nil undetermined_extension(patient)
  end

  def test_value_code_is_read_like_value_string
    patient = apply_one(patient_with_field("01", key: "valueCode"))

    assert_equal [ "01" ], beneficiary_codes(patient)
    assert_equal "BEN_CLASS", pair_value(source_pairs(patient), "rule")
  end

  def test_mapped_value_writes_its_classification
    patient = apply_one(patient_with_field("07"))

    assert_equal [ "07" ], beneficiary_codes(patient)
  end

  def test_unmapped_value_is_unreadable_naming_the_rule
    patient = apply_one(patient_with_field("99"))

    assert_empty beneficiary_codes(patient)
    assert_equal [
      [ "status", "could not determine" ], [ "reason", "unreadable fact" ],
      [ "rule", "BEN_CLASS" ], [ "version", "1" ]
    ], undetermined_pairs(patient)
  end

  def test_unmapped_value_is_unreadable_even_when_a_roster_rule_matches
    hash = valid_hash
    hash["beneficiary"]["rules"] = [
      field_rule("BEN_CLASS", "01" => "01"),
      roster_rule("SITE-ROSTER", "pt-0001" => "01")
    ]
    application = Rook::SiteProfile.new(hash).apply([ patient_with_field("ZZ") ])
    applied = application.resources.first

    assert_empty beneficiary_codes(applied)
    assert_nil source_extension(applied)
    assert_equal [
      [ "status", "could not determine" ], [ "reason", "unreadable fact" ],
      [ "rule", "BEN_CLASS" ], [ "version", "1" ]
    ], undetermined_pairs(applied)
    assert_equal [ row("unreadable fact", 1) ], application.beneficiary_undetermined
  end

  def test_absent_fact_still_matches_nothing_beside_a_roster_rule
    hash = valid_hash
    hash["beneficiary"]["rules"] = [
      field_rule("BEN_CLASS", "01" => "01"),
      roster_rule("SITE-ROSTER", "pt-0001" => "01")
    ]
    applied = Rook::SiteProfile.new(hash).apply([ patient_base("pt-0001") ]).resources.first

    assert_equal [ "01" ], beneficiary_codes(applied)
    assert_equal "SITE-ROSTER", pair_value(source_pairs(applied), "rule")
  end

  def test_missing_fact_is_no_matching_rule
    application = profile.apply([ patient_base("pt-0001") ])
    patient = application.resources.first

    assert_empty beneficiary_codes(patient)
    assert_nil source_extension(patient)
    assert_equal [ [ "status", "could not determine" ], [ "reason", "no matching rule" ], [ "version", "1" ] ],
                 undetermined_pairs(patient)
    assert_equal [ row("no matching rule", 1) ], application.beneficiary_undetermined
  end

  def test_extension_with_other_url_is_not_the_fact
    patient = patient_base("pt-0001").merge(
      "extension" => [ { "url" => OTHER_URL, "valueString" => "01" } ]
    )
    applied = apply_one(patient)

    assert_empty beneficiary_codes(applied)
    assert_equal "no matching rule", pair_value(undetermined_pairs(applied), "reason")
  end

  def test_lone_hash_extension_is_read_as_one_element_list
    patient = patient_base("pt-0001").merge(
      "extension" => { "url" => BEN_CLASS_URL, "valueString" => "01" }
    )
    applied = apply_one(patient)

    assert_equal [ "01" ], beneficiary_codes(applied)
    assert_equal "BEN_CLASS", pair_value(source_pairs(applied), "rule")
  end

  def test_roster_match_sets_its_classification
    applied = apply_one(patient_base("pt-0002"))

    assert_equal [ "02" ], beneficiary_codes(applied)
    assert_equal [ [ "rule", "SITE-ROSTER" ], [ "source", "roster" ], [ "version", "1" ] ],
                 source_pairs(applied)
  end

  def test_roster_does_not_match_non_string_id
    hash = valid_hash
    hash["beneficiary"]["rules"] = [ roster_rule("SITE-ROSTER", "pt-0001" => "02") ]
    patient = patient_base("pt-0001").merge("id" => :"pt-0001")
    applied = Rook::SiteProfile.new(hash).apply([ patient ]).resources.first

    assert_empty beneficiary_codes(applied)
    assert_equal "no matching rule", pair_value(undetermined_pairs(applied), "reason")
  end

  def test_rules_disagree_names_every_matched_rule_in_profile_order
    hash = valid_hash
    hash["beneficiary"]["rules"] = [
      field_rule("BEN_CLASS", "01" => "01"),
      roster_rule("SITE-ROSTER", "pt-0001" => "02")
    ]
    application = Rook::SiteProfile.new(hash).apply([ patient_with_field("01") ])
    applied = application.resources.first

    assert_empty beneficiary_codes(applied)
    assert_nil source_extension(applied)
    assert_equal [
      [ "status", "could not determine" ], [ "reason", "rules disagree" ],
      [ "rule", "BEN_CLASS" ], [ "rule", "SITE-ROSTER" ], [ "version", "1" ]
    ], undetermined_pairs(applied)
    assert_equal [ row("rules disagree", 1) ], application.beneficiary_undetermined
  end

  def test_agreeing_rules_are_sourced_to_the_first_in_profile_order
    hash = valid_hash
    hash["beneficiary"]["rules"] = [
      roster_rule("SITE-ROSTER", "pt-0001" => "01"),
      field_rule("BEN_CLASS", "01" => "01")
    ]
    applied = Rook::SiteProfile.new(hash).apply([ patient_with_field("01") ]).resources.first

    assert_equal [ "01" ], beneficiary_codes(applied)
    assert_equal [ [ "rule", "SITE-ROSTER" ], [ "source", "roster" ], [ "version", "1" ] ],
                 source_pairs(applied)
  end

  def test_duplicate_fact_extension_is_unreadable_even_when_another_rule_matches
    hash = valid_hash
    hash["beneficiary"]["rules"] = [
      roster_rule("SITE-ROSTER", "pt-0001" => "01"),
      field_rule("BEN_CLASS", "01" => "01")
    ]
    patient = patient_base("pt-0001").merge(
      "extension" => [
        { "url" => BEN_CLASS_URL, "valueString" => "01" },
        { "url" => BEN_CLASS_URL, "valueString" => "01" }
      ]
    )
    application = Rook::SiteProfile.new(hash).apply([ patient ])
    applied = application.resources.first

    assert_empty beneficiary_codes(applied)
    assert_equal [
      [ "status", "could not determine" ], [ "reason", "unreadable fact" ],
      [ "rule", "BEN_CLASS" ], [ "version", "1" ]
    ], undetermined_pairs(applied)
    assert_equal [ row("unreadable fact", 1) ], application.beneficiary_undetermined
  end

  def test_non_string_value_is_unreadable
    patient = patient_base("pt-0001").merge(
      "extension" => [ { "url" => BEN_CLASS_URL, "valueInteger" => 1 } ]
    )
    applied = apply_one(patient)

    assert_empty beneficiary_codes(applied)
    assert_equal "unreadable fact", pair_value(undetermined_pairs(applied), "reason")
    assert_equal [ "BEN_CLASS" ], pair_values(undetermined_pairs(applied), "rule")
  end

  def test_non_string_value_string_is_unreadable
    patient = patient_base("pt-0001").merge(
      "extension" => [ { "url" => BEN_CLASS_URL, "valueString" => 1 } ]
    )
    applied = apply_one(patient)

    assert_empty beneficiary_codes(applied)
    assert_equal "unreadable fact", pair_value(undetermined_pairs(applied), "reason")
  end

  def test_two_value_keys_are_unreadable_even_when_one_is_null
    [
      { "valueCode" => "01", "valueString" => nil },
      { "valueString" => "01", "valueCode" => nil },
      { "valueString" => "01", "valueCode" => "01" }
    ].each do |values|
      patient = patient_base("pt-0001").merge("extension" => [ { "url" => BEN_CLASS_URL }.merge(values) ])
      applied = apply_one(patient)

      assert_empty beneficiary_codes(applied), "expected no canonical fact for #{values.inspect}"
      assert_equal "unreadable fact", pair_value(undetermined_pairs(applied), "reason"),
                   "expected unreadable fact for #{values.inspect}"
      assert_equal [ "BEN_CLASS" ], pair_values(undetermined_pairs(applied), "rule")
    end
  end

  def test_non_list_non_hash_extension_makes_registration_field_rules_unreadable
    hash = valid_hash
    hash["beneficiary"]["rules"] = [
      field_rule("BEN_CLASS", "01" => "01"),
      roster_rule("SITE-ROSTER", "pt-0001" => "01"),
      field_rule("BEN_OTHER", "01" => "01").merge("url" => OTHER_URL)
    ]
    patient = patient_base("pt-0001").merge("extension" => "01")
    application = Rook::SiteProfile.new(hash).apply([ patient ])
    applied = application.resources.first

    assert_empty beneficiary_codes(applied)
    assert_nil source_extension(applied)
    assert_equal [
      [ "status", "could not determine" ], [ "reason", "unreadable fact" ],
      [ "rule", "BEN_CLASS" ], [ "rule", "BEN_OTHER" ], [ "version", "1" ]
    ], undetermined_pairs(applied)
    assert_equal [ row("unreadable fact", 1) ], application.beneficiary_undetermined
  end

  def test_non_list_non_hash_extension_changes_nothing_for_roster_only_rules
    hash = valid_hash
    hash["beneficiary"]["rules"] = [ roster_rule("SITE-ROSTER", "pt-0001" => "02") ]
    profile = Rook::SiteProfile.new(hash)

    determined = profile.apply([ patient_base("pt-0001").merge("extension" => "junk") ]).resources.first
    assert_equal [ "02" ], beneficiary_codes(determined)
    assert_equal "SITE-ROSTER", pair_value(source_pairs(determined), "rule")

    application = profile.apply([ patient_base("pt-0009").merge("extension" => "junk") ])
    undetermined = application.resources.first
    assert_empty beneficiary_codes(undetermined)
    assert_equal [ [ "status", "could not determine" ], [ "reason", "no matching rule" ], [ "version", "1" ] ],
                 undetermined_pairs(undetermined)
    assert_equal [ row("no matching rule", 1) ], application.beneficiary_undetermined
  end

  def test_absent_value_is_unreadable
    patient = patient_base("pt-0001").merge("extension" => [ { "url" => BEN_CLASS_URL } ])
    applied = apply_one(patient)

    assert_empty beneficiary_codes(applied)
    assert_equal "unreadable fact", pair_value(undetermined_pairs(applied), "reason")
  end

  # -- Writing -------------------------------------------------------------

  def test_undetermined_removes_pre_existing_01_and_stale_extensions
    patient = patient_base("pt-0001").merge(
      "extension" => [
        { "url" => BEN_EXT, "valueCode" => "01" },
        { "url" => SOURCE_EXT, "extension" => [ { "url" => "rule", "valueString" => "OLD" } ] },
        { "url" => UNDETERMINED_EXT, "extension" => [ { "url" => "reason", "valueString" => "old" } ] },
        { "url" => OTHER_URL, "valueString" => "kept" }
      ]
    )
    applied = apply_one(patient)

    assert_empty beneficiary_codes(applied)
    assert_nil source_extension(applied)
    assert_equal 1, extensions(applied).count { |ext| ext["url"] == UNDETERMINED_EXT }
    assert_equal "no matching rule", pair_value(undetermined_pairs(applied), "reason")
    assert_includes extensions(applied), { "url" => OTHER_URL, "valueString" => "kept" }
  end

  def test_determined_replaces_stale_fact_and_undetermined_marker
    patient = patient_with_field("01")
    patient["extension"] += [
      { "url" => BEN_EXT, "valueCode" => "02" },
      { "url" => UNDETERMINED_EXT, "extension" => [ { "url" => "reason", "valueString" => "old" } ] }
    ]
    applied = apply_one(patient)

    assert_equal [ "01" ], beneficiary_codes(applied)
    assert_equal 1, extensions(applied).count { |ext| ext["url"] == SOURCE_EXT }
    assert_nil undetermined_extension(applied)
  end

  def test_undetermined_never_writes_a_beneficiary_code
    [ patient_base("pt-0001"), patient_with_field("99") ].each do |patient|
      applied = apply_one(patient)

      refute extensions(applied).any? { |ext| ext["url"] == BEN_EXT },
             "expected no canonical beneficiary fact on #{applied.inspect}"
    end
  end

  def test_population_reader_cannot_see_01_after_undetermined_apply
    patient = patient_base("pt-0001").merge(
      "extension" => [ { "url" => BEN_EXT, "valueCode" => "01" } ]
    )
    applied = profile.apply([ patient ]).resources

    assert_nil Rook::Crs::Population.new(applied).record("pt-0001").beneficiary_class
  end

  def test_population_reader_sees_determined_classification
    applied = profile.apply([ patient_with_field("01") ]).resources

    assert_equal "01", Rook::Crs::Population.new(applied).record("pt-0001").beneficiary_class
  end

  def test_profile_without_beneficiary_section_leaves_patients_identical
    hash = valid_hash.except("beneficiary")
    patient = patient_base("pt-0001").merge(
      "extension" => [ { "url" => BEN_EXT, "valueCode" => "01" }, { "url" => BEN_CLASS_URL, "valueString" => "99" } ]
    )
    before = Marshal.dump(patient)
    application = Rook::SiteProfile.new(hash).apply([ patient ])

    assert_equal before, Marshal.dump(application.resources.first)
    assert_equal [], application.beneficiary_undetermined
    assert_predicate application.beneficiary_undetermined, :frozen?
  end

  def test_non_patient_resources_are_unchanged
    observation = {
      "resourceType" => "Observation", "id" => "obs-1",
      "extension" => [ { "url" => BEN_CLASS_URL, "valueString" => "01" } ]
    }
    before = Marshal.dump(observation)
    application = profile.apply([ observation ])

    assert_equal before, Marshal.dump(application.resources.first)
    assert_empty application.beneficiary_undetermined
  end

  def test_input_is_not_mutated
    patients = [ patient_with_field("01"), patient_base("pt-0003") ]
    before = Marshal.dump(patients)
    application = profile.apply(patients)

    assert_equal before, Marshal.dump(patients)
    refute_same patients.first, application.resources.first
  end

  def test_encounter_clinic_map_unchanged_alongside_beneficiary
    encounter = {
      "resourceType" => "Encounter", "id" => "enc-1", "status" => "finished",
      "serviceType" => { "coding" => [ { "system" => DEPARTMENT_SYSTEM, "code" => "DEPT-FM" } ] },
      "subject" => { "reference" => "Patient/pt-0001" }
    }
    application = profile.apply([ patient_with_field("01"), encounter ])
    applied = application.resources.last

    assert_equal "AMB", applied.dig("class", "code")
    assert_empty application.undetermined
  end

  # -- Report --------------------------------------------------------------

  def test_report_counts_by_reason_sorted
    hash = valid_hash
    hash["beneficiary"]["rules"] = [
      field_rule("BEN_CLASS", "01" => "01"),
      roster_rule("SITE-ROSTER", "pt-0004" => "02")
    ]
    duplicate = patient_base("pt-0005").merge(
      "extension" => [
        { "url" => BEN_CLASS_URL, "valueString" => "01" },
        { "url" => BEN_CLASS_URL, "valueString" => "01" }
      ]
    )
    patients = [
      patient_with_field("01", id: "pt-0001"),
      patient_base("pt-0002"),
      patient_base("pt-0003"),
      patient_with_field("01", id: "pt-0004"),
      duplicate
    ]
    report = Rook::SiteProfile.new(hash).apply(patients).beneficiary_undetermined

    assert_equal [
      row("no matching rule", 2),
      row("rules disagree", 1),
      row("unreadable fact", 1)
    ], report
    assert_predicate report, :frozen?
  end

  def test_report_empty_when_every_patient_is_determined
    application = profile.apply([ patient_with_field("01"), patient_base("pt-0002") ])

    assert_equal [], application.beneficiary_undetermined
    assert_predicate application.beneficiary_undetermined, :frozen?
  end

  def test_application_new_without_beneficiary_keyword
    application = Rook::SiteProfile::Application.new(version: "1", resources: [], undetermined: [].freeze)

    assert_equal "1", application.version
    assert_equal [], application.beneficiary_undetermined
    assert_predicate application.beneficiary_undetermined, :frozen?
  end

  # -- Validation ----------------------------------------------------------

  def test_rejects_beneficiary_not_a_mapping
    assert_invalid(with_beneficiary([]), "beneficiary")
  end

  def test_rejects_unknown_beneficiary_key
    assert_invalid(with_beneficiary("rules" => [ field_rule("BEN_CLASS", "01" => "01") ], "extra" => 1), "extra")
  end

  def test_rejects_missing_rules
    assert_invalid(with_beneficiary({}), "rules")
  end

  def test_rejects_rules_not_a_list
    assert_invalid(with_beneficiary("rules" => { "name" => "BEN_CLASS" }), "rules")
  end

  def test_rejects_empty_rules
    assert_invalid(with_beneficiary("rules" => []), "rules")
  end

  def test_rejects_rule_not_a_mapping
    assert_invalid(with_rules([ "BEN_CLASS" ]), "rule")
  end

  def test_rejects_missing_rule_name
    assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").except("name") ]), "name")
  end

  def test_rejects_non_token_rule_name
    assert_invalid(with_rules([ field_rule(" BEN_CLASS", "01" => "01") ]), "name")
    assert_invalid(with_rules([ field_rule("BEN​CLASS", "01" => "01") ]), "name")
    assert_invalid(with_rules([ field_rule("", "01" => "01") ]), "name")
  end

  def test_rejects_duplicate_rule_name
    error = assert_invalid(
      with_rules([ field_rule("BEN_CLASS", "01" => "01"), roster_rule("BEN_CLASS", "pt-0001" => "02") ]),
      "name"
    )
    assert_includes error.message, "BEN_CLASS"
  end

  def test_rejects_missing_or_unknown_source
    assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").except("source") ]), "source")
    assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").merge("source" => "guess") ]), "source")
  end

  def test_rejects_unknown_registration_field_rule_key
    assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").merge("entries" => []) ]), "entries")
  end

  def test_rejects_missing_url
    assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").except("url") ]), "url")
  end

  def test_rejects_bad_url
    [ "not a uri", "ftp://example.org/x", "https://", "https://example.org/a b", 7 ].each do |url|
      assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").merge("url" => url) ]), "url")
    end
  end

  def test_rejects_rule_url_the_profile_writes
    [
      Rook::Crs::Terminology::IHS_BENEFICIARY_EXT,
      Rook::SiteProfile::BENEFICIARY_SOURCE_EXT,
      Rook::SiteProfile::BENEFICIARY_UNDETERMINED_EXT
    ].each do |url|
      assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").merge("url" => url) ]), "url")
    end
  end

  def test_load_rejects_rule_url_the_profile_writes
    yaml = REFERENCE_YAML.sub(BEN_CLASS_URL, BEN_EXT)
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_profile_file(yaml))
    end
    assert_includes error.message, "url"
  end

  def test_accepts_urn_url
    rule = field_rule("BEN_CLASS", "01" => "01").merge("url" => "urn:example:synthetic-site:BEN_CLASS")

    assert_instance_of Rook::SiteProfile, Rook::SiteProfile.new(with_rules([ rule ]))
  end

  def test_rejects_missing_values
    assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").except("values") ]), "values")
  end

  def test_rejects_values_not_a_mapping_or_empty
    assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => "01").merge("values" => [ "01" ]) ]), "values")
    assert_invalid(with_rules([ field_rule("BEN_CLASS", {}) ]), "values")
  end

  def test_rejects_non_token_value_key
    assert_invalid(with_rules([ field_rule("BEN_CLASS", " 01" => "01") ]), "value")
    assert_invalid(with_rules([ field_rule("BEN_CLASS", 1 => "01") ]), "value")
  end

  def test_rejects_bad_classification_in_values
    [ 1, "1", "001", "AA", "0\uFF11", "01\n" ].each do |classification|
      assert_invalid(with_rules([ field_rule("BEN_CLASS", "01" => classification) ]), "classification")
    end
  end

  def test_unquoted_yaml_01_classification_is_refused
    yaml = REFERENCE_YAML.sub(%("01": "01"), %("01": 01))
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_profile_file(yaml))
    end
    assert_includes error.message, "classification"
  end

  def test_rejects_unknown_roster_rule_key
    assert_invalid(with_rules([ roster_rule("SITE-ROSTER", "pt-0001" => "02").merge("url" => BEN_CLASS_URL) ]), "url")
  end

  def test_rejects_missing_roster_entries
    assert_invalid(with_rules([ roster_rule("SITE-ROSTER", "pt-0001" => "02").except("entries") ]), "entries")
  end

  def test_rejects_empty_or_non_list_roster_entries
    assert_invalid(with_rules([ roster_rule("SITE-ROSTER", {}) ]), "entries")
    assert_invalid(
      with_rules([ roster_rule("SITE-ROSTER", "pt-0001" => "02").merge("entries" => { "patient" => "pt-0001" }) ]),
      "entries"
    )
  end

  def test_rejects_roster_entry_not_a_mapping
    assert_invalid(with_rules([ roster_rule("SITE-ROSTER", "pt-0001" => "02").merge("entries" => [ "pt-0001" ]) ]),
                   "entr")
  end

  def test_rejects_unknown_roster_entry_key
    rule = roster_rule("SITE-ROSTER", "pt-0001" => "02")
    rule["entries"].first["note"] = "x"
    assert_invalid(with_rules([ rule ]), "note")
  end

  def test_rejects_missing_roster_entry_fields
    rule = roster_rule("SITE-ROSTER", "pt-0001" => "02")
    rule["entries"].first.delete("patient")
    assert_invalid(with_rules([ rule ]), "patient")

    rule = roster_rule("SITE-ROSTER", "pt-0001" => "02")
    rule["entries"].first.delete("classification")
    assert_invalid(with_rules([ rule ]), "classification")
  end

  def test_rejects_non_token_roster_patient
    assert_invalid(with_rules([ roster_rule("SITE-ROSTER", " pt-0001" => "02") ]), "patient")
    assert_invalid(with_rules([ roster_rule("SITE-ROSTER", 1 => "02") ]), "patient")
  end

  def test_rejects_bad_roster_classification
    assert_invalid(with_rules([ roster_rule("SITE-ROSTER", "pt-0001" => 2) ]), "classification")
    assert_invalid(with_rules([ roster_rule("SITE-ROSTER", "pt-0001" => "2") ]), "classification")
  end

  def test_rejects_duplicate_roster_patient_within_a_rule
    rule = roster_rule("SITE-ROSTER", "pt-0001" => "02")
    rule["entries"] << { "patient" => "pt-0001", "classification" => "01" }
    error = assert_invalid(with_rules([ rule ]), "patient")
    assert_includes error.message, "pt-0001"
  end

  def test_same_patient_may_appear_in_two_roster_rules
    profile = Rook::SiteProfile.new(
      with_rules([ roster_rule("ROSTER-A", "pt-0001" => "01"), roster_rule("ROSTER-B", "pt-0001" => "01") ])
    )
    assert_instance_of Rook::SiteProfile, profile
  end

  def test_clinic_map_still_required_with_beneficiary
    assert_invalid(valid_hash.except("clinic_map"), "clinic_map")
  end

  private

  def profile
    @profile ||= Rook::SiteProfile.new(valid_hash)
  end

  def valid_hash
    YAML.safe_load(REFERENCE_YAML, permitted_classes: [], aliases: false)
  end

  def with_beneficiary(section)
    valid_hash.merge("beneficiary" => section)
  end

  def with_rules(rules)
    with_beneficiary("rules" => rules)
  end

  def field_rule(name, values)
    { "name" => name, "source" => "registration_field", "url" => BEN_CLASS_URL, "values" => values }
  end

  def roster_rule(name, entries)
    {
      "name" => name,
      "source" => "roster",
      "entries" => entries.map { |patient, classification| { "patient" => patient, "classification" => classification } }
    }
  end

  def patient_base(id)
    { "resourceType" => "Patient", "id" => id, "birthDate" => "1980-01-01" }
  end

  def patient_with_field(value, id: "pt-0001", key: "valueString")
    patient_base(id).merge("extension" => [ { "url" => BEN_CLASS_URL, key => value } ])
  end

  def apply_one(patient)
    profile.apply([ patient ]).resources.first
  end

  def extensions(resource)
    ext = resource["extension"]
    ext = [ ext ] if ext.is_a?(Hash)
    Array(ext).grep(Hash)
  end

  def beneficiary_codes(resource)
    extensions(resource).select { |ext| ext["url"] == BEN_EXT }.map { |ext| ext["valueCode"] }
  end

  def source_extension(resource)
    extensions(resource).find { |ext| ext["url"] == SOURCE_EXT }
  end

  def undetermined_extension(resource)
    extensions(resource).find { |ext| ext["url"] == UNDETERMINED_EXT }
  end

  def source_pairs(resource)
    sub_pairs(source_extension(resource))
  end

  def undetermined_pairs(resource)
    sub_pairs(undetermined_extension(resource))
  end

  def sub_pairs(extension)
    return nil unless extension

    extension.fetch("extension").map { |sub| [ sub["url"], sub["valueString"] ] }
  end

  def pair_value(pairs, key)
    Array(pairs).find { |k, _| k == key }&.last
  end

  def pair_values(pairs, key)
    Array(pairs).select { |k, _| k == key }.map(&:last)
  end

  def row(reason, count)
    Rook::SiteProfile::BeneficiaryUndetermined.new(reason: reason, count: count)
  end

  def assert_invalid(hash, field)
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.new(hash) }
    assert_includes error.message, field
    error
  end

  def write_profile_file(yaml)
    file = Tempfile.new([ "site-profile-beneficiary", ".yml" ])
    file.write(yaml)
    file.close
    file.path
  end
end
