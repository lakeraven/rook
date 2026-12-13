# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "json"

# rook#141: a differing fact explains a move only in a measure that reads the
# fact. A measure body may carry "explained_by", the fact keys its populations
# read; without it all four facts are allowed. Synthetic patients only.
class Rook::Continuity::ComparisonExplainedByTest < Minitest::Test
  Run = Rook::Continuity::Run

  DEP18 = "Depression Screening 18+"
  GOOD = "Good Glycemic Control"
  PERIOD = { "start" => "2025-01-01", "end" => "2025-12-31" }.freeze
  ALL_FACTS = %w[visit clinic_mapped lab_in_taxonomy beneficiary_status].freeze
  NO_LAB = %w[visit clinic_mapped beneficiary_status].freeze
  ALL_TRUE = ALL_FACTS.to_h { |fact| [ fact, true ] }.freeze

  # -- Run#explained_by ------------------------------------------------------

  def test_explained_by_is_all_four_facts_in_reason_code_order_when_absent
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001]) }))

    assert run.readable?, run.reason
    assert_equal ALL_FACTS, Run::REASON_CODES.keys
    assert_equal ALL_FACTS, run.explained_by(DEP18)
    assert_predicate run.explained_by(DEP18), :frozen?
  end

  def test_explained_by_returns_the_listed_fact_keys_frozen
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: NO_LAB), GOOD => measure([]) }))

    assert run.readable?, run.reason
    assert_equal NO_LAB, run.explained_by(DEP18)
    assert_predicate run.explained_by(DEP18), :frozen?
    assert(run.explained_by(DEP18).all?(&:frozen?))
    assert_equal ALL_FACTS, run.explained_by(GOOD)
  end

  def test_explained_by_may_be_empty
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: []) }))

    assert run.readable?, run.reason
    assert_equal [], run.explained_by(DEP18)
  end

  def test_explained_by_is_nil_for_an_unknown_label_or_an_unreadable_run
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: NO_LAB) }))

    assert_equal NO_LAB, run.explained_by(DEP18)
    assert_nil run.explained_by("Not A Measure")
    assert_nil Run.unreadable("broken file").explained_by(DEP18)
  end

  def test_explained_by_does_not_share_state_with_the_source_document
    listed = [ +"visit", +"clinic_mapped" ]
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: listed) }))
    listed << "lab_in_taxonomy"
    listed.first << "-changed"

    assert_equal %w[visit clinic_mapped], run.explained_by(DEP18)
    refute_predicate listed, :frozen?
  end

  # -- validation ------------------------------------------------------------

  def test_explained_by_with_an_unknown_fact_key_is_unreadable
    assert_readable_with NO_LAB
    assert_unreadable_with %w[visit weather]
    assert_unreadable_with [ "" ]
    assert_unreadable_with [ "missing visit" ]
  end

  def test_explained_by_that_is_not_an_array_is_unreadable
    assert_readable_with NO_LAB
    [ nil, "visit", { "visit" => true }, true, 4 ].each do |value|
      assert_unreadable_with value
    end
  end

  def test_explained_by_with_an_entry_that_is_not_a_string_is_unreadable
    assert_readable_with NO_LAB
    [ nil, 1, true, [ "visit" ], { "visit" => true }, :visit ].each do |entry|
      assert_unreadable_with [ "visit", entry ]
    end
  end

  def test_explained_by_with_a_duplicate_is_unreadable
    assert_readable_with NO_LAB
    assert_unreadable_with %w[visit clinic_mapped visit]
  end

  def test_another_unknown_measure_key_stays_unreadable
    assert_readable_with NO_LAB
    body = measure(%w[pt-001], explained_by: NO_LAB).merge("explains" => NO_LAB)

    refute Run.from_h(document({ DEP18 => body })).readable?
  end

  # -- to_h ------------------------------------------------------------------

  def test_to_h_round_trips_explained_by_and_leaves_it_out_where_absent
    source = document({
      DEP18 => measure(%w[pt-001], explained_by: NO_LAB),
      GOOD => measure(%w[pt-001], numerator: %w[pt-001])
    })
    run = Run.from_h(source)

    assert run.readable?, run.reason
    assert_equal source, run.to_h
    assert_equal NO_LAB, run.to_h["measures"][DEP18]["explained_by"]
    refute run.to_h["measures"][GOOD].key?("explained_by")

    copy = Run.from_h(JSON.parse(run.to_json))

    assert copy.readable?, copy.reason
    assert_equal NO_LAB, copy.explained_by(DEP18)
    assert_equal ALL_FACTS, copy.explained_by(GOOD)
    assert_equal source, copy.to_h
  end

  def test_to_h_returns_an_independent_copy_of_explained_by
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: NO_LAB) }))
    run.to_h["measures"][DEP18]["explained_by"] << "lab_in_taxonomy"

    assert_equal NO_LAB, run.explained_by(DEP18)
    assert_equal NO_LAB, run.to_h["measures"][DEP18]["explained_by"]
  end

  def test_explained_by_is_not_a_population
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: NO_LAB) }))

    assert run.readable?, run.reason
    refute run.reports?(DEP18, "explained_by")
    assert_nil run.population(DEP18, "explained_by")
    assert_equal %w[pt-001], run.population(DEP18, "denominator")
  end

  # -- comparison ------------------------------------------------------------

  def test_a_lab_change_does_not_explain_a_move_in_a_measure_that_reads_no_labs
    before, after = lab_change_runs(dep18_explained_by: NO_LAB, good_explained_by: ALL_FACTS)
    result = Rook::Continuity.compare(before, after).to_h
    row = difference(result, DEP18, "denominator")

    assert_equal "determined", result["status"]
    assert_equal "left", row["change"]
    assert_equal false, row["explained"]
    assert_equal [], row["reasons"]
    assert_equal({}, row["differing_facts"])
    assert_equal 1, measure_row(result, DEP18)["unexplained_count"]
    assert_equal 1, result["unexplained_count"]
    assert_equal 2, result["difference_count"]
  end

  def test_a_lab_change_explains_a_move_in_a_measure_that_reads_labs
    before, after = lab_change_runs(dep18_explained_by: NO_LAB, good_explained_by: ALL_FACTS)
    result = Rook::Continuity.compare(before, after).to_h
    row = difference(result, GOOD, "numerator")

    assert_equal ALL_FACTS, after.explained_by(GOOD)
    assert_equal "left", row["change"]
    assert_equal true, row["explained"]
    assert_equal [ "lab code not in the taxonomy" ], row["reasons"]
    assert_equal({ "lab_in_taxonomy" => { "before" => true, "after" => false } }, row["differing_facts"])
    assert_equal 0, measure_row(result, GOOD)["unexplained_count"]
  end

  def test_only_the_allowed_facts_are_reported_when_several_differ
    changed = ALL_TRUE.merge("visit" => false, "lab_in_taxonomy" => false)
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: NO_LAB)
    after = run_with("epic-after", [], changed, explained_by: NO_LAB)
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal true, row["explained"]
    assert_equal [ "missing visit" ], row["reasons"]
    assert_equal({ "visit" => { "before" => true, "after" => false } }, row["differing_facts"])
  end

  def test_a_fact_must_be_listed_by_both_runs
    all_false = ALL_FACTS.to_h { |fact| [ fact, false ] }
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: %w[visit lab_in_taxonomy])
    after = run_with("epic-after", [], all_false, explained_by: %w[lab_in_taxonomy beneficiary_status])
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal true, row["explained"]
    assert_equal [ "lab code not in the taxonomy" ], row["reasons"]
    assert_equal %w[lab_in_taxonomy], row["differing_facts"].keys
  end

  def test_runs_with_disjoint_lists_explain_nothing
    all_false = ALL_FACTS.to_h { |fact| [ fact, false ] }
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: %w[visit clinic_mapped])
    after = run_with("epic-after", [], all_false, explained_by: %w[lab_in_taxonomy beneficiary_status])
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal false, row["explained"]
    assert_equal [], row["reasons"]
    assert_equal({}, row["differing_facts"])
  end

  def test_a_run_without_explained_by_allows_all_four_so_the_other_run_decides
    all_false = ALL_FACTS.to_h { |fact| [ fact, false ] }
    listed = %w[beneficiary_status]
    unlisted_before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: nil)
    listed_before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: listed)
    unlisted_after = run_with("epic-after", [], all_false, explained_by: nil)
    listed_after = run_with("epic-after", [], all_false, explained_by: listed)

    [ [ unlisted_before, listed_after ], [ listed_before, unlisted_after ] ].each do |before, after|
      row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

      assert_equal [ "absent beneficiary status" ], row["reasons"]
      assert_equal %w[beneficiary_status], row["differing_facts"].keys
    end

    row = difference(Rook::Continuity.compare(unlisted_before, unlisted_after).to_h, DEP18, "denominator")

    assert_equal Run::REASON_CODES.values.sort, row["reasons"]
  end

  def test_an_empty_list_explains_nothing
    all_false = ALL_FACTS.to_h { |fact| [ fact, false ] }
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: [])
    after = run_with("epic-after", [], all_false, explained_by: ALL_FACTS)
    result = Rook::Continuity.compare(before, after).to_h
    row = difference(result, DEP18, "denominator")

    assert_equal "determined", result["status"]
    assert_equal false, row["explained"]
    assert_equal({}, row["differing_facts"])
    assert_equal 1, result["unexplained_count"]
  end

  def test_a_fact_that_is_not_allowed_does_not_explain_entering_either
    all_false = ALL_FACTS.to_h { |fact| [ fact, false ] }
    entered = all_false.merge("lab_in_taxonomy" => true)
    before = run_with("rpms-before", [], all_false, explained_by: NO_LAB)
    after = run_with("epic-after", %w[pt-001], entered, explained_by: NO_LAB)
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal "entered", row["change"]
    assert_equal false, row["explained"]
    assert_equal [], row["reasons"]

    after = run_with("epic-after", %w[pt-001], entered.merge("visit" => true), explained_by: NO_LAB)
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal [ "missing visit" ], row["reasons"]
  end

  private

  def measure(denominator, numerator: [], explained_by: nil)
    body = { "denominator" => denominator, "numerator" => numerator }
    body["explained_by"] = explained_by unless explained_by.nil?
    body
  end

  def document(measures, source: "rpms-before", patients: { "pt-001" => ALL_TRUE.dup })
    { "source" => source, "period" => PERIOD.dup, "measures" => measures, "patients" => patients }
  end

  def assert_readable_with(explained_by)
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001]).merge("explained_by" => explained_by) }))

    assert run.readable?, "#{explained_by.inspect}: #{run.reason.inspect}"
    assert_equal explained_by, run.explained_by(DEP18)
  end

  def assert_unreadable_with(explained_by)
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001]).merge("explained_by" => explained_by) }))

    refute run.readable?, explained_by.inspect
    refute_empty run.reason.to_s.strip, explained_by.inspect
    assert_nil run.explained_by(DEP18), explained_by.inspect
  end

  # One Depression Screening 18+ run over pt-001 with the given facts.
  def run_with(source, denominator, facts, explained_by:)
    run = Run.from_h(document(
      { DEP18 => measure(denominator, explained_by: explained_by) },
      source: source, patients: { "pt-001" => facts.dup }
    ))

    assert run.readable?, run.reason
    run
  end

  # pt-001's lab stops being in the taxonomy; the patient leaves the
  # Depression Screening 18+ denominator and the Good Glycemic Control
  # numerator. Nothing else about the patient changes.
  def lab_change_runs(dep18_explained_by:, good_explained_by:)
    before = Run.from_h(document(
      {
        DEP18 => measure(%w[pt-001], explained_by: dep18_explained_by),
        GOOD => measure(%w[pt-001], numerator: %w[pt-001], explained_by: good_explained_by)
      }
    ))
    after = Run.from_h(document(
      {
        DEP18 => measure([], explained_by: dep18_explained_by),
        GOOD => measure(%w[pt-001], explained_by: good_explained_by)
      },
      source: "epic-after", patients: { "pt-001" => ALL_TRUE.merge("lab_in_taxonomy" => false) }
    ))

    assert before.readable?, before.reason
    assert after.readable?, after.reason
    [ before, after ]
  end

  def measure_row(result, label)
    row = result["measures"].find { |entry| entry["measure"] == label }

    assert row, "no measure row for #{label}: #{result["reason"].inspect}"
    row
  end

  def difference(result, label, population)
    rows = measure_row(result, label)["differences"].select do |row|
      row["patient_key"] == "pt-001" && row["population"] == population
    end

    assert_equal 1, rows.size, "expected one #{population} difference in #{label}"
    rows.first
  end
end
