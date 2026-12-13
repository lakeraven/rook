# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "date"
require_relative "gpra_resources"

# rook#141, PR #250: the decision on lab_in_taxonomy. When a patient has any
# lab that is not mapped to the taxonomy, the fact reads unknown (nil) for
# that patient, never true or false. Adding or removing an A1c next to an
# unchanged local-coded lab then leaves the fact at unknown instead of
# flipping it, and a difference explained only by an unknown fact is reported
# as unexplained.
#
# An unmapped lab is a laboratory-category Observation whose FIRST coding's
# system is not LOINC, whatever its date. Without one, the fact is true when
# the evaluation has an A1c candidate in the period and unknown otherwise.
# Synthetic patients only.
class Rook::Continuity::RunFromGpraLabUnknownTest < Minitest::Test
  include ContinuityGpraResources

  UNEXPLAINED = { "explained" => false, "reasons" => [], "differing_facts" => {} }.freeze
  GLUCOSE = "2345-7"
  CHOLESTEROL = "2093-3"
  LOCAL = { "system" => LOCAL_LAB_SYSTEM, "code" => "LAB-X" }.freeze

  # -- an unmapped lab makes the fact unknown --------------------------------

  def test_a_local_coded_lab_beside_an_a1c_in_the_period_is_unknown
    run = build(patient("pt-001"), encounter("pt-001"), a1c, local_lab)

    assert run.readable?, run.reason
    assert_unknown run
  end

  def test_a_local_coded_lab_alone_is_unknown
    run = build(patient("pt-001"), encounter("pt-001"), local_lab)

    assert run.readable?, run.reason
    assert_unknown run
  end

  def test_an_a1c_recoded_to_another_system_is_unknown
    {
      "a local code" => lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C"),
      "the A1c code in a local system" => lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "4548-4")
    }.each do |name, recoded|
      run = build(patient("pt-001"), encounter("pt-001"), recoded)

      assert run.readable?, "#{name}: #{run.reason.inspect}"
      assert_unknown run, name
    end
  end

  def test_an_unmapped_lab_wins_over_every_kind_of_a1c_candidate
    candidates = {
      "an A1c lab" => a1c,
      "an uncategorised A1c" => a1c.except("category"),
      "an A1c CPT" => a1c_procedure("pt-001")
    }
    candidates.each do |name, candidate|
      assert_equal [ true ], [ fact(build(patient("pt-001"), candidate), "lab_in_taxonomy") ], name
      assert_unknown build(patient("pt-001"), candidate, local_lab), name
    end
  end

  def test_a_local_lab_outside_the_period_beside_an_in_period_a1c_is_unknown
    [ PERIOD.first - 1, PERIOD.last + 1, PERIOD.first - 400 ].each do |date|
      run = build(patient("pt-001"), encounter("pt-001"), a1c, local_lab(date: date))

      assert run.readable?, "#{date}: #{run.reason.inspect}"
      assert_unknown run, date.iso8601
    end
  end

  def test_an_undated_local_lab_beside_an_in_period_a1c_is_unknown
    run = build(patient("pt-001"), encounter("pt-001"), a1c, local_lab(date: nil))

    assert run.readable?, run.reason
    assert_unknown run
  end

  def test_a_local_lab_is_unknown_on_the_period_boundaries_too
    [ PERIOD.first, PERIOD.last ].each do |date|
      assert_unknown build(patient("pt-001"), a1c, local_lab(date: date)), date.iso8601
      assert_unknown build(patient("pt-001"), local_lab(date: date)), date.iso8601
    end
  end

  def test_a_local_lab_dated_only_by_issued_is_unknown_beside_an_a1c
    [ PERIOD.first + 5, PERIOD.last + 10 ].each do |issued|
      issued_only = local_lab(date: nil).merge("issued" => issued.iso8601)

      assert_unknown build(patient("pt-001"), a1c, issued_only), issued.iso8601
    end
  end

  # Unmapped is decided by the FIRST coding, as the evaluation reads a lab.
  def test_an_unmapped_lab_is_one_whose_first_coding_is_not_in_the_loinc_system
    glucose = { "system" => T::LOINC, "code" => GLUCOSE }
    {
      "a local system" => [ { "coding" => [ LOCAL ] }, nil ],
      "local first, LOINC second" => [ { "coding" => [ LOCAL, glucose ] }, nil ],
      "a coding without a system" => [ { "coding" => [ { "code" => GLUCOSE } ] }, nil ],
      "no coding" => [ { "text" => "glucose" }, nil ],
      "an empty coding list" => [ { "coding" => [] }, nil ],
      "LOINC first, local second" => [ { "coding" => [ glucose, LOCAL ] }, true ]
    }.each do |name, (code, expected)|
      other = lab("pt-001", id: "lab-other", value: 101).merge("code" => code)
      run = build(patient("pt-001"), encounter("pt-001"), a1c, other)

      assert run.readable?, "#{name}: #{run.reason.inspect}"
      assert_equal [ expected ], [ fact(run, "lab_in_taxonomy") ], name
    end
    without_code = lab("pt-001", id: "lab-other").except("code")

    assert_unknown build(patient("pt-001"), a1c, without_code), "no code"
  end

  # -- per patient -----------------------------------------------------------

  def test_an_unmapped_lab_makes_only_its_own_patient_unknown
    run = build(
      patient("pt-001"), encounter("pt-001"), a1c, local_lab,
      patient("pt-002"), encounter("pt-002"), a1c("pt-002"),
      patient("pt-003"), encounter("pt-003")
    )

    assert run.readable?, run.reason
    assert_unknown run
    assert_equal [ true ], [ fact(run, "lab_in_taxonomy", "pt-002") ]
    assert_nil fact(run, "lab_in_taxonomy", "pt-003")
  end

  # -- the finding's reproduction --------------------------------------------

  # Gate finding 1: an unchanged local-coded lab sits next to an A1c. Removing
  # the A1c used to flip the fact from true to false and "explain" a change no
  # lab mapping caused.
  def test_removing_an_a1c_beside_an_unchanged_local_coded_lab_is_unexplained
    before = build(diabetic("pt-001", a1c: 6.5), local_lab)
    after = build(without_observations(diabetic("pt-001", a1c: 6.5)), local_lab, source: "epic-after")

    assert before.readable?, before.reason
    assert after.readable?, after.reason
    assert_unknown before, "before"
    assert_unknown after, "after"
    assert_equal %w[pt-001], before.population(GOOD, "numerator")
    assert_equal [], after.population(GOOD, "numerator")
    assert_equal %w[pt-001], after.population(GOOD, "denominator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal [ row("numerator", "left").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal 1, measure(result, GOOD)["unexplained_count"]
    assert_equal result["difference_count"], result["unexplained_count"]
    assert_operator result["unexplained_count"], :>=, 1
    refute_any_lab_reason result
  end

  # The converse: the A1c is added beside the unchanged local-coded lab.
  def test_adding_an_a1c_beside_an_unchanged_local_coded_lab_is_unexplained
    before = build(without_observations(diabetic("pt-001", a1c: 6.5)), local_lab)
    after = build(diabetic("pt-001", a1c: 6.5), local_lab, source: "epic-after")

    assert_unknown before, "before"
    assert_unknown after, "after"
    assert_equal [], before.population(GOOD, "numerator")
    assert_equal %w[pt-001], after.population(GOOD, "numerator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal [ row("numerator", "entered").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal 1, measure(result, GOOD)["unexplained_count"]
    assert_equal result["difference_count"], result["unexplained_count"]
    refute_any_lab_reason result
  end

  def test_the_reproduction_holds_for_an_undated_or_out_of_period_local_lab
    { "undated" => nil, "before the period" => PERIOD.first - 30 }.each do |name, date|
      unchanged = local_lab(date: date)
      before = build(diabetic("pt-001", a1c: 6.5), unchanged)
      after = build(without_observations(diabetic("pt-001", a1c: 6.5)), unchanged, source: "epic-after")

      assert_unknown before, "#{name} before"
      assert_unknown after, "#{name} after"

      result = Rook::Continuity.compare(before, after).to_h

      assert_equal [ row("numerator", "left").merge(UNEXPLAINED) ], differences(result, GOOD), name
      assert_equal result["difference_count"], result["unexplained_count"], name
    end
  end

  # An A1c whose result moved beside an unchanged local-coded lab: the fact is
  # unknown on both sides, so it is not offered as the reason either.
  def test_a_changed_a1c_result_beside_an_unchanged_local_coded_lab_is_unexplained
    before = build(diabetic("pt-001", a1c: 6.5), local_lab)
    after = build(diabetic("pt-001", a1c: 9.5), local_lab, source: "epic-after")

    assert_unknown before, "before"
    assert_unknown after, "after"

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal [ row("numerator", "left").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal [ row("numerator", "entered").merge(UNEXPLAINED) ], differences(result, POOR)
    assert_equal 2, result["unexplained_count"]
  end

  # -- a recoded A1c is unknown, so its difference is unexplained ------------

  def test_an_a1c_recoded_to_a_local_system_that_leaves_the_numerator_is_unexplained
    before = build(diabetic("pt-001", a1c: 7.1))
    after = build(diabetic("pt-001", a1c: 7.1, lab_system: LOCAL_LAB_SYSTEM, lab_code: "LAB-A1C"), source: "epic-after")

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_unknown after, "after"
    assert_equal %w[pt-001], before.population(GOOD, "numerator")
    assert_equal [], after.population(GOOD, "numerator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal [ row("numerator", "left").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal 1, result["unexplained_count"]
    refute_any_lab_reason result
  end

  def test_a_recoded_a1c_is_unexplained_after_a_round_trip_through_json_too
    before = build(diabetic("pt-001", a1c: 7.1))
    after = build(diabetic("pt-001", a1c: 7.1, lab_system: LOCAL_LAB_SYSTEM, lab_code: "LAB-A1C"), source: "epic-after")
    copies = [ before, after ].map { |run| Run.from_h(JSON.parse(run.to_json)) }

    assert_nil copies.last.patient_facts("pt-001").fetch("lab_in_taxonomy")

    result = Rook::Continuity.compare(*copies).to_h

    assert_equal [ row("numerator", "left").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal 1, result["unexplained_count"]
  end

  # -- without an unmapped lab the fact follows the evaluation's A1c ---------

  def test_a_glucose_lab_beside_an_a1c_is_true
    run = build(patient("pt-001"), encounter("pt-001"), a1c, lab("pt-001", id: "lab-glucose", code: GLUCOSE, value: 101))

    assert_equal [ true ], [ fact(run, "lab_in_taxonomy") ]
  end

  def test_loinc_labs_that_are_not_an_a1c_are_mapped_not_unmapped
    glucose = lab("pt-001", id: "lab-glucose", code: GLUCOSE, value: 101)
    cholesterol = lab("pt-001", id: "lab-chol", code: CHOLESTEROL, value: 180)

    assert_equal [ true ], [ fact(build(patient("pt-001"), a1c, glucose, cholesterol), "lab_in_taxonomy") ]
    assert_nil fact(build(patient("pt-001"), glucose, cholesterol), "lab_in_taxonomy")
    assert_equal [ true ], [ fact(build(patient("pt-001"), a1c, glucose.merge("effectiveDateTime" => nil)), "lab_in_taxonomy") ]
  end

  def test_an_a1c_only_is_true
    assert_equal [ true ], [ fact(build(patient("pt-001"), encounter("pt-001"), a1c), "lab_in_taxonomy") ]
    assert_equal [ true ], [ fact(build(diabetic("pt-001", a1c: 7.1)), "lab_in_taxonomy") ]
  end

  def test_no_labs_is_unknown
    assert_nil fact(build(patient("pt-001"), encounter("pt-001")), "lab_in_taxonomy")
    assert_nil fact(build(patient("pt-001")), "lab_in_taxonomy")
  end

  def test_an_a1c_outside_the_period_or_undated_is_unknown
    [ PERIOD.first - 1, PERIOD.last + 1, nil ].each do |date|
      assert_nil fact(build(patient("pt-001"), a1c("pt-001", date: date)), "lab_in_taxonomy"), date.inspect
    end
  end

  def test_a_vital_beside_an_a1c_is_true
    run = build(patient("pt-001"), encounter("pt-001"), a1c, vital)

    assert run.readable?, run.reason
    assert_equal [ true ], [ fact(run, "lab_in_taxonomy") ]
  end

  # Only a laboratory-category Observation is a lab for this rule.
  def test_local_coded_observations_that_are_not_laboratory_leave_an_a1c_true
    wrong_system = [ { "coding" => [ { "system" => LOCAL_LAB_SYSTEM, "code" => "laboratory" } ] } ]
    {
      "a vital" => vital,
      "uncategorised" => local_lab.except("category"),
      "laboratory in another category system" => local_lab.merge("category" => wrong_system),
      "an empty category" => local_lab.merge("category" => [])
    }.each do |name, observation|
      run = build(patient("pt-001"), encounter("pt-001"), a1c, observation)

      assert run.readable?, "#{name}: #{run.reason.inspect}"
      assert_equal [ true ], [ fact(run, "lab_in_taxonomy") ], name
      assert_nil fact(build(patient("pt-001"), observation), "lab_in_taxonomy"), name
    end
  end

  def test_an_uncategorised_a1c_still_counts_as_an_a1c_candidate
    run = build(patient("pt-001"), encounter("pt-001"), a1c.except("category"))

    assert_equal [ true ], [ fact(run, "lab_in_taxonomy") ]
  end

  # -- never false -----------------------------------------------------------

  def test_from_gpra_never_yields_false_for_lab_in_taxonomy
    never_false_cases.each do |name, resources|
      run = build(patient("pt-001"), encounter("pt-001"), *resources)

      assert run.readable?, "#{name}: #{run.reason.inspect}"
      value = fact(run, "lab_in_taxonomy")

      refute_equal [ false ], [ value ], name
      assert_includes [ true, nil ], value, name
      refute_includes run.to_h["patients"].values.map { |facts| facts["lab_in_taxonomy"] }, false, name
    end
  end

  def test_a_run_of_many_patients_has_no_false_lab_fact
    run = build(
      diabetic("pt-001", a1c: 7.1),
      diabetic("pt-002", a1c: 7.1, lab_system: LOCAL_LAB_SYSTEM, lab_code: "LAB-A1C"),
      diabetic("pt-003", a1c: 9.5), local_lab("pt-003"),
      without_observations(diabetic("pt-004", a1c: 7.1)), local_lab("pt-004", date: nil),
      patient("pt-005"), encounter("pt-005")
    )

    assert run.readable?, run.reason
    assert_equal(
      { "pt-001" => true, "pt-002" => nil, "pt-003" => nil, "pt-004" => nil, "pt-005" => nil },
      run.to_h["patients"].transform_values { |facts| facts.fetch("lab_in_taxonomy") }
    )
  end

  # -- data problems are unchanged -------------------------------------------

  # Each of these is unreadable under the rule this decision replaces, and
  # stays so: an unmapped lab reads unknown, it does not hide a bad date.
  def test_an_unparseable_date_on_an_unmapped_lab_is_still_unreadable
    %w[effectiveDateTime issued].each do |field|
      bad = local_lab(date: nil).merge(field => "June")

      assert_unreadable build(patient("pt-001"), encounter("pt-001"), bad), field
    end
  end

  def test_an_unparseable_date_on_a_lab_beside_an_unmapped_lab_is_still_unreadable
    {
      "an A1c beside a local lab" => [ a1c.merge("effectiveDateTime" => "2025-13-45"), local_lab ],
      "an A1c beside an undated local lab" => [ a1c.merge("issued" => "June"), local_lab(date: nil) ],
      "a glucose lab alone" => [ lab("pt-001", id: "lab-glucose", code: GLUCOSE).merge("effectiveDateTime" => "soon") ]
    }.each do |name, resources|
      assert_unreadable build(patient("pt-001"), encounter("pt-001"), *resources), name
    end
  end

  private

  def a1c(patient_id = "pt-001", date: Date.new(2025, 6, 1))
    lab(patient_id, id: "lab-a1c-#{patient_id}", code: "4548-4", date: date)
  end

  def local_lab(patient_id = "pt-001", id: nil, date: Date.new(2025, 6, 1))
    lab(patient_id, id: id || "lab-local-#{patient_id}", system: LOCAL_LAB_SYSTEM, code: "LAB-X", date: date, value: 12)
  end

  def vital(patient_id = "pt-001")
    lab(patient_id, id: "vital-#{patient_id}", system: LOCAL_LAB_SYSTEM, code: "VITAL-X", value: 72).merge(
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY, "code" => "vital-signs" } ] } ]
    )
  end

  def without_observations(resources)
    resources.reject { |resource| resource["resourceType"] == "Observation" }
  end

  def never_false_cases
    glucose = lab("pt-001", id: "lab-glucose", code: GLUCOSE, value: 101)
    {
      "no labs" => [],
      "an A1c only" => [ a1c ],
      "a local lab only" => [ local_lab ],
      "a local lab beside an A1c" => [ a1c, local_lab ],
      "a local lab outside the period beside an A1c" => [ a1c, local_lab(date: PERIOD.first - 1) ],
      "an undated local lab beside an A1c" => [ a1c, local_lab(date: nil) ],
      "an undated local lab only" => [ local_lab(date: nil) ],
      "a recoded A1c" => [ lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "4548-4") ],
      "a lab without a code" => [ lab("pt-001").except("code") ],
      "a lab without a coding system" => [ lab("pt-001").merge("code" => { "coding" => [ { "code" => "4548-4" } ] }) ],
      "a glucose lab beside an A1c" => [ a1c, glucose ],
      "a glucose lab only" => [ glucose ],
      "a glucose lab beside a local lab" => [ glucose, local_lab ],
      "a vital beside an A1c" => [ a1c, vital ],
      "a vital only" => [ vital ],
      "a local lab beside an A1c outside the period" => [ a1c("pt-001", date: PERIOD.first - 1), local_lab ],
      "a local lab beside an undated A1c" => [ a1c("pt-001", date: nil), local_lab ],
      "a local lab beside an A1c CPT" => [ a1c_procedure("pt-001"), local_lab ],
      "a local lab beside an A1c CPT outside the period" => [ a1c_procedure("pt-001", date: PERIOD.first - 1), local_lab ]
    }
  end

  def assert_unknown(run, message = nil)
    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ], message
  end

  def row(population, change)
    { "patient_key" => "pt-001", "population" => population, "change" => change }
  end

  def measure(result, label)
    found = result["measures"].find { |entry| entry["measure"] == label }

    assert found, "no measure row for #{label}: #{result["reason"].inspect}"
    found
  end

  def differences(result, label)
    measure(result, label)["differences"]
  end

  def refute_any_lab_reason(result)
    result["measures"].each do |entry|
      entry["differences"].each do |difference|
        refute_includes difference["reasons"], "lab code not in the taxonomy", entry["measure"]
        refute difference["differing_facts"].key?("lab_in_taxonomy"), entry["measure"]
      end
    end
  end
end
