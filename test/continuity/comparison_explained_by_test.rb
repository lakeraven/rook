# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "json"

# rook#141: a differing fact explains a move only in a POPULATION that reads
# the fact. A measure body may carry "explained_by": a Hash from a population
# the body reports to the fact keys that population reads. Without it all
# four facts are allowed for every population; with it, a population that is
# not listed is explained by nothing. Synthetic patients only.
class Rook::Continuity::ComparisonExplainedByTest < Minitest::Test
  Run = Rook::Continuity::Run

  DEP18 = "Depression Screening 18+"
  GOOD = "Good Glycemic Control"
  PERIOD = { "start" => "2025-01-01", "end" => "2025-12-31" }.freeze
  ALL_FACTS = %w[visit clinic_mapped lab_in_taxonomy beneficiary_status].freeze
  NO_LAB = %w[visit clinic_mapped beneficiary_status].freeze
  ALL_TRUE = ALL_FACTS.to_h { |fact| [ fact, true ] }.freeze
  ALL_FALSE = ALL_FACTS.to_h { |fact| [ fact, false ] }.freeze
  # What a run that says nothing allows: every fact, for every population.
  EVERYTHING = { "denominator" => ALL_FACTS, "numerator" => ALL_FACTS }.freeze
  NO_LAB_ANYWHERE = { "denominator" => NO_LAB, "numerator" => NO_LAB }.freeze
  # The glycemic shape: lab results are read by the numerator only.
  LAB_IN_NUMERATOR = { "denominator" => NO_LAB, "numerator" => ALL_FACTS }.freeze

  # -- Run#explained_by ------------------------------------------------------

  def test_explained_by_is_all_four_facts_for_every_reported_population_when_absent
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001]) }))

    assert run.readable?, run.reason
    assert_equal ALL_FACTS, Run::REASON_CODES.keys
    assert_equal EVERYTHING, run.explained_by(DEP18)
    assert_predicate run.explained_by(DEP18), :frozen?
    assert(run.explained_by(DEP18).each_value.all?(&:frozen?))
  end

  def test_explained_by_covers_a_reported_exclusion_when_absent
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001]).merge("exclusion" => []) }))

    assert run.readable?, run.reason
    assert_equal EVERYTHING.merge("exclusion" => ALL_FACTS), run.explained_by(DEP18)
  end

  def test_explained_by_returns_the_listed_fact_keys_of_each_population_frozen
    run = Run.from_h(document({ GOOD => measure(%w[pt-001], explained_by: LAB_IN_NUMERATOR), DEP18 => measure([]) }))
    listed = run.explained_by(GOOD)

    assert run.readable?, run.reason
    assert_equal LAB_IN_NUMERATOR, listed
    assert_instance_of Hash, listed
    assert_predicate listed, :frozen?
    assert(listed.each_key.all?(&:frozen?))
    assert(listed.each_value.all?(&:frozen?))
    assert(listed.each_value.all? { |facts| facts.all?(&:frozen?) })
    assert_equal EVERYTHING, run.explained_by(DEP18)
  end

  def test_explained_by_may_list_no_facts_for_a_population
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: { "denominator" => [], "numerator" => NO_LAB }) }))

    assert run.readable?, run.reason
    assert_equal [], run.explained_by(DEP18)["denominator"]
    assert_equal NO_LAB, run.explained_by(DEP18)["numerator"]
  end

  def test_explained_by_may_leave_a_population_out_and_then_lists_no_fact_for_it
    [ {}, { "numerator" => NO_LAB } ].each do |listed|
      run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: listed) }))

      assert run.readable?, "#{listed.inspect}: #{run.reason.inspect}"
      assert_kind_of Hash, run.explained_by(DEP18), listed.inspect
      assert_equal [], run.explained_by(DEP18).fetch("denominator", []), listed.inspect
      assert_equal listed.fetch("numerator", []), run.explained_by(DEP18).fetch("numerator", []), listed.inspect
    end
  end

  def test_explained_by_is_nil_for_an_unknown_label_or_an_unreadable_run
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: NO_LAB_ANYWHERE) }))

    assert_equal NO_LAB_ANYWHERE, run.explained_by(DEP18)
    assert_nil run.explained_by("Not A Measure")
    assert_nil Run.unreadable("broken file").explained_by(DEP18)
  end

  def test_explained_by_does_not_share_state_with_the_source_document
    facts = [ +"visit", +"clinic_mapped" ]
    listed = { +"denominator" => facts }
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: listed) }))
    facts << "lab_in_taxonomy"
    facts.first << "-changed"
    listed["numerator"] = [ "visit" ]

    assert_equal %w[visit clinic_mapped], run.explained_by(DEP18)["denominator"]
    assert_equal [], run.explained_by(DEP18).fetch("numerator", [])
    refute_predicate listed, :frozen?
    refute_predicate facts, :frozen?
  end

  # -- validation ------------------------------------------------------------

  def test_explained_by_that_is_not_an_object_is_unreadable
    assert_readable_with NO_LAB_ANYWHERE
    [ nil, NO_LAB, [], "visit", true, 4, [ [ "denominator", NO_LAB ] ] ].each do |value|
      assert_unreadable_with value
    end
  end

  def test_explained_by_with_an_unknown_population_key_is_unreadable
    assert_readable_with NO_LAB_ANYWHERE
    [ "initial_population", "explained_by", "Denominator", "", :denominator, nil, 1 ].each do |key|
      assert_unreadable_with({ "denominator" => NO_LAB, key => NO_LAB })
    end
  end

  def test_explained_by_for_a_population_the_measure_does_not_report_is_unreadable
    listed = { "denominator" => NO_LAB, "exclusion" => NO_LAB }
    reported = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: listed).merge("exclusion" => []) }))

    assert reported.readable?, reported.reason
    assert_equal listed, reported.explained_by(DEP18)
    assert_unreadable_with listed
    assert_unreadable_with({ "exclusion" => [] })
  end

  def test_explained_by_with_a_population_that_is_not_an_array_is_unreadable
    assert_readable_with NO_LAB_ANYWHERE
    [ nil, "visit", { "visit" => true }, true, 4 ].each do |value|
      assert_unreadable_with({ "denominator" => NO_LAB, "numerator" => value })
    end
  end

  def test_explained_by_with_an_unknown_fact_key_is_unreadable
    assert_readable_with NO_LAB_ANYWHERE
    [ %w[visit weather], [ "" ], [ "missing visit" ], [ "denominator" ] ].each do |facts|
      assert_unreadable_with({ "denominator" => facts, "numerator" => NO_LAB })
    end
  end

  def test_explained_by_with_an_entry_that_is_not_a_string_is_unreadable
    assert_readable_with NO_LAB_ANYWHERE
    [ nil, 1, true, [ "visit" ], { "visit" => true }, :visit ].each do |entry|
      assert_unreadable_with({ "denominator" => NO_LAB, "numerator" => [ "visit", entry ] })
    end
  end

  def test_explained_by_with_a_duplicate_is_unreadable
    assert_readable_with NO_LAB_ANYWHERE
    assert_unreadable_with({ "denominator" => %w[visit clinic_mapped visit], "numerator" => NO_LAB })
    assert_unreadable_with({ "denominator" => NO_LAB, "numerator" => %w[lab_in_taxonomy lab_in_taxonomy] })
  end

  def test_another_unknown_measure_key_stays_unreadable
    assert_readable_with NO_LAB_ANYWHERE
    body = measure(%w[pt-001], explained_by: NO_LAB_ANYWHERE).merge("explains" => NO_LAB_ANYWHERE)

    refute Run.from_h(document({ DEP18 => body })).readable?
  end

  # -- to_h ------------------------------------------------------------------

  def test_to_h_round_trips_explained_by_and_leaves_it_out_where_absent
    source = document({
      DEP18 => measure(%w[pt-001], explained_by: { "numerator" => NO_LAB }),
      GOOD => measure(%w[pt-001], numerator: %w[pt-001])
    })
    run = Run.from_h(source)

    assert run.readable?, run.reason
    assert_equal source, run.to_h
    assert_equal({ "numerator" => NO_LAB }, run.to_h["measures"][DEP18]["explained_by"])
    refute run.to_h["measures"][GOOD].key?("explained_by")

    copy = Run.from_h(JSON.parse(run.to_json))

    assert copy.readable?, copy.reason
    assert_equal NO_LAB, copy.explained_by(DEP18)["numerator"]
    assert_equal EVERYTHING, copy.explained_by(GOOD)
    assert_equal source, copy.to_h
  end

  def test_to_h_returns_an_independent_copy_of_explained_by
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: NO_LAB_ANYWHERE) }))
    copy = run.to_h["measures"][DEP18]["explained_by"]
    copy["denominator"] << "lab_in_taxonomy"
    copy.delete("numerator")

    assert_equal NO_LAB_ANYWHERE, run.explained_by(DEP18)
    assert_equal NO_LAB_ANYWHERE, run.to_h["measures"][DEP18]["explained_by"]
  end

  def test_explained_by_is_not_a_population
    run = Run.from_h(document({ DEP18 => measure(%w[pt-001], explained_by: NO_LAB_ANYWHERE) }))

    assert run.readable?, run.reason
    refute run.reports?(DEP18, "explained_by")
    assert_nil run.population(DEP18, "explained_by")
    assert_equal %w[pt-001], run.population(DEP18, "denominator")
  end

  # -- comparison: a fact explains a move only in a population that reads it --

  def test_a_lab_change_does_not_explain_a_move_in_a_measure_that_reads_no_labs
    before, after = lab_change_runs
    result = Rook::Continuity.compare(before, after).to_h
    row = difference(result, DEP18, "denominator")

    assert_equal "determined", result["status"]
    assert_equal "left", row["change"]
    assert_unexplained row
    assert_equal 1, measure_row(result, DEP18)["unexplained_count"]
  end

  def test_a_lab_change_explains_a_move_in_the_population_that_reads_labs
    before, after = lab_change_runs
    result = Rook::Continuity.compare(before, after).to_h
    row = difference(result, GOOD, "numerator")

    assert_equal "left", row["change"]
    assert_equal true, row["explained"]
    assert_equal [ "lab code not in the taxonomy" ], row["reasons"]
    assert_equal({ "lab_in_taxonomy" => { "before" => true, "after" => false } }, row["differing_facts"])
  end

  # The same fact, the same measure, the same patient: the numerator reads
  # labs, the denominator does not.
  def test_a_fact_listed_for_the_numerator_does_not_explain_a_denominator_move
    before, after = lab_change_runs
    result = Rook::Continuity.compare(before, after).to_h

    assert_unexplained difference(result, GOOD, "denominator")
    assert_equal true, difference(result, GOOD, "numerator")["explained"]
    assert_equal 1, measure_row(result, GOOD)["unexplained_count"]
    assert_equal 3, result["difference_count"]
    assert_equal 2, result["unexplained_count"]
  end

  def test_a_fact_listed_for_the_denominator_does_not_explain_a_numerator_move
    listed = { "denominator" => %w[visit], "numerator" => %w[beneficiary_status] }
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: listed, numerator: %w[pt-001])
    after = run_with("epic-after", [], ALL_TRUE.merge("visit" => false), explained_by: listed)
    result = Rook::Continuity.compare(before, after).to_h

    assert_equal [ "missing visit" ], difference(result, DEP18, "denominator")["reasons"]
    assert_unexplained difference(result, DEP18, "numerator")
  end

  def test_only_the_allowed_facts_are_reported_when_several_differ
    changed = ALL_TRUE.merge("visit" => false, "lab_in_taxonomy" => false)
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: NO_LAB_ANYWHERE)
    after = run_with("epic-after", [], changed, explained_by: NO_LAB_ANYWHERE)
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal true, row["explained"]
    assert_equal [ "missing visit" ], row["reasons"]
    assert_equal({ "visit" => { "before" => true, "after" => false } }, row["differing_facts"])
  end

  def test_a_fact_must_be_listed_for_the_population_by_both_runs
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: denominator_only(%w[visit lab_in_taxonomy]))
    after = run_with("epic-after", [], ALL_FALSE, explained_by: denominator_only(%w[lab_in_taxonomy beneficiary_status]))
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal true, row["explained"]
    assert_equal [ "lab code not in the taxonomy" ], row["reasons"]
    assert_equal %w[lab_in_taxonomy], row["differing_facts"].keys
  end

  def test_a_fact_one_run_lists_for_another_population_is_not_listed_by_both
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: { "denominator" => %w[visit], "numerator" => [] })
    after = run_with("epic-after", [], ALL_FALSE, explained_by: { "denominator" => [], "numerator" => %w[visit] })

    assert_unexplained difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")
  end

  def test_runs_with_disjoint_lists_explain_nothing
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: denominator_only(%w[visit clinic_mapped]))
    after = run_with("epic-after", [], ALL_FALSE, explained_by: denominator_only(%w[lab_in_taxonomy beneficiary_status]))

    assert_unexplained difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")
  end

  def test_a_run_without_explained_by_allows_all_four_so_the_other_run_decides
    listed = denominator_only(%w[beneficiary_status])
    unlisted_before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: nil)
    listed_before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: listed)
    unlisted_after = run_with("epic-after", [], ALL_FALSE, explained_by: nil)
    listed_after = run_with("epic-after", [], ALL_FALSE, explained_by: listed)

    [ [ unlisted_before, listed_after ], [ listed_before, unlisted_after ] ].each do |before, after|
      row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

      assert_equal [ "absent beneficiary status" ], row["reasons"]
      assert_equal %w[beneficiary_status], row["differing_facts"].keys
    end
  end

  # First-slice runs carry no explained_by and keep their meaning: every fact
  # may explain a move in every population.
  def test_two_runs_without_explained_by_allow_all_four_in_every_population
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: nil, numerator: %w[pt-001])
    after = run_with("epic-after", [], ALL_FALSE, explained_by: nil)
    result = Rook::Continuity.compare(before, after).to_h

    %w[denominator numerator].each do |population|
      row = difference(result, DEP18, population)

      assert_equal Run::REASON_CODES.values.sort, row["reasons"], population
      assert_equal ALL_FACTS.sort, row["differing_facts"].keys.sort, population
    end
    assert_equal 0, result["unexplained_count"]
  end

  # Fail closed: a run that says what explains its numerator and nothing
  # about its denominator has said that nothing explains the denominator.
  def test_a_population_left_out_of_explained_by_is_explained_by_nothing
    numerator_only = { "numerator" => ALL_FACTS }
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: numerator_only, numerator: %w[pt-001])
    after = run_with("epic-after", [], ALL_FALSE, explained_by: numerator_only)
    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_unexplained difference(result, DEP18, "denominator")
    assert_equal Run::REASON_CODES.values.sort, difference(result, DEP18, "numerator")["reasons"]
    assert_equal 1, result["unexplained_count"]
  end

  def test_a_population_left_out_by_one_run_is_explained_by_nothing_whatever_the_other_says
    numerator_only = { "numerator" => ALL_FACTS }
    [ [ numerator_only, nil ], [ nil, numerator_only ], [ numerator_only, EVERYTHING ], [ {}, nil ] ].each do |first, second|
      before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: first)
      after = run_with("epic-after", [], ALL_FALSE, explained_by: second)
      result = Rook::Continuity.compare(before, after).to_h

      assert_unexplained difference(result, DEP18, "denominator")
      assert_equal 1, result["unexplained_count"], [ first, second ].inspect
    end
  end

  def test_an_empty_list_explains_nothing
    before = run_with("rpms-before", %w[pt-001], ALL_TRUE, explained_by: denominator_only([]))
    after = run_with("epic-after", [], ALL_FALSE, explained_by: EVERYTHING)
    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_unexplained difference(result, DEP18, "denominator")
    assert_equal 1, result["unexplained_count"]
  end

  def test_a_fact_that_is_not_allowed_does_not_explain_entering_either
    entered = ALL_FALSE.merge("lab_in_taxonomy" => true)
    before = run_with("rpms-before", [], ALL_FALSE, explained_by: NO_LAB_ANYWHERE)
    after = run_with("epic-after", %w[pt-001], entered, explained_by: NO_LAB_ANYWHERE)
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal "entered", row["change"]
    assert_unexplained row

    after = run_with("epic-after", %w[pt-001], entered.merge("visit" => true), explained_by: NO_LAB_ANYWHERE)
    row = difference(Rook::Continuity.compare(before, after).to_h, DEP18, "denominator")

    assert_equal [ "missing visit" ], row["reasons"]
  end

  def test_an_exclusion_move_is_explained_only_by_the_facts_listed_for_the_exclusion
    listed = { "denominator" => %w[visit], "exclusion" => %w[beneficiary_status] }
    changed = ALL_FALSE.merge("visit" => true, "beneficiary_status" => true)
    before = Run.from_h(document(
      { DEP18 => measure([], explained_by: listed).merge("exclusion" => []) }, patients: { "pt-001" => ALL_FALSE.dup }
    ))
    after = Run.from_h(document(
      { DEP18 => measure(%w[pt-001], explained_by: listed).merge("exclusion" => %w[pt-001]) },
      source: "epic-after", patients: { "pt-001" => changed }
    ))

    assert before.readable?, before.reason
    assert after.readable?, after.reason
    result = Rook::Continuity.compare(before, after).to_h

    assert_equal [ "absent beneficiary status" ], difference(result, DEP18, "exclusion")["reasons"]
    assert_equal [ "missing visit" ], difference(result, DEP18, "denominator")["reasons"]
  end

  private

  def measure(denominator, numerator: [], explained_by: nil)
    body = { "denominator" => denominator, "numerator" => numerator }
    body["explained_by"] = explained_by unless explained_by.nil?
    body
  end

  def denominator_only(facts)
    { "denominator" => facts }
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

  def assert_unexplained(row)
    assert_equal false, row["explained"]
    assert_equal [], row["reasons"]
    assert_equal({}, row["differing_facts"])
  end

  # One Depression Screening 18+ run over pt-001 with the given facts.
  def run_with(source, denominator, facts, explained_by:, numerator: [])
    run = Run.from_h(document(
      { DEP18 => measure(denominator, numerator: numerator, explained_by: explained_by) },
      source: source, patients: { "pt-001" => facts.dup }
    ))

    assert run.readable?, run.reason
    run
  end

  # pt-001's lab stops being in the taxonomy and nothing else about the
  # patient changes. The patient leaves the Depression Screening 18+
  # denominator and both Good Glycemic Control populations.
  def lab_change_runs
    before = Run.from_h(document(
      {
        DEP18 => measure(%w[pt-001], explained_by: NO_LAB_ANYWHERE),
        GOOD => measure(%w[pt-001], numerator: %w[pt-001], explained_by: LAB_IN_NUMERATOR)
      }
    ))
    after = Run.from_h(document(
      { DEP18 => measure([], explained_by: NO_LAB_ANYWHERE), GOOD => measure([], explained_by: LAB_IN_NUMERATOR) },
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
