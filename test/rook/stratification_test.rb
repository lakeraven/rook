# frozen_string_literal: true

require "test_helper"

# rook#133: AI/AN stratification. Loaded defensively so a missing file fails
# each test on the missing constant instead of aborting the whole run.
begin
  require "rook/stratification"
rescue LoadError
  nil
end

# Race and tribal-affiliation strata are read from US Core extensions on a
# FHIR Patient (String-keyed Hash). AI/AN alone and AI/AN in combination are
# separate strata; nothing is ever folded into "other" or "multiracial".
class Rook::StratificationTest < Minitest::Test
  # Literal URLs/systems so fixtures do not depend on the constants under test.
  RACE_URL = "http://hl7.org/fhir/us/core/StructureDefinition/us-core-race"
  TRIBAL_URL = "http://hl7.org/fhir/us/core/StructureDefinition/us-core-tribal-affiliation"
  OMB = "urn:oid:2.16.840.1.113883.6.238"
  TRIBAL_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-TribalEntityUS"
  NULL_FLAVOR = "http://terminology.hl7.org/CodeSystem/v3-NullFlavor"
  V3_RACE = "http://terminology.hl7.org/CodeSystem/v3-Race"

  StratPatient = Struct.new(:id, :keys, :fhir_patient, :site, keyword_init: true)

  def strat
    Rook::Stratification
  end

  # -- constants -------------------------------------------------------------

  def test_stratifier_codes_and_systems
    assert_equal "race-aian", strat::RACE_AIAN
    assert_equal "tribal-affiliation", strat::TRIBAL_AFFILIATION
    assert_equal "site", strat::SITE
    assert_equal %w[aian-alone aian-in-combination not-aian unknown], strat::RACE_AIAN_STRATA
    assert_predicate strat::RACE_AIAN_STRATA, :frozen?
    assert_equal "not-recorded", strat::NOT_RECORDED
    assert_equal RACE_URL, strat::US_CORE_RACE
    assert_equal TRIBAL_URL, strat::US_CORE_TRIBAL_AFFILIATION
    assert_equal OMB, strat::OMB_RACE_SYSTEM
    assert_equal TRIBAL_SYSTEM, strat::TRIBAL_ENTITY_SYSTEM
    assert_equal "1002-5", strat::AIAN
    assert_equal %w[1002-5 2028-9 2054-5 2076-8 2106-3], strat::OMB_RACE_CATEGORIES
    assert_predicate strat::OMB_RACE_CATEGORIES, :frozen?
  end

  def test_race_strata_never_include_other_or_multiracial
    refute_includes strat::RACE_AIAN_STRATA, "other"
    refute_includes strat::RACE_AIAN_STRATA, "multiracial"
  end

  # -- race_aian_stratum -----------------------------------------------------

  def test_aian_alone_when_only_omb_race_is_1002_5
    assert_equal "aian-alone", strat.race_aian_stratum(patient(race_ext("1002-5")))
  end

  def test_aian_in_combination_when_1002_5_plus_another_omb_category
    assert_equal "aian-in-combination",
      strat.race_aian_stratum(patient(race_ext("1002-5", "2106-3")))
  end

  def test_multiracial_aian_patient_is_in_combination_not_other
    stratum = strat.race_aian_stratum(patient(race_ext("1002-5", "2054-5", "2106-3")))

    assert_equal "aian-in-combination", stratum
    refute_includes %w[other multiracial], stratum
  end

  def test_not_aian_when_omb_categories_exclude_1002_5
    assert_equal "not-aian", strat.race_aian_stratum(patient(race_ext("2106-3")))
    assert_equal "not-aian", strat.race_aian_stratum(patient(race_ext("2054-5", "2028-9")))
  end

  def test_unknown_when_no_race_recorded
    assert_equal "unknown", strat.race_aian_stratum(patient)
    assert_equal "unknown", strat.race_aian_stratum({ "resourceType" => "Patient", "id" => "x" })
  end

  def test_every_race_extension_is_read
    hash = patient(race_ext("2106-3"), race_ext("1002-5"))

    assert_equal "aian-in-combination", strat.race_aian_stratum(hash)
  end

  def test_aian_repeated_in_two_race_extensions_is_still_alone
    hash = patient(race_ext("1002-5"), race_ext("1002-5"))

    assert_equal "aian-alone", strat.race_aian_stratum(hash)
  end

  def test_null_flavor_unk_only_is_unknown
    ext = { "url" => RACE_URL, "extension" => [
      { "url" => "ombCategory", "valueCoding" => { "system" => NULL_FLAVOR, "code" => "UNK" } }
    ] }
    asku = { "url" => RACE_URL, "extension" => [
      { "url" => "ombCategory", "valueCoding" => { "system" => NULL_FLAVOR, "code" => "ASKU" } }
    ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
    assert_equal "unknown", strat.race_aian_stratum(patient(asku))
  end

  def test_null_flavor_beside_aian_does_not_make_combination
    ext = race_ext("1002-5")
    ext["extension"] << { "url" => "ombCategory", "valueCoding" => { "system" => NULL_FLAVOR, "code" => "UNK" } }

    assert_equal "aian-alone", strat.race_aian_stratum(patient(ext))
  end

  def test_wrong_system_coding_is_unreadable_and_fails_closed
    ext = { "url" => RACE_URL, "extension" => [
      { "url" => "ombCategory", "valueCoding" => { "system" => "urn:example:not-omb", "code" => "1002-5" } }
    ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))

    # The unreadable coding could be AI/AN, so a readable 2106-3 beside it
    # cannot claim not-aian.
    ext["extension"] << omb("2106-3")
    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_omb_race_systems_are_the_oid_and_the_hl7_canonical_url
    assert_equal [ OMB, V3_RACE ], strat::OMB_RACE_SYSTEMS
    assert_predicate strat::OMB_RACE_SYSTEMS, :frozen?
  end

  def test_aian_alone_under_the_v3_race_url
    ext = { "url" => RACE_URL, "extension" => [ coded("ombCategory", V3_RACE, "1002-5") ] }

    assert_equal "aian-alone", strat.race_aian_stratum(patient(ext))
  end

  def test_aian_in_combination_across_v3_race_url_and_oid
    ext = { "url" => RACE_URL, "extension" => [ coded("ombCategory", V3_RACE, "1002-5"), omb("2106-3") ] }

    assert_equal "aian-in-combination", strat.race_aian_stratum(patient(ext))
  end

  def test_code_outside_omb_categories_alone_is_unknown
    ext = { "url" => RACE_URL, "extension" => [ omb("2131-1") ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  # -- unreadable ombCategory entries fail closed ----------------------------

  def test_aian_plus_another_category_under_an_unknown_system_is_in_combination
    ext = { "url" => RACE_URL, "extension" => [ omb("1002-5"), coded("ombCategory", "http://example.org", "2106-3") ] }

    assert_equal "aian-in-combination", strat.race_aian_stratum(patient(ext))
  end

  def test_aian_plus_a_code_outside_the_omb_categories_is_in_combination
    ext = { "url" => RACE_URL, "extension" => [ omb("1002-5"), omb("2131-1") ] }

    assert_equal "aian-in-combination", strat.race_aian_stratum(patient(ext))
  end

  def test_readable_white_plus_aian_under_an_unknown_system_is_unknown
    ext = { "url" => RACE_URL, "extension" => [ omb("2106-3"), coded("ombCategory", "http://example.org", "1002-5") ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_readable_white_plus_a_coding_without_system_is_unknown
    ext = { "url" => RACE_URL, "extension" => [
      omb("2106-3"), { "url" => "ombCategory", "valueCoding" => { "code" => "1002-5" } }
    ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_aian_plus_null_flavor_unk_stays_alone
    ext = { "url" => RACE_URL, "extension" => [ omb("1002-5"), coded("ombCategory", NULL_FLAVOR, "UNK") ] }

    assert_equal "aian-alone", strat.race_aian_stratum(patient(ext))
  end

  def test_white_plus_null_flavor_asku_is_not_aian
    ext = { "url" => RACE_URL, "extension" => [ omb("2106-3"), coded("ombCategory", NULL_FLAVOR, "ASKU") ] }

    assert_equal "not-aian", strat.race_aian_stratum(patient(ext))
  end

  # -- an ombCategory whose valueCoding is not a Hash is unreadable ----------

  def test_non_hash_value_coding_beside_aian_is_unreadable_and_makes_combination
    ext = { "url" => RACE_URL, "extension" => [ omb("1002-5"), { "url" => "ombCategory", "valueCoding" => "2106-3" } ] }

    assert_equal "aian-in-combination", strat.race_aian_stratum(patient(ext))
  end

  def test_white_plus_value_coding_array_holding_aian_is_unknown
    ext = { "url" => RACE_URL, "extension" => [
      omb("2106-3"), { "url" => "ombCategory", "valueCoding" => [ { "system" => OMB, "code" => "1002-5" } ] }
    ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_white_plus_value_coding_string_is_unknown
    ext = { "url" => RACE_URL, "extension" => [ omb("2106-3"), { "url" => "ombCategory", "valueCoding" => "1002-5" } ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_white_plus_omb_category_without_value_coding_is_unknown
    ext = { "url" => RACE_URL, "extension" => [ omb("2106-3"), { "url" => "ombCategory" } ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_white_plus_nil_value_coding_is_unknown
    ext = { "url" => RACE_URL, "extension" => [ omb("2106-3"), { "url" => "ombCategory", "valueCoding" => nil } ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_aian_plus_value_coding_array_is_in_combination
    ext = { "url" => RACE_URL, "extension" => [
      omb("1002-5"), { "url" => "ombCategory", "valueCoding" => [ { "system" => OMB, "code" => "2106-3" } ] }
    ] }

    assert_equal "aian-in-combination", strat.race_aian_stratum(patient(ext))
  end

  def test_lone_omb_category_with_value_string_is_unknown_and_does_not_raise
    ext = { "url" => RACE_URL, "extension" => [ { "url" => "ombCategory", "valueString" => "1002-5" } ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_white_plus_omb_category_with_value_string_is_unknown
    ext = { "url" => RACE_URL, "extension" => [ omb("2106-3"), { "url" => "ombCategory", "valueString" => "1002-5" } ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(ext))
  end

  def test_non_hash_entries_and_non_array_extension_are_still_skipped
    skipped_entries = { "url" => RACE_URL, "extension" => [ "nope", nil, 7, omb("2106-3") ] }
    non_array = { "url" => RACE_URL, "extension" => "nope" }

    assert_equal "not-aian", strat.race_aian_stratum(patient(skipped_entries))
    assert_equal "not-aian", strat.race_aian_stratum(patient(non_array, race_ext("2106-3")))
  end

  def test_detailed_and_text_sub_extensions_are_ignored
    ext = { "url" => RACE_URL, "extension" => [
      omb("1002-5"),
      { "url" => "detailed", "valueCoding" => { "system" => OMB, "code" => "2106-3" } },
      { "url" => "text", "valueString" => "Synthetic race text" }
    ] }

    assert_equal "aian-alone", strat.race_aian_stratum(patient(ext))
  end

  def test_race_codes_in_other_extension_urls_are_ignored
    other = { "url" => "urn:example:not-race", "extension" => [ omb("1002-5") ] }

    assert_equal "unknown", strat.race_aian_stratum(patient(other))
  end

  def test_malformed_race_shapes_do_not_raise
    malformed = [
      { "resourceType" => "Patient", "id" => "m1", "extension" => "not-an-array" },
      { "resourceType" => "Patient", "id" => "m2", "extension" => { "url" => RACE_URL } },
      patient("not-a-hash", nil, 42),
      patient({ "url" => RACE_URL }),
      patient({ "url" => RACE_URL, "extension" => "nope" }),
      patient({ "url" => RACE_URL, "extension" => [ "nope", nil, 7 ] }),
      patient({ "url" => RACE_URL, "extension" => [ { "url" => "ombCategory" } ] }),
      patient({ "url" => RACE_URL, "extension" => [ { "url" => "ombCategory", "valueCoding" => "1002-5" } ] }),
      patient({ "url" => RACE_URL, "extension" => [ { "url" => "ombCategory", "valueCoding" => { "system" => OMB } } ] })
    ]

    malformed.each do |hash|
      assert_equal "unknown", strat.race_aian_stratum(hash), "expected unknown for #{hash.inspect}"
    end
  end

  def test_malformed_entries_beside_a_good_one_still_read_the_good_one
    hash = patient("junk", { "url" => RACE_URL, "extension" => [ nil, omb("1002-5") ] })

    assert_equal "aian-alone", strat.race_aian_stratum(hash)
  end

  def test_race_stratum_is_always_one_of_the_standard_strata
    samples = [
      patient, patient(race_ext("1002-5")), patient(race_ext("1002-5", "2076-8")),
      patient(race_ext("2028-9")), patient("junk")
    ]
    samples.each do |hash|
      stratum = strat.race_aian_stratum(hash)

      assert_includes %w[aian-alone aian-in-combination not-aian unknown], stratum
    end
  end

  # -- tribal_affiliation_strata --------------------------------------------

  def test_one_tribal_affiliation
    assert_equal [ "TE-DEMO-A" ], strat.tribal_affiliation_strata(patient(tribal_ext("TE-DEMO-A")))
  end

  def test_two_distinct_tribal_affiliations_in_first_seen_order
    hash = patient(tribal_ext("TE-DEMO-B"), tribal_ext("TE-DEMO-A"))

    assert_equal %w[TE-DEMO-B TE-DEMO-A], strat.tribal_affiliation_strata(hash)
  end

  def test_two_codings_in_one_affiliation_are_both_read
    hash = patient(tribal_ext("TE-DEMO-A", "TE-DEMO-B"))

    assert_equal %w[TE-DEMO-A TE-DEMO-B], strat.tribal_affiliation_strata(hash)
  end

  def test_duplicate_tribal_affiliations_collapse
    hash = patient(tribal_ext("TE-DEMO-A"), tribal_ext("TE-DEMO-A"))

    assert_equal [ "TE-DEMO-A" ], strat.tribal_affiliation_strata(hash)
  end

  def test_no_tribal_affiliation_is_not_recorded
    assert_equal [ "not-recorded" ], strat.tribal_affiliation_strata(patient)
    assert_equal [ "not-recorded" ], strat.tribal_affiliation_strata(patient(race_ext("1002-5")))
  end

  def test_tribal_coding_with_wrong_system_is_ignored
    ext = { "url" => TRIBAL_URL, "extension" => [
      { "url" => "tribalAffiliation",
        "valueCodeableConcept" => { "coding" => [ { "system" => "urn:example:other", "code" => "TE-DEMO-A" } ] } }
    ] }

    assert_equal [ "not-recorded" ], strat.tribal_affiliation_strata(patient(ext))
  end

  def test_tribal_sub_extensions_other_than_tribal_affiliation_are_ignored
    ext = { "url" => TRIBAL_URL, "extension" => [
      { "url" => "isEnrolled", "valueBoolean" => true },
      { "url" => "other",
        "valueCodeableConcept" => { "coding" => [ { "system" => TRIBAL_SYSTEM, "code" => "TE-DEMO-B" } ] } }
    ] }

    assert_equal [ "not-recorded" ], strat.tribal_affiliation_strata(patient(ext))
  end

  def test_malformed_tribal_shapes_do_not_raise
    malformed = [
      { "resourceType" => "Patient", "id" => "m1", "extension" => "not-an-array" },
      patient("junk", nil),
      patient({ "url" => TRIBAL_URL }),
      patient({ "url" => TRIBAL_URL, "extension" => "nope" }),
      patient({ "url" => TRIBAL_URL, "extension" => [ nil, "x" ] }),
      patient({ "url" => TRIBAL_URL, "extension" => [ { "url" => "tribalAffiliation" } ] }),
      patient({ "url" => TRIBAL_URL,
                "extension" => [ { "url" => "tribalAffiliation", "valueCodeableConcept" => "TE-DEMO-A" } ] }),
      patient({ "url" => TRIBAL_URL,
                "extension" => [ { "url" => "tribalAffiliation", "valueCodeableConcept" => { "coding" => "x" } } ] }),
      patient({ "url" => TRIBAL_URL,
                "extension" => [ { "url" => "tribalAffiliation",
                                   "valueCodeableConcept" => { "coding" => [ nil, { "system" => TRIBAL_SYSTEM } ] } } ] })
    ]

    malformed.each do |hash|
      assert_equal [ "not-recorded" ], strat.tribal_affiliation_strata(hash), "for #{hash.inspect}"
    end
  end

  # -- Stratifier ------------------------------------------------------------

  def test_stratifier_counts_denominator_and_numerator_per_stratum
    a = StratPatient.new(id: "a", keys: [ "k1" ])
    b = StratPatient.new(id: "b", keys: [ "k1" ])
    c = StratPatient.new(id: "c", keys: [ "k2" ])
    stratifier = strat::Stratifier.new(code: "demo") { |patient| patient.keys }

    assert_equal "demo", stratifier.code
    assert_equal(
      { "k1" => { denominator: 2, numerator: 1 }, "k2" => { denominator: 1, numerator: 0 } },
      stratifier.counts([ a, b, c ], [ b ])
    )
  end

  def test_stratifier_counts_a_patient_once_in_each_distinct_key
    a = StratPatient.new(id: "a", keys: %w[TE-DEMO-A TE-DEMO-B TE-DEMO-A])
    stratifier = strat::Stratifier.new(code: "tribal-affiliation") { |patient| patient.keys }

    assert_equal(
      { "TE-DEMO-A" => { denominator: 1, numerator: 1 }, "TE-DEMO-B" => { denominator: 1, numerator: 1 } },
      stratifier.counts([ a ], [ a ])
    )
  end

  def test_stratifier_counts_with_empty_populations
    stratifier = strat::Stratifier.new(code: "demo") { |patient| patient.keys }

    assert_equal({}, stratifier.counts([], []))
  end

  def test_stratifier_rejects_a_numerator_patient_outside_the_denominator
    a = StratPatient.new(id: "a", keys: [ "k1" ])
    outsider = StratPatient.new(id: "z", keys: [ "k1" ])
    stratifier = strat::Stratifier.new(code: "demo") { |patient| patient.keys }

    assert_raises(ArgumentError) { stratifier.counts([ a ], [ outsider ]) }
  end

  def test_stratifier_matches_numerator_patients_by_identity_not_equality
    a = StratPatient.new(id: "a", keys: [ "k1" ])
    equal_copy = StratPatient.new(id: "a", keys: [ "k1" ])
    stratifier = strat::Stratifier.new(code: "demo") { |patient| patient.keys }

    assert_equal a, equal_copy
    assert_raises(ArgumentError) { stratifier.counts([ a ], [ equal_copy ]) }
  end

  def test_stratifier_rejects_a_patient_with_no_stratum_key
    a = StratPatient.new(id: "a", keys: [ "k1" ])
    [ nil, [] ].each do |none|
      b = StratPatient.new(id: "b", keys: none)
      stratifier = strat::Stratifier.new(code: "demo") { |patient| patient.keys }

      assert_raises(ArgumentError, "keys #{none.inspect}") { stratifier.counts([ a, b ], []) }
    end
  end

  def test_race_aian_stratifier_reads_fhir_patient
    p1 = StratPatient.new(id: "p1", fhir_patient: patient(race_ext("1002-5")))
    p2 = StratPatient.new(id: "p2", fhir_patient: patient(race_ext("1002-5", "2106-3")))
    p3 = StratPatient.new(id: "p3", fhir_patient: patient(race_ext("2106-3")))
    p4 = StratPatient.new(id: "p4", fhir_patient: patient)
    stratifier = strat.race_aian_stratifier

    assert_kind_of strat::Stratifier, stratifier
    assert_equal "race-aian", stratifier.code
    counts = stratifier.counts([ p1, p2, p3, p4 ], [ p2 ])

    assert_equal({ denominator: 1, numerator: 0 }, counts["aian-alone"])
    assert_equal({ denominator: 1, numerator: 1 }, counts["aian-in-combination"])
    assert_equal({ denominator: 1, numerator: 0 }, counts["not-aian"])
    assert_equal({ denominator: 1, numerator: 0 }, counts["unknown"])
    assert_empty counts.keys - %w[aian-alone aian-in-combination not-aian unknown]
  end

  def test_tribal_affiliation_stratifier_reads_fhir_patient
    p1 = StratPatient.new(id: "p1", fhir_patient: patient(tribal_ext("TE-DEMO-A")))
    p2 = StratPatient.new(id: "p2", fhir_patient: patient(tribal_ext("TE-DEMO-B")))
    p3 = StratPatient.new(id: "p3", fhir_patient: patient)
    stratifier = strat.tribal_affiliation_stratifier

    assert_equal "tribal-affiliation", stratifier.code
    assert_equal(
      {
        "TE-DEMO-A" => { denominator: 1, numerator: 1 },
        "TE-DEMO-B" => { denominator: 1, numerator: 0 },
        "not-recorded" => { denominator: 1, numerator: 0 }
      },
      stratifier.counts([ p1, p2, p3 ], [ p1 ])
    )
  end

  def test_site_stratifier_uses_the_block_label
    a = StratPatient.new(id: "a", site: "site-1")
    b = StratPatient.new(id: "b", site: "site-2")
    c = StratPatient.new(id: "c", site: "site-2")
    stratifier = strat.site_stratifier { |patient| patient.site }

    assert_equal "site", stratifier.code
    assert_equal(
      { "site-1" => { denominator: 1, numerator: 0 }, "site-2" => { denominator: 2, numerator: 1 } },
      stratifier.counts([ a, b, c ], [ c ])
    )
  end

  private

  def patient(*extensions)
    hash = { "resourceType" => "Patient", "id" => "strat-pt" }
    hash["extension"] = extensions unless extensions.empty?
    hash
  end

  def omb(code)
    coded("ombCategory", OMB, code)
  end

  def coded(url, system, code)
    { "url" => url, "valueCoding" => { "system" => system, "code" => code } }
  end

  def race_ext(*codes)
    { "url" => RACE_URL,
      "extension" => codes.map { |code| omb(code) } + [ { "url" => "text", "valueString" => "Synthetic" } ] }
  end

  def tribal_ext(*codes)
    { "url" => TRIBAL_URL, "extension" => [
      { "url" => "tribalAffiliation",
        "valueCodeableConcept" => { "coding" => codes.map { |code| { "system" => TRIBAL_SYSTEM, "code" => code } } } },
      { "url" => "isEnrolled", "valueBoolean" => true }
    ] }
  end
end
