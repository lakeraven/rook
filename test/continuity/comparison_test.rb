# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "json"

class Rook::Continuity::ComparisonTest < Minitest::Test
  MEASURE = "Depression Screening 18+"
  PERIOD = { "start" => "2025-07-01", "end" => "2026-06-30" }.freeze

  def test_compare_raises_argument_error_when_not_a_run
    before = readable_run("rpms-before", denominator: %w[pt-001])
    assert_raises(ArgumentError) { Rook::Continuity.compare(before, {}) }
    assert_raises(ArgumentError) { Rook::Continuity.compare({}, before) }
  end

  def test_matching_populations_with_no_patient_changes_is_a_match
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: %w[pt-001])
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: %w[pt-001])
    comparison = Rook::Continuity.compare(before, after)
    hash = comparison.to_h

    assert_equal "determined", hash["status"]
    measure = hash["measures"].first
    assert_equal true, measure["match"]
    assert_empty measure["differences"]
    assert_equal 0, hash["difference_count"]
    assert_equal 0, hash["unexplained_count"]
  end

  def test_population_difference_is_after_minus_before
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002])
    after = readable_run("epic-after", denominator: %w[pt-001])
    populations = comparison_for(before, after).dig("measures", 0, "populations", "denominator")

    assert_equal 2, populations["before"]
    assert_equal 1, populations["after"]
    assert_equal(-1, populations["difference"])
  end

  def test_left_and_entered_membership_changes
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002], numerator: [ "pt-001" ])
    after = readable_run("epic-after", denominator: %w[pt-001 pt-003], numerator: [ "pt-003" ])
    differences = comparison_for(before, after).dig("measures", 0, "differences")

    by_key = differences.to_h { |row| [ [ row["patient_key"], row["population"] ], row ] }
    assert_equal "left", by_key[[ "pt-002", "denominator" ]]["change"]
    assert_equal "entered", by_key[[ "pt-003", "denominator" ]]["change"]
    assert_equal "left", by_key[[ "pt-001", "numerator" ]]["change"]
    assert_equal "entered", by_key[[ "pt-003", "numerator" ]]["change"]
  end

  def test_unmapped_clinic_explains_denominator_leave
    facts = { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true }
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002],
      patients: {
        "pt-001" => facts,
        "pt-002" => facts
      })
    after_facts = facts.merge("clinic_mapped" => false)
    after = readable_run("epic-after", denominator: [ "pt-001" ],
      patients: {
        "pt-001" => facts,
        "pt-002" => after_facts
      })
    row = difference_for(before, after, "pt-002", "denominator")

    assert_equal true, row["explained"]
    assert_equal [ "unmapped clinic" ], row["reasons"]
    assert_equal({ "clinic_mapped" => { "before" => true, "after" => false } }, row["differing_facts"])
  end

  def test_all_reason_codes_from_differing_facts_sorted
    before_patients = {
      "pt-001" => {
        "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true
      }
    }
    after_patients = {
      "pt-001" => {
        "visit" => false, "clinic_mapped" => false, "lab_in_taxonomy" => false, "beneficiary_status" => false
      }
    }
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [ "pt-001" ], patients: before_patients)
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [], patients: after_patients)
    row = difference_for(before, after, "pt-001", "numerator")

    assert_equal [ "absent beneficiary status", "lab code not in the taxonomy", "missing visit", "unmapped clinic" ],
      row["reasons"]
  end

  def test_null_fact_on_one_side_does_not_explain
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002],
      patients: {
        "pt-001" => { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true,
                      "beneficiary_status" => true },
        "pt-002" => { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true,
                      "beneficiary_status" => true }
      })
    after = readable_run("epic-after", denominator: [ "pt-001" ],
      patients: {
        "pt-001" => { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true,
                      "beneficiary_status" => true },
        "pt-002" => { "visit" => true, "clinic_mapped" => nil, "lab_in_taxonomy" => true,
                      "beneficiary_status" => true }
      })
    row = difference_for(before, after, "pt-002", "denominator")

    refute row["explained"]
    assert_empty row["reasons"]
    assert_empty(row["differing_facts"])
  end

  def test_patient_missing_from_after_patients_is_unexplained
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002],
      patients: {
        "pt-001" => fact_hash,
        "pt-002" => fact_hash
      })
    after = readable_run("epic-after", denominator: [ "pt-001" ], patients: { "pt-001" => fact_hash })
    row = difference_for(before, after, "pt-002", "denominator")

    refute row["explained"]
    assert_empty row["reasons"]
    hash = comparison_for(before, after)
    assert_equal 1, hash["unexplained_count"]
  end

  def test_offsetting_numerator_changes_are_not_a_match
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002], numerator: [ "pt-001" ],
      patients: { "pt-001" => fact_hash, "pt-002" => fact_hash })
    after = readable_run("epic-after", denominator: %w[pt-001 pt-002], numerator: [ "pt-002" ],
      patients: { "pt-001" => fact_hash, "pt-002" => fact_hash })
    hash = comparison_for(before, after)
    measure = hash["measures"].first
    populations = measure["populations"]["numerator"]

    assert_equal populations["before"], populations["after"]
    refute measure["match"]
    assert_equal 2, measure["differences"].size
    assert_equal 2, hash["difference_count"]
  end

  def test_exclusion_not_reported_on_either_side
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [ "pt-001" ], exclusion: :omit)
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ], exclusion: :omit)
    exclusion = comparison_for(before, after).dig("measures", 0, "populations", "exclusion")

    assert_equal "not_reported", exclusion["status"]
    assert_nil exclusion["before"]
    assert_nil exclusion["after"]
    assert_nil exclusion["difference"]
  end

  def test_exclusion_reported_on_one_side_makes_measure_not_determined
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [ "pt-001" ], exclusion: [])
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ], exclusion: :omit)
    measure = comparison_for(before, after)["measures"].first

    assert_equal "not_determined", measure["status"]
    refute_empty measure["reason"]
    exclusion = measure["populations"]["exclusion"]
    assert_equal "not_determined", exclusion["status"]
    assert_nil exclusion["before"]
    assert_nil exclusion["after"]
    assert_nil exclusion["difference"]
    assert_nil measure["populations"]["denominator"]["before"]
    assert_nil measure["populations"]["denominator"]["after"]
    assert_nil measure["populations"]["denominator"]["difference"]
    assert_nil measure["populations"]["numerator"]["before"]
    assert_nil measure["populations"]["numerator"]["after"]
    assert_nil measure["populations"]["numerator"]["difference"]
    assert_nil measure["match"]
    assert_nil measure["unexplained_count"]
    assert_empty measure["differences"]
  end

  def test_exclusion_compared_when_both_runs_report_it
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [], exclusion: [ "pt-001" ])
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [], exclusion: [])
    exclusion = comparison_for(before, after).dig("measures", 0, "populations", "exclusion")

    assert_nil exclusion["status"]
    assert_equal 1, exclusion["before"]
    assert_equal 0, exclusion["after"]
    assert_equal(-1, exclusion["difference"])
  end

  def test_patient_leaving_exclusion_is_a_difference
    before = readable_run("rpms-before", denominator: [ "pt-001" ], numerator: [], exclusion: [ "pt-001" ],
      patients: { "pt-001" => fact_hash })
    after = readable_run("epic-after", denominator: [ "pt-001" ], numerator: [], exclusion: [],
      patients: { "pt-001" => fact_hash })
    row = difference_for(before, after, "pt-001", "exclusion")
    refute_nil row
    hash = comparison_for(before, after)
    measure = hash["measures"].first

    assert_equal(
      { "patient_key" => "pt-001", "population" => "exclusion", "change" => "left" },
      row.slice("patient_key", "population", "change")
    )
    refute row["explained"]
    assert_empty row["reasons"]
    assert_empty(row["differing_facts"])
    refute measure["match"]
    assert_equal 1, hash["difference_count"]
    assert_equal 1, hash["unexplained_count"]
  end

  def test_measure_only_in_one_run_is_not_determined_with_nil_counts
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [ "pt-001" ], measures: {
      MEASURE => { "denominator" => [ "pt-001" ], "numerator" => [ "pt-001" ], "exclusion" => [] },
      "Other Measure" => { "denominator" => [ "pt-001" ], "numerator" => [], "exclusion" => [] }
    })
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ])
    hash = comparison_for(before, after)
    other = hash["measures"].find { |row| row["measure"] == "Other Measure" }
    populations = other["populations"]["denominator"]

    assert_equal "not_determined", other["status"]
    refute_empty other["reason"]
    assert_nil populations["before"]
    assert_nil populations["after"]
    assert_nil populations["difference"]
    assert_nil other["match"]
    assert_empty other["differences"]
  end

  def test_unreadable_run_makes_top_level_not_determined
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [ "pt-001" ])
    after = Rook::Continuity::Run.unreadable("invalid json")
    hash = comparison_for(before, after)
    expected_labels = before.measure_labels.sort

    assert_equal "not_determined", hash["status"]
    refute_empty hash["reason"]
    assert_nil hash["difference_count"]
    assert_nil hash["unexplained_count"]
    refute_empty expected_labels
    assert_equal expected_labels, hash["measures"].map { |row| row["measure"] }.sort
    hash["measures"].each do |measure|
      assert_equal "not_determined", measure["status"]
      assert_nil measure["match"]
      assert_empty measure["differences"]
      assert_nil measure["unexplained_count"]
      measure["populations"].each_value do |population|
        assert_nil population["before"]
        assert_nil population["after"]
        assert_nil population["difference"]
      end
    end
  end

  def test_both_unreadable_runs_yield_empty_measures_and_nil_counts
    before = Rook::Continuity::Run.unreadable("missing file")
    after = Rook::Continuity::Run.unreadable("invalid json")
    hash = comparison_for(before, after)

    assert_equal "not_determined", hash["status"]
    refute_empty hash["reason"]
    assert_nil hash["difference_count"]
    assert_nil hash["unexplained_count"]
    assert_empty hash["measures"]
  end

  def test_unreadable_before_run_is_symmetric_to_unreadable_after
    before = Rook::Continuity::Run.unreadable("invalid json")
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ])
    hash = comparison_for(before, after)
    expected_labels = after.measure_labels.sort

    assert_equal "not_determined", hash["status"]
    refute_empty hash["reason"]
    assert_nil hash["difference_count"]
    assert_nil hash["unexplained_count"]
    assert_equal expected_labels, hash["measures"].map { |row| row["measure"] }.sort
    hash["measures"].each do |measure|
      assert_equal "not_determined", measure["status"]
      assert_nil measure["match"]
      assert_empty measure["differences"]
      assert_nil measure["unexplained_count"]
      measure["populations"].each_value do |population|
        assert_nil population["before"]
        assert_nil population["after"]
        assert_nil population["difference"]
      end
    end
  end

  def test_measure_only_in_after_run_is_not_determined
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [ "pt-001" ])
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ], measures: {
      MEASURE => { "denominator" => [ "pt-001" ], "numerator" => [ "pt-001" ], "exclusion" => [] },
      "Other Measure" => { "denominator" => [ "pt-001" ], "numerator" => [], "exclusion" => [] }
    })
    hash = comparison_for(before, after)
    other = hash["measures"].find { |row| row["measure"] == "Other Measure" }
    populations = other["populations"]["denominator"]

    assert_equal "not_determined", other["status"]
    refute_empty other["reason"]
    assert_nil populations["before"]
    assert_nil populations["after"]
    assert_nil populations["difference"]
    assert_nil other["match"]
    assert_empty other["differences"]
    assert_nil other["unexplained_count"]
  end

  def test_inverse_visit_change_does_not_explain_denominator_leave
    before_patients = {
      "pt-001" => fact_hash,
      "pt-002" => fact_hash.merge("visit" => false)
    }
    after_patients = {
      "pt-001" => fact_hash,
      "pt-002" => fact_hash.merge("visit" => true)
    }
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002], numerator: [], patients: before_patients)
    after = readable_run("epic-after", denominator: [ "pt-001" ], numerator: [], patients: after_patients)
    row = difference_for(before, after, "pt-002", "denominator")
    hash = comparison_for(before, after)

    refute row["explained"]
    assert_empty row["reasons"]
    assert_empty(row["differing_facts"])
    assert_equal 1, hash["unexplained_count"]
  end

  def test_inverse_clinic_mapped_change_does_not_explain_denominator_enter
    before_patients = {
      "pt-001" => fact_hash,
      "pt-002" => fact_hash.merge("clinic_mapped" => true)
    }
    after_patients = {
      "pt-001" => fact_hash,
      "pt-002" => fact_hash.merge("clinic_mapped" => false)
    }
    before = readable_run("rpms-before", denominator: [ "pt-001" ], numerator: [], patients: before_patients)
    after = readable_run("epic-after", denominator: %w[pt-001 pt-002], numerator: [], patients: after_patients)
    row = difference_for(before, after, "pt-002", "denominator")

    assert_equal "entered", row["change"]
    refute row["explained"]
    assert_empty row["reasons"]
    assert_empty(row["differing_facts"])
  end

  def test_neither_readable_run_has_measures_makes_top_level_not_determined
    before = readable_run("rpms-before", denominator: [], numerator: [], patients: {}, measures: {})
    after = readable_run("epic-after", denominator: [], numerator: [], patients: {}, measures: {})
    hash = comparison_for(before, after)

    assert_equal "not_determined", hash["status"]
    refute_empty hash["reason"]
    assert_equal [], hash["measures"]
    assert_nil hash["difference_count"]
    assert_nil hash["unexplained_count"]
  end

  def test_comparison_of_blank_unreadable_runs_has_nonempty_trimmed_reason
    before = Rook::Continuity::Run.unreadable(nil)
    after = Rook::Continuity::Run.unreadable("")
    hash = comparison_for(before, after)

    assert_equal "not_determined", hash["status"]
    refute_empty hash["reason"]
    refute hash["reason"].start_with?(";")
    refute hash["reason"].end_with?(";")
  end

  def test_compare_to_json_never_raises_for_any_pair_run_load_returned
    Dir.mktmpdir do |dir|
      valid_path = File.join(dir, "valid.json")
      File.write(valid_path, JSON.generate(run_hash(denominator: %w[pt-001], numerator: [ "pt-001" ])))
      invalid_utf8_path = File.join(dir, "invalid-utf8.json")
      prefix = '{"source":"rpms-before","period":{"start":"2025-07-01","end":"2026-06-30"},' \
               '"measures":{"Depression Screening 18+":{"denominator":["pt-x"],"numerator":[],' \
               '"exclusion":[]}},"patients":{"'
      File.binwrite(invalid_utf8_path, prefix)
      File.open(invalid_utf8_path, "ab") { |io| io.write([ 0xFF ].pack("C")) }
      File.open(invalid_utf8_path, "ab") do |io|
        io.write('":{"visit":true,"clinic_mapped":true,"lab_in_taxonomy":true,"beneficiary_status":true}}}')
      end
      duplicate_key_path = File.join(dir, "duplicate.json")
      File.write(duplicate_key_path, <<~JSON)
        {"source":"rpms-before","period":{"start":"2025-07-01","end":"2026-06-30"},
        "measures":{"Depression Screening 18+":{"denominator":["pt-001"],"denominator":[],
        "numerator":[],"exclusion":[]}},
        "patients":{"pt-001":{"visit":true,"clinic_mapped":true,"lab_in_taxonomy":true,"beneficiary_status":true}}}
      JSON
      broken_json_path = File.join(dir, "broken.json")
      File.write(broken_json_path, "{")
      missing_path = File.join(dir, "missing-#{Process.pid}.json")

      loaded = [
        Rook::Continuity::Run.load(valid_path),
        Rook::Continuity::Run.load(invalid_utf8_path),
        Rook::Continuity::Run.load(duplicate_key_path),
        Rook::Continuity::Run.load(broken_json_path),
        Rook::Continuity::Run.load(missing_path),
        Rook::Continuity::Run.load(nil),
        Rook::Continuity::Run.unreadable(nil),
        Rook::Continuity::Run.unreadable("")
      ]

      loaded.combination(2).each do |before, after|
        comparison = Rook::Continuity.compare(before, after)
        assert comparison.to_json.is_a?(String)
      end
    end
  end

  def test_visit_becoming_true_explains_entering_denominator_as_missing_visit
    before_patients = {
      "pt-001" => fact_hash,
      "pt-002" => fact_hash.merge("visit" => false)
    }
    after_patients = {
      "pt-001" => fact_hash,
      "pt-002" => fact_hash.merge("visit" => true)
    }
    before = readable_run("rpms-before", denominator: [ "pt-001" ], numerator: [], patients: before_patients)
    after = readable_run("epic-after", denominator: %w[pt-001 pt-002], numerator: [], patients: after_patients)
    row = difference_for(before, after, "pt-002", "denominator")

    assert_equal "entered", row["change"]
    assert_equal true, row["explained"]
    assert_equal [ "missing visit" ], row["reasons"]
    assert_equal({ "visit" => { "before" => false, "after" => true } }, row["differing_facts"])
  end

  def test_period_mismatch_makes_top_level_not_determined
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [ "pt-001" ])
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ],
      period: { "start" => "2024-07-01", "end" => "2025-06-30" })
    hash = comparison_for(before, after)

    assert_equal "not_determined", hash["status"]
    assert_includes hash["reason"], "period"
    assert_nil hash["difference_count"]
    assert_nil hash["unexplained_count"]
  end

  def test_any_not_determined_measure_nilifies_top_level_counts_but_keeps_determined_rows
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002], numerator: [ "pt-001" ],
      measures: {
        MEASURE => { "denominator" => %w[pt-001 pt-002], "numerator" => [ "pt-001" ], "exclusion" => [] },
        "Other Measure" => { "denominator" => [ "pt-001" ], "numerator" => [], "exclusion" => [] }
      })
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ])
    hash = comparison_for(before, after)
    primary = hash["measures"].find { |row| row["measure"] == MEASURE }

    assert_equal "not_determined", hash["status"]
    assert_nil hash["difference_count"]
    assert_nil hash["unexplained_count"]
    refute_empty primary["differences"]
    assert_equal 1, primary["unexplained_count"]
  end

  def test_differences_sorted_by_population_then_patient_key
    before = readable_run("rpms-before", denominator: %w[pt-003 pt-001], numerator: [ "pt-002" ],
      patients: {
        "pt-001" => fact_hash, "pt-002" => fact_hash, "pt-003" => fact_hash
      })
    after = readable_run("epic-after", denominator: [ "pt-001" ], numerator: [ "pt-001", "pt-003" ],
      patients: {
        "pt-001" => fact_hash, "pt-002" => fact_hash, "pt-003" => fact_hash
      })
    differences = comparison_for(before, after).dig("measures", 0, "differences")
    keys = differences.map { |row| [ row["population"], row["patient_key"] ] }

    assert_equal keys.sort, keys
  end

  def test_measures_sorted_by_measure_label
    before = readable_run("rpms-before", denominator: %w[pt-001], numerator: [ "pt-001" ],
      measures: {
        "Zebra Measure" => { "denominator" => [ "pt-001" ], "numerator" => [], "exclusion" => [] },
        MEASURE => { "denominator" => [ "pt-001" ], "numerator" => [ "pt-001" ], "exclusion" => [] }
      })
    after = readable_run("epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ],
      measures: {
        "Zebra Measure" => { "denominator" => [ "pt-001" ], "numerator" => [], "exclusion" => [] },
        MEASURE => { "denominator" => [ "pt-001" ], "numerator" => [ "pt-001" ], "exclusion" => [] }
      })
    labels = comparison_for(before, after)["measures"].map { |row| row["measure"] }

    assert_equal labels.sort, labels
  end

  def test_to_json_round_trips_through_parse
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002], numerator: [ "pt-001" ])
    after = readable_run("epic-after", denominator: [ "pt-001" ], numerator: [ "pt-001" ])
    comparison = Rook::Continuity.compare(before, after)
    parsed = JSON.parse(comparison.to_json)

    assert_equal comparison.to_h, parsed
  end

  def test_comparison_to_h_returns_independent_copies
    before = readable_run("rpms-before", denominator: %w[pt-001 pt-002], numerator: [ "pt-001" ])
    after = readable_run("epic-after", denominator: [ "pt-001" ], numerator: [ "pt-001" ])
    comparison = Rook::Continuity.compare(before, after)
    snapshot = comparison.to_h
    second = comparison.to_h

    snapshot["measures"].clear
    refute_empty second["measures"]
    refute_empty comparison.to_h["measures"]
  end

  def test_compare_does_not_mutate_deep_frozen_inputs
    hash = run_hash(denominator: %w[pt-001], numerator: [ "pt-001" ])
    deep_freeze!(hash)
    before = Rook::Continuity::Run.from_h(hash)
    after = Rook::Continuity::Run.from_h(run_hash(source: "epic-after", denominator: %w[pt-001], numerator: [ "pt-001" ]))
    before_hash = JSON.parse(JSON.generate(hash))

    Rook::Continuity.compare(before, after)

    assert_equal before_hash, JSON.parse(JSON.generate(hash))
  end

  private

  def fact_hash
    {
      "visit" => true,
      "clinic_mapped" => true,
      "lab_in_taxonomy" => true,
      "beneficiary_status" => true
    }
  end

  def run_hash(source: "rpms-before", period: PERIOD, denominator:, numerator: [], exclusion: [], patients: nil,
               measures: nil)
    patient_keys = (denominator + numerator + (exclusion == :omit ? [] : exclusion)).uniq
    patients_hash = patients || patient_keys.to_h { |key| [ key, fact_hash ] }
    measure_body = { "denominator" => denominator, "numerator" => numerator }
    measure_body["exclusion"] = exclusion unless exclusion == :omit
    {
      "source" => source,
      "period" => period,
      "measures" => measures || { MEASURE => measure_body },
      "patients" => patients_hash
    }
  end

  def readable_run(source, **kwargs)
    run = Rook::Continuity::Run.from_h(run_hash(source: source, **kwargs))
    assert run.readable?, run.reason
    run
  end

  def comparison_for(before, after)
    Rook::Continuity.compare(before, after).to_h
  end

  def difference_for(before, after, patient_key, population)
    comparison_for(before, after).dig("measures", 0, "differences").find do |row|
      row["patient_key"] == patient_key && row["population"] == population
    end
  end

  def deep_freeze!(object)
    case object
    when Hash
      object.each_value { |value| deep_freeze!(value) }
      object.freeze
    when Array
      object.each { |value| deep_freeze!(value) }
      object.freeze
    else
      object.freeze if object.respond_to?(:freeze)
    end
  end
end
