# frozen_string_literal: true

require "test_helper"
require "date"
require "tempfile"
require "yaml"
require "rook/site_profile"
require "rook/crs/terminology"
require "rook/crs/population"

# rook#175: the site profile's GPRA community section and the community fact
# applying it writes on each Patient. Synthetic data only: invented community
# names and ZIPs in the 999xx range.
class Rook::SiteProfileCommunitiesTest < Minitest::Test
  GPRA_EXT = Rook::Crs::Terminology::GPRA_COMMUNITY_EXT
  COMMUNITY_EXT = "https://terminology.lakeraven.com/StructureDefinition/site-profile-gpra-community"
  UNDETERMINED = "could not determine"

  PROFILE_YAML = <<~YAML
    version: "7"
    clinic_map:
      source: department
      system: https://example.org/synthetic-site/department
      entries:
        - code: DEPT-FM
          ihs_clinic: "01"
          service_category: ambulatory
    communities:
      - name: Example Creek
        zips: ["99901", "99902"]
      - name: Example Ridge
        zips: ["99903"]
  YAML

  # -- Loading and the reader ---------------------------------------------

  def test_community_extension_constant
    assert_equal COMMUNITY_EXT, Rook::SiteProfile::COMMUNITY_EXTENSION
  end

  def test_load_reads_communities_in_profile_order
    profile = Rook::SiteProfile.load(write_profile_file(PROFILE_YAML))
    communities = profile.communities

    assert_predicate communities, :frozen?
    assert_equal [ "Example Creek", "Example Ridge" ], communities.map(&:name)
    assert_equal [ %w[99901 99902], %w[99903] ], communities.map(&:zips)
    communities.each do |community|
      assert_predicate community.name, :frozen?
      assert_predicate community.zips, :frozen?
      community.zips.each { |zip| assert_predicate zip, :frozen? }
    end
  end

  def test_profile_without_communities_has_an_empty_frozen_list
    profile = Rook::SiteProfile.new(base_hash)

    assert_equal [], profile.communities
    assert_predicate profile.communities, :frozen?
  end

  def test_reader_does_not_alias_the_callers_strings
    hash = hash_with_communities({ "name" => +"Example Creek", "zips" => [ +"99901" ] })
    profile = Rook::SiteProfile.new(hash)
    hash["communities"][0]["name"] << "X"
    hash["communities"][0]["zips"][0] << "9"

    assert_equal "Example Creek", profile.communities.first.name
    assert_equal "99901", profile.communities.first.zips.first
  end

  def test_same_zip_in_two_communities_loads
    profile = Rook::SiteProfile.new(hash_with_communities(
      { "name" => "Example Creek", "zips" => [ "99901" ] },
      { "name" => "Example Ridge", "zips" => [ "99901" ] }
    ))

    assert_equal [ "Example Creek", "Example Ridge" ], profile.communities.map(&:name)
  end

  def test_clinic_map_is_still_required_with_communities
    hash = hash_with_communities.except("clinic_map")
    assert_invalid_profile(hash, field: "clinic_map")
  end

  # -- Load refusals --------------------------------------------------------

  def test_rejects_communities_that_is_not_a_list
    assert_invalid_profile(base_hash.merge("communities" => { "name" => "Example Creek" }), field: "communities")
    assert_invalid_profile(base_hash.merge("communities" => "Example Creek"), field: "communities")
    assert_invalid_profile(base_hash.merge("communities" => nil), field: "communities")
  end

  def test_rejects_an_empty_communities_list
    assert_invalid_profile(base_hash.merge("communities" => []), field: "communities")
  end

  def test_rejects_a_community_entry_that_is_not_a_mapping
    assert_invalid_profile(base_hash.merge("communities" => [ "Example Creek" ]), field: "communit")
  end

  def test_rejects_an_unknown_community_key
    entry = { "name" => "Example Creek", "zips" => [ "99901" ], "city" => "Example Creek" }
    assert_invalid_profile(hash_with_communities(entry), field: "city")
  end

  def test_rejects_missing_name
    assert_invalid_profile(hash_with_communities({ "zips" => [ "99901" ] }), field: "name")
  end

  def test_rejects_empty_or_non_string_name
    [ "", 7, nil, [ "Example Creek" ] ].each do |name|
      assert_invalid_profile(hash_with_communities({ "name" => name, "zips" => [ "99901" ] }), field: "name")
    end
  end

  def test_rejects_name_with_edge_whitespace
    [ " Example Creek", "Example Creek ", "Example Creek\n" ].each do |name|
      assert_invalid_profile(hash_with_communities({ "name" => name, "zips" => [ "99901" ] }), field: "name")
    end
  end

  def test_rejects_name_with_invisible_character
    [ "Example​Creek", "Example\u0007Creek", "ExampleㅤCreek" ].each do |name|
      assert_invalid_profile(hash_with_communities({ "name" => name, "zips" => [ "99901" ] }), field: "name")
    end
  end

  def test_rejects_duplicate_name
    hash = hash_with_communities(
      { "name" => "Example Creek", "zips" => [ "99901" ] },
      { "name" => "Example Creek", "zips" => [ "99902" ] }
    )
    assert_invalid_profile(hash, field: "name")
  end

  def test_rejects_missing_or_empty_or_non_list_zips
    [ nil, [], "99901", { "zip" => "99901" } ].each do |zips|
      entry = { "name" => "Example Creek" }
      entry["zips"] = zips unless zips.nil?
      assert_invalid_profile(hash_with_communities(entry), field: "zips")
    end
  end

  def test_rejects_a_zip_that_is_not_five_ascii_digits
    [ "9990", "999012", "99901-1234", 99_901, " 99901", "99901 ", "9990a", "９９９０１", nil ].each do |zip|
      hash = hash_with_communities({ "name" => "Example Creek", "zips" => [ zip ] })
      assert_invalid_profile(hash, field: "zip")
    end
  end

  def test_rejects_a_zip_repeated_within_one_community
    hash = hash_with_communities({ "name" => "Example Creek", "zips" => [ "99901", "99901" ] })
    assert_invalid_profile(hash, field: "zip")
  end

  def test_load_refusal_is_invalid_profile_error_naming_the_field
    yaml = PROFILE_YAML.sub(%(zips: ["99903"]), %(zips: [99903]))
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_profile_file(yaml))
    end
    assert_includes error.message, "zip"
  end

  # -- Apply outcomes -------------------------------------------------------

  def test_matching_home_zip_determines_the_community
    application = profile.apply([ patient(address: [ address("99901", use: "home") ]) ])

    assert_determined(application.resources.first, "Example Creek", "7")
    assert_empty application.community_undetermined
  end

  def test_address_without_use_counts_as_residence
    application = profile.apply([ patient(address: [ address("99903") ]) ])

    assert_determined(application.resources.first, "Example Ridge", "7")
  end

  def test_temp_address_counts_as_residence
    application = profile.apply([ patient(address: [ address("99902", use: "temp") ]) ])

    assert_determined(application.resources.first, "Example Creek", "7")
  end

  def test_zip_plus_four_uses_the_first_five_digits
    application = profile.apply([ patient(address: [ address("99901-1234") ]) ])

    assert_determined(application.resources.first, "Example Creek", "7")
  end

  def test_lone_hash_address_is_one_address
    application = profile.apply([ patient(address: address("99903", use: "home")) ])

    assert_determined(application.resources.first, "Example Ridge", "7")
  end

  def test_home_address_wins_over_a_work_address_in_another_community
    addresses = [ address("99901", use: "home"), address("99903", use: "work") ]
    application = profile.apply([ patient(address: addresses) ])

    assert_determined(application.resources.first, "Example Creek", "7")
  end

  %w[work billing old].each do |use|
    define_method(:"test_#{use}_address_alone_is_no_address") do
      application = profile.apply([ patient(address: [ address("99901", use: use) ]) ])

      assert_undetermined(application.resources.first, "no address")
    end
  end

  def test_absent_address_is_no_address
    application = profile.apply([ patient ])

    assert_undetermined(application.resources.first, "no address")
  end

  def test_empty_address_list_is_no_address
    application = profile.apply([ patient(address: []) ])

    assert_undetermined(application.resources.first, "no address")
  end

  def test_address_of_the_wrong_shape_is_unreadable
    [ "99901", 99_901, true ].each do |shape|
      application = profile.apply([ patient(address: shape) ])

      assert_undetermined(application.resources.first, "unreadable address")
    end
  end

  def test_address_entry_that_is_not_a_hash_is_unreadable
    application = profile.apply([ patient(address: [ address("99901"), "99901" ]) ])

    assert_undetermined(application.resources.first, "unreadable address")
  end

  def test_non_string_use_is_unreadable
    application = profile.apply([ patient(address: [ address("99901").merge("use" => 1) ]) ])

    assert_undetermined(application.resources.first, "unreadable address")
  end

  def test_non_string_or_malformed_postal_code_is_unreadable
    [ 99_901, "9990", "99901-12", "999011234", " 99901", "ABCDE" ].each do |postal_code|
      residence = { "use" => "home", "postalCode" => postal_code }
      application = profile.apply([ patient(address: [ residence ]) ])

      assert_undetermined(application.resources.first, "unreadable address")
    end
  end

  def test_unreadable_wins_over_a_matching_sibling
    addresses = [ address("99901"), address("9990X", use: "temp") ]
    application = profile.apply([ patient(address: addresses) ])

    assert_undetermined(application.resources.first, "unreadable address")
  end

  def test_residence_address_without_postal_code_is_no_zip
    residence = { "use" => "home", "city" => "Example Creek", "state" => "ZZ" }
    application = profile.apply([ patient(address: [ residence ]) ])

    assert_undetermined(application.resources.first, "no ZIP")
  end

  def test_missing_zip_wins_over_a_matching_sibling
    addresses = [ address("99901"), { "use" => "temp", "city" => "Example Ridge" } ]
    application = profile.apply([ patient(address: addresses) ])

    assert_undetermined(application.resources.first, "no ZIP")
  end

  def test_zip_listed_under_two_communities_is_multiple
    application = ambiguous_profile.apply([ patient(address: [ address("99901") ]) ])

    assert_undetermined(application.resources.first, "multiple communities",
                        candidates: [ "Example Creek", "Example Ridge" ])
  end

  def test_two_home_addresses_in_different_communities_is_multiple
    addresses = [ address("99903", use: "home"), address("99901", use: "home") ]
    application = profile.apply([ patient(address: addresses) ])

    assert_undetermined(application.resources.first, "multiple communities",
                        candidates: [ "Example Creek", "Example Ridge" ])
  end

  def test_two_residence_addresses_in_the_same_community_is_determined
    addresses = [ address("99901", use: "home"), address("99902", use: "temp") ]
    application = profile.apply([ patient(address: addresses) ])

    assert_determined(application.resources.first, "Example Creek", "7")
  end

  def test_unmatched_zip_is_undetermined
    application = profile.apply([ patient(address: [ address("99999") ]) ])

    assert_undetermined(application.resources.first, "unmatched ZIP")
  end

  def test_one_matched_and_one_unmatched_residence_is_unmatched_zip
    addresses = [ address("99901", use: "home"), address("99999", use: "temp") ]
    application = profile.apply([ patient(address: addresses) ])

    assert_undetermined(application.resources.first, "unmatched ZIP")
  end

  def test_multiple_wins_over_unmatched
    addresses = [ address("99901"), address("99903"), address("99999") ]
    application = profile.apply([ patient(address: addresses) ])

    assert_undetermined(application.resources.first, "multiple communities",
                        candidates: [ "Example Creek", "Example Ridge" ])
  end

  # -- Prior facts, re-apply, and the input ---------------------------------

  def test_undetermined_removes_a_prior_true_community_fact
    prior = [ { "url" => GPRA_EXT, "valueBoolean" => true } ]
    application = profile.apply([ patient(extension: prior) ])
    applied = application.resources.first

    assert_undetermined(applied, "no address")
    assert_empty extensions(applied, GPRA_EXT)
  end

  def test_determined_replaces_a_prior_false_community_fact
    prior = [ { "url" => GPRA_EXT, "valueBoolean" => false }, { "url" => GPRA_EXT, "valueBoolean" => false } ]
    application = profile.apply([ patient(address: [ address("99901") ], extension: prior) ])

    assert_determined(application.resources.first, "Example Creek", "7")
  end

  def test_determined_replaces_a_prior_undetermined_community_extension
    first = profile.apply([ patient(address: [ address("99999") ]) ]).resources.first
    first["address"] = [ address("99901") ]
    applied = profile.apply([ first ]).resources.first

    assert_determined(applied, "Example Creek", "7")
  end

  def test_reapplying_a_determined_output_does_not_stack
    once = profile.apply([ patient(address: [ address("99901") ]) ]).resources
    twice = profile.apply(once).resources

    assert_equal once, twice
    assert_determined(twice.first, "Example Creek", "7")
  end

  def test_reapplying_an_undetermined_output_does_not_stack
    once = ambiguous_profile.apply([ patient(address: [ address("99901") ]) ]).resources
    twice = ambiguous_profile.apply(once).resources

    assert_equal once, twice
    assert_undetermined(twice.first, "multiple communities", candidates: [ "Example Creek", "Example Ridge" ])
  end

  def test_unrelated_extensions_are_kept_in_order
    other_a = { "url" => "https://example.org/synthetic/ext-a", "valueString" => "a" }
    other_b = { "url" => "https://example.org/synthetic/ext-b", "valueCode" => "b" }
    prior = [ other_a, { "url" => GPRA_EXT, "valueBoolean" => true }, other_b ]

    determined = profile.apply([ patient(address: [ address("99901") ], extension: prior) ]).resources.first
    undetermined = profile.apply([ patient(extension: prior) ]).resources.first

    [ determined, undetermined ].each do |applied|
      others = applied["extension"].reject { |ext| [ GPRA_EXT, COMMUNITY_EXT ].include?(ext["url"]) }
      assert_equal [ other_a, other_b ], others
    end
  end

  def test_input_is_not_mutated
    input = [
      patient(id: "pt-1", address: [ address("99901") ], extension: [ { "url" => GPRA_EXT, "valueBoolean" => false } ]),
      patient(id: "pt-2")
    ]
    snapshot = Marshal.load(Marshal.dump(input))
    application = profile.apply(input)

    assert_equal snapshot, input
    refute_same input.first, application.resources.first
  end

  def test_profile_without_communities_leaves_patients_untouched
    input = [
      patient(id: "pt-1", address: [ address("99901") ]),
      patient(id: "pt-2", extension: [ { "url" => GPRA_EXT, "valueBoolean" => true } ])
    ]
    application = Rook::SiteProfile.new(base_hash).apply(input)

    assert_equal input, application.resources
    application.resources.zip(input).each { |applied, original| refute_same original, applied }
    assert_empty application.community_undetermined
    assert_predicate application.community_undetermined, :frozen?
  end

  def test_non_patient_resources_are_not_given_a_community
    observation = { "resourceType" => "Observation", "id" => "obs-1", "address" => [ address("99901") ] }
    application = profile.apply([ observation ])

    assert_equal observation, application.resources.first
    assert_empty application.community_undetermined
  end

  def test_encounter_behaviour_is_kept_alongside_communities
    encounter = {
      "resourceType" => "Encounter",
      "id" => "enc-1",
      "status" => "finished",
      "serviceType" => {
        "coding" => [ { "system" => "https://example.org/synthetic-site/department", "code" => "DEPT-XX" } ]
      },
      "subject" => { "reference" => "Patient/pt-1" }
    }
    application = profile.apply([ patient(id: "pt-1"), encounter ])

    assert_equal [ Rook::SiteProfile::Undetermined.new(code: "DEPT-XX", reason: "unmapped", count: 1) ],
                 application.undetermined
    assert_equal [ Rook::SiteProfile::CommunityUndetermined.new(reason: "no address", communities: [], count: 1) ],
                 application.community_undetermined
  end

  # -- Counting ---------------------------------------------------------------

  def test_community_undetermined_rows_and_counts
    input = [
      patient(id: "pt-1"),
      patient(id: "pt-2", address: []),
      patient(id: "pt-3", address: [ address("99901"), address("99903") ]),
      patient(id: "pt-4", address: [ address("99901") ])
    ]
    application = profile.apply(input)
    rows = application.community_undetermined

    assert_predicate rows, :frozen?
    assert_equal [
      Rook::SiteProfile::CommunityUndetermined.new(
        reason: "multiple communities", communities: [ "Example Creek", "Example Ridge" ], count: 1
      ),
      Rook::SiteProfile::CommunityUndetermined.new(reason: "no address", communities: [], count: 2)
    ], rows
    rows.each { |row| assert_predicate row.communities, :frozen? }
    assert_empty application.undetermined
  end

  def test_community_undetermined_groups_by_reason_and_communities
    three = hash_with_communities(
      { "name" => "Example Creek", "zips" => [ "99901" ] },
      { "name" => "Example Ridge", "zips" => [ "99901", "99902" ] },
      { "name" => "Example Bend", "zips" => [ "99902" ] }
    )
    input = [
      patient(id: "pt-1", address: [ address("99901") ]),
      patient(id: "pt-2", address: [ address("99902") ]),
      patient(id: "pt-3", address: [ address("99901-0001") ]),
      patient(id: "pt-4", address: [ address("99999") ]),
      patient(id: "pt-5", address: [ { "use" => "home" } ]),
      patient(id: "pt-6", address: 5)
    ]
    rows = Rook::SiteProfile.new(three).apply(input).community_undetermined

    assert_equal [
      [ "multiple communities", [ "Example Bend", "Example Ridge" ], 1 ],
      [ "multiple communities", [ "Example Creek", "Example Ridge" ], 2 ],
      [ "no ZIP", [], 1 ],
      [ "unmatched ZIP", [], 1 ],
      [ "unreadable address", [], 1 ]
    ], rows.map { |row| [ row.reason, row.communities, row.count ] }
  end

  def test_community_undetermined_is_empty_when_every_patient_is_determined
    application = profile.apply([ patient(id: "pt-1", address: [ address("99901") ]),
                                  patient(id: "pt-2", address: [ address("99903") ]) ])

    assert_empty application.community_undetermined
    assert_predicate application.community_undetermined, :frozen?
  end

  def test_counts_carry_no_patient_address_zip_or_id
    input = [ patient(id: "pt-secret-1", address: [ address("99998") ]) ]
    application = profile.apply(input)
    dump = application.community_undetermined.inspect + application.undetermined.inspect

    refute_includes dump, "99998"
    refute_includes dump, "pt-secret-1"
  end

  # -- The CRS User Population reads the fact --------------------------------

  def test_determined_fact_satisfies_the_user_population_community_check
    period = Date.new(2026, 1, 1)..Date.new(2026, 12, 31)
    applied = profile.apply([ population_patient(address("99901")) ]).resources
    crs = Rook::Crs::Population.new(applied + [ qualifying_encounter ])

    assert crs.record("pt-up").user_population?(period)
  end

  def test_undetermined_patient_is_not_placed_in_the_user_population
    period = Date.new(2026, 1, 1)..Date.new(2026, 12, 31)
    prior = { "url" => GPRA_EXT, "valueBoolean" => true }
    seed = population_patient(address("99999"))
    seed["extension"] << prior
    applied = profile.apply([ seed ]).resources
    crs = Rook::Crs::Population.new(applied + [ qualifying_encounter ])

    refute crs.record("pt-up").user_population?(period)
  end

  private

  def profile
    Rook::SiteProfile.new(YAML.safe_load(PROFILE_YAML, permitted_classes: [], aliases: false))
  end

  def ambiguous_profile
    Rook::SiteProfile.new(hash_with_communities(
      { "name" => "Example Ridge", "zips" => [ "99901" ] },
      { "name" => "Example Creek", "zips" => [ "99901" ] }
    ))
  end

  def base_hash
    YAML.safe_load(PROFILE_YAML, permitted_classes: [], aliases: false).except("communities")
  end

  def hash_with_communities(*entries)
    entries = [ { "name" => "Example Creek", "zips" => [ "99901" ] } ] if entries.empty?
    base_hash.merge("communities" => entries)
  end

  def patient(id: "pt-1", address: :absent, extension: nil)
    resource = { "resourceType" => "Patient", "id" => id }
    resource["address"] = address unless address == :absent
    resource["extension"] = extension if extension
    resource
  end

  def address(zip, use: nil)
    entry = { "line" => [ "1 Synthetic Way" ], "city" => "Example Town", "state" => "ZZ", "postalCode" => zip }
    entry["use"] = use if use
    entry
  end

  def population_patient(residence)
    patient(id: "pt-up", address: [ residence ], extension: [
      { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => "01" }
    ]).merge("birthDate" => "1980-01-01")
  end

  def qualifying_encounter
    {
      "resourceType" => "Encounter",
      "id" => "enc-up",
      "status" => "finished",
      "class" => { "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode", "code" => "AMB" },
      "period" => { "start" => "2026-03-01" },
      "subject" => { "reference" => "Patient/pt-up" }
    }
  end

  def extensions(resource, url)
    Array(resource["extension"]).select { |ext| ext.is_a?(Hash) && ext["url"] == url }
  end

  def assert_determined(resource, name, version)
    gpra = extensions(resource, GPRA_EXT)
    assert_equal [ { "url" => GPRA_EXT, "valueBoolean" => true } ], gpra

    community = extensions(resource, COMMUNITY_EXT)
    assert_equal 1, community.size, "expected exactly one community extension"
    refute community.first.keys.any? { |key| key.start_with?("value") }, "community extension must be complex"
    assert_equal [
      { "url" => "community", "valueString" => name },
      { "url" => "source", "valueString" => version }
    ], community.first["extension"]
  end

  def assert_undetermined(resource, reason, candidates: [], version: "7")
    assert_empty extensions(resource, GPRA_EXT), "an undetermined patient must carry no GPRA community fact"

    community = extensions(resource, COMMUNITY_EXT)
    assert_equal 1, community.size, "expected exactly one community extension"
    expected = [
      { "url" => "status", "valueString" => UNDETERMINED },
      { "url" => "reason", "valueString" => reason }
    ]
    candidates.each { |candidate| expected << { "url" => "candidate", "valueString" => candidate } }
    expected << { "url" => "source", "valueString" => version }
    assert_equal expected, community.first["extension"]
  end

  def assert_invalid_profile(hash, field:)
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.new(hash) }
    # communities is a known top-level key; the refusal is about its content.
    refute_includes error.message, %(unknown profile key "communities")
    assert_includes error.message, field
  end

  def write_profile_file(yaml)
    file = Tempfile.new([ "site-profile-communities", ".yml" ])
    file.write(yaml)
    file.close
    file.path
  end
end
