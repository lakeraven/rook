# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
require "rook/continuity"
require "date"
require "json"
require_relative "gpra_resources"

# rook#141, second slice, second review round. A fact may differ between two
# runs only when that difference is a way the evaluation's result could
# change, and it explains a move only in a population that reads it. Patient
# ids and the period are held to their types, and a bug in the evaluation is
# raised, not reported as unreadable data. Synthetic patients only.
class Rook::Continuity::RunFromGpraCausalFactsTest < Minitest::Test
  include ContinuityGpraResources

  ALL_FACTS = %w[visit clinic_mapped lab_in_taxonomy beneficiary_status].freeze
  NO_LAB = %w[visit clinic_mapped beneficiary_status].freeze
  UNEXPLAINED = { "explained" => false, "reasons" => [], "differing_facts" => {} }.freeze

  # -- clinic_mapped is causal -----------------------------------------------

  # The gate's reproduction: the patient leaves the User Population because
  # the GPRA community extension is gone. The encounter still counts as a
  # visit by its class, so its lost clinic code is not the explanation.
  def test_a_lost_clinic_code_on_an_encounter_that_keeps_its_class_does_not_explain_leaving
    before = build(patient("pt-001"), encounter("pt-001"))
    after = build(patient("pt-001", community: false), encounter("pt-001", clinic: nil), source: "epic-after")

    assert_equal true, fact(before, "clinic_mapped")
    assert_equal true, fact(after, "clinic_mapped")
    assert_equal true, fact(after, "visit")
    assert_equal %w[pt-001], before.population(DEP18, "denominator")
    assert_equal [], after.population(DEP18, "denominator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal [ left("denominator").merge(UNEXPLAINED) ], differences(result, DEP18)
    assert_equal 1, result["unexplained_count"]
  end

  def test_an_encounter_that_lost_its_class_and_clinic_code_explains_leaving
    before = build(patient("pt-001"), encounter("pt-001"))
    after = build(patient("pt-001"), unmapped_encounter("pt-001"), source: "epic-after")
    result = Rook::Continuity.compare(before, after).to_h

    assert_equal [ false ], [ fact(after, "clinic_mapped") ]
    assert_equal(
      [ left("denominator").merge(
        "explained" => true, "reasons" => [ "missing visit", "unmapped clinic" ],
        "differing_facts" => {
          "visit" => { "before" => true, "after" => false },
          "clinic_mapped" => { "before" => true, "after" => false }
        }
      ) ],
      differences(result, DEP18)
    )
    assert_equal 0, result["unexplained_count"]
  end

  # The class is what the evaluation reads: without it there is no visit, and
  # the kept clinic code says the encounter was mapped.
  def test_an_encounter_that_lost_only_its_class_is_a_missing_visit_not_an_unmapped_clinic
    before = build(patient("pt-001"), encounter("pt-001"))
    after = build(patient("pt-001"), encounter("pt-001", klass: nil), source: "epic-after")
    rows = differences(Rook::Continuity.compare(before, after).to_h, DEP18)

    assert_equal true, fact(after, "clinic_mapped")
    assert_equal [ [ "missing visit" ] ], rows.map { |row| row["reasons"] }
  end

  # A patient who still has a qualifying visit did not lose one to the
  # mapping, whatever happened to another of their encounters.
  def test_an_unmapped_encounter_beside_a_remaining_visit_does_not_explain_leaving
    before = build(patient("pt-001"), encounter("pt-001", id: "enc-a"), encounter("pt-001", id: "enc-b"))
    after = build(
      patient("pt-001", community: false), encounter("pt-001", id: "enc-a"), unmapped_encounter("pt-001", id: "enc-b"),
      source: "epic-after"
    )
    result = Rook::Continuity.compare(before, after).to_h

    assert_equal true, fact(after, "clinic_mapped")
    assert_equal [ left("denominator").merge(UNEXPLAINED) ], differences(result, DEP18)
  end

  # -- lab_in_taxonomy is causal ---------------------------------------------

  # The gate's reproduction: the A1c result rose, and an unrelated glucose
  # lab was resulted too. The evaluation still recognises the A1c, so the
  # glucose lab's code is not why the patient left good control.
  def test_another_lab_beside_a_recognised_a1c_does_not_explain_a_changed_result
    before = build(diabetic("pt-001", a1c: 6.5))
    after = build(
      diabetic("pt-001", a1c: 9.5), lab("pt-001", id: "lab-glucose", code: "2345-7", value: 101), source: "epic-after"
    )

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal true, fact(after, "lab_in_taxonomy")
    assert_equal %w[pt-001], before.population(GOOD, "numerator")
    assert_equal [], after.population(GOOD, "numerator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal [ left("numerator").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal [ left("numerator").merge(UNEXPLAINED, "change" => "entered") ], differences(result, POOR)
    assert_equal 2, result["unexplained_count"]
  end

  # The decision on PR #250: the recoded A1c is a lab that is not mapped to
  # the taxonomy, so the fact is unknown after and the leave is unexplained.
  def test_an_a1c_recoded_to_a_local_code_beside_other_labs_leaves_the_numerator_unexplained
    glucose = lab("pt-001", id: "lab-glucose", code: "2345-7", value: 101)
    before = build(diabetic("pt-001", a1c: 7.1), glucose)
    after = build(
      diabetic("pt-001", a1c: 7.1, lab_system: LOCAL_LAB_SYSTEM, lab_code: "LAB-A1C"), glucose, source: "epic-after"
    )

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal [ nil ], [ fact(after, "lab_in_taxonomy") ]
    assert_equal %w[pt-001], before.population(GOOD, "numerator")
    assert_equal [], after.population(GOOD, "numerator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal [ left("numerator").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal 1, result["unexplained_count"]
  end

  def test_lab_in_taxonomy_is_true_for_an_a1c_cpt_in_the_period
    Rook::Crs::Terminology::A1C_CPT_BANDS.each do |code|
      run = build(patient("pt-001"), encounter("pt-001"), a1c_procedure("pt-001", code: code))

      assert run.readable?, "#{code}: #{run.reason.inspect}"
      assert_equal true, fact(run, "lab_in_taxonomy"), code
    end
  end

  def test_lab_in_taxonomy_agrees_with_the_evaluation_about_an_a1c_known_only_by_cpt
    resources = diabetic("pt-001", a1c: 7.1).reject { |resource| resource["resourceType"] == "Observation" }
    run = build(resources, a1c_procedure("pt-001", code: "3044F"))

    assert_equal %w[pt-001], run.population(GOOD, "numerator")
    assert_equal true, fact(run, "lab_in_taxonomy")
  end

  def test_lab_in_taxonomy_a1c_cpt_period_boundaries
    {
      PERIOD.first - 1 => nil,
      PERIOD.first => true,
      PERIOD.last => true,
      PERIOD.last + 1 => nil
    }.each do |date, expected|
      run = build(patient("pt-001"), encounter("pt-001"), a1c_procedure("pt-001", date: date))

      assert_equal [ expected ], [ fact(run, "lab_in_taxonomy") ], date.iso8601
    end
  end

  def test_lab_in_taxonomy_is_nil_for_a_procedure_that_is_not_an_a1c_cpt
    not_first = a1c_procedure("pt-001", id: "proc-b").tap do |procedure|
      procedure["code"]["coding"].unshift({ "system" => "http://www.ama-assn.org/go/cpt", "code" => "G0444" })
    end
    run = build(patient("pt-001"), encounter("pt-001"), screening_procedure("pt-001"), not_first)

    assert run.readable?, run.reason
    assert_nil fact(run, "lab_in_taxonomy")
  end

  # An unmapped lab wins over an A1c CPT; a mapped lab (an undated A1c LOINC)
  # leaves the CPT's true standing.
  def test_lab_in_taxonomy_is_unknown_for_an_a1c_cpt_beside_an_unrecognised_lab
    local = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C")
    undated_a1c = lab("pt-001", id: "lab-undated", date: nil)

    assert_equal [ nil ], [ fact(build(patient("pt-001"), local, a1c_procedure("pt-001")), "lab_in_taxonomy") ]
    assert_equal true, fact(build(patient("pt-001"), undated_a1c, a1c_procedure("pt-001")), "lab_in_taxonomy")
  end

  def test_lab_in_taxonomy_is_unknown_for_an_unrecognised_lab_beside_an_a1c_cpt_outside_the_period
    local = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C")
    run = build(patient("pt-001"), local, a1c_procedure("pt-001", date: PERIOD.first - 1))

    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  # true only for a candidate the evaluation can use, and only when no lab of
  # the patient is unmapped; otherwise unknown. Never false.
  def test_lab_in_taxonomy_is_nil_for_only_recognised_but_undated_labs
    undated = [ lab("pt-001", id: "lab-a", date: nil), lab("pt-001", id: "lab-b", code: "17856-6", date: nil) ]
    run = build(diabetic("pt-001", a1c: 7.1).reject { |resource| resource["resourceType"] == "Observation" }, undated)

    assert run.readable?, run.reason
    assert_equal [], run.population(GOOD, "numerator")
    assert_nil fact(run, "lab_in_taxonomy")
  end

  # -- explained_by is per population ----------------------------------------

  def test_a_built_run_lists_the_facts_each_population_reads
    run = build(diabetic("pt-001", a1c: 7.1))
    glycemic = { "denominator" => NO_LAB, "numerator" => ALL_FACTS }
    others = { "denominator" => NO_LAB, "numerator" => NO_LAB }

    assert run.readable?, run.reason
    { POOR => glycemic, GOOD => glycemic, CHBP => others, DEP12 => others, DEP18 => others }.each do |label, listed|
      assert_equal listed, run.explained_by(label), label
      assert_equal listed, run.to_h["measures"][label]["explained_by"], label
      assert_predicate run.explained_by(label), :frozen?, label
      assert(run.explained_by(label).each_value.all?(&:frozen?), label)
    end
  end

  # The patient is no longer diabetic on the problem list AND their A1c was
  # recoded locally. A lab code cannot move a denominator, so that leave is
  # unexplained; the numerator reads labs, but the recoded lab makes the fact
  # unknown (the decision on PR #250), so its leave is unexplained too.
  def test_a_locally_recoded_a1c_explains_neither_the_glycemic_numerator_nor_the_denominator_move
    before = build(diabetic("pt-001", a1c: 7.1))
    after = build(
      diabetic("pt-001", a1c: 7.1, lab_system: LOCAL_LAB_SYSTEM, lab_code: "LAB-A1C")
        .reject { |resource| resource["resourceType"] == "Condition" },
      source: "epic-after"
    )

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal [ nil ], [ fact(after, "lab_in_taxonomy") ]
    assert_equal %w[pt-001], before.population(GOOD, "denominator")
    assert_equal %w[pt-001], before.population(GOOD, "numerator")
    assert_equal [], after.population(GOOD, "denominator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal(
      [ left("denominator").merge(UNEXPLAINED), left("numerator").merge(UNEXPLAINED) ],
      differences(result, GOOD)
    )
    assert_equal [ left("denominator").merge(UNEXPLAINED) ], differences(result, POOR)
    assert_equal [], differences(result, DEP18)
    assert_equal 3, result["difference_count"]
    assert_equal 3, result["unexplained_count"]
  end

  # -- patient ids -----------------------------------------------------------

  # The gate's reproduction: "Patient/x/pt-002" must not be read as a
  # reference to pt-002 and credit that patient with the visit.
  def test_a_patient_id_with_a_slash_is_unreadable_not_another_patients_visit
    run = build(patient("x/pt-002"), patient("pt-002"), encounter("x/pt-002", id: "enc-001"))

    assert_unreadable run
    assert_match(/\bid/i, run.reason)
    assert_nil run.patient_facts("pt-002")
  end

  def test_a_patient_id_that_is_not_a_fhir_id_is_unreadable
    [ "x/pt-002", "pt 001", "pt_001", "pt#001", "Patient/pt-001", " pt-001", "pt-001\n", "", "p" * 65 ].each do |id|
      run = build(patient(id), patient("pt-002"), encounter("pt-002"))

      assert_unreadable run, id.inspect
      assert_match(/\bid/i, run.reason, id.inspect)
    end
  end

  def test_a_patient_id_is_held_to_the_fhir_id_rule_under_an_identifier_key_too
    run = build(
      patient("x/res-a", identifiers: { KEY_SYSTEM => "pt-001" }),
      patient("res-b", identifiers: { KEY_SYSTEM => "pt-002" }), encounter("res-b"),
      patient_key: KEY_SYSTEM
    )

    assert_unreadable run
    assert_match(/\bid/i, run.reason)
  end

  def test_every_fhir_id_is_a_patient_id
    [ "pt-001", "A-1.b", "0", "Pt.001", "p" * 64 ].each do |id|
      run = build(patient(id), encounter(id, id: "enc-001"))

      assert run.readable?, "#{id.inspect}: #{run.reason.inspect}"
      assert_equal [ id ], run.population(DEP18, "denominator"), id
    end
  end

  # -- period ----------------------------------------------------------------

  def test_a_reporting_period_that_does_not_hold_dates_is_not_a_period
    date_subclass = Class.new(Date)
    periods = [
      Rook::ReportingPeriod.new("2025-01-01", "2025-12-31"),
      Rook::ReportingPeriod.new(DateTime.new(2025, 1, 1), DateTime.new(2025, 12, 31)),
      Rook::ReportingPeriod.new(Date.new(2025, 1, 1), DateTime.new(2025, 12, 31)),
      Rook::ReportingPeriod.new(DateTime.new(2025, 1, 1), Date.new(2025, 12, 31)),
      Rook::ReportingPeriod.new(date_subclass.new(2025, 1, 1), date_subclass.new(2025, 12, 31))
    ]
    periods.each do |period|
      message = [ period.start_date, period.end_date ].inspect

      assert_raises(ArgumentError, message) { build(patient("pt-001"), encounter("pt-001"), period: period) }
      assert_raises(ArgumentError, message) do
        Run.from_gpra(resources: nil, period: period, source: "rpms-before", patient_key: :resource_id)
      end
    end
  end

  def test_a_reporting_period_of_dates_is_still_a_period
    run = build(patient("pt-001"), encounter("pt-001"), period: Rook::ReportingPeriod.new(PERIOD.first, PERIOD.last))

    assert run.readable?, run.reason
    assert_equal({ "start" => "2025-01-01", "end" => "2025-12-31" }, run.period)
  end

  # -- malformed code --------------------------------------------------------

  def test_an_observation_code_that_is_not_an_object_is_unreadable
    [ "4548-4", 7, true, [], [ "x" ], [ { "coding" => [] } ] ].each do |code|
      run = build(patient("pt-001"), encounter("pt-001"), lab("pt-001").merge("code" => code))

      assert_unreadable run, code.inspect
    end
  end

  def test_a_condition_code_that_is_not_an_object_is_unreadable
    [ "E11.9", 7, true, [], [ "x" ], [ { "coding" => [] } ] ].each do |code|
      [ condition("pt-001", recorded: Date.new(2025, 3, 1)),
        condition("pt-001", category: "problem-list-item", onset: Date.new(2020, 1, 1)) ].each do |resource|
        run = build(patient("pt-001"), encounter("pt-001"), resource.merge("code" => code))

        assert_unreadable run, code.inspect
      end
    end
  end

  def test_a_malformed_code_reason_does_not_come_from_a_rescued_exception
    run = build(patient("pt-001"), encounter("pt-001"), lab("pt-001", id: "lab-x").merge("code" => "4548-4"))

    assert_unreadable run
    refute_match(/dig|implicit conversion|undefined method/, run.reason)
    assert_includes run.reason, "Observation"
    assert_includes run.reason, "lab-x"
  end

  # -- a bug is raised -------------------------------------------------------

  # NoMethodError is what a bug in a measure looks like. Reporting it as
  # unreadable data would hide the bug behind "not determined".
  def test_a_no_method_error_in_the_evaluation_is_raised
    error = with_a_broken_measure do
      assert_raises(NoMethodError) { build(patient("pt-001"), encounter("pt-001")) }
    end

    assert_includes error.message, "synthetic_bug"
  end

  def test_the_evaluation_works_again_after_the_broken_measure_is_restored
    with_a_broken_measure { nil }
    run = build(patient("pt-001"), encounter("pt-001"))

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(DEP18, "denominator")
  end

  private

  def left(population)
    { "patient_key" => "pt-001", "population" => population, "change" => "left" }
  end

  def differences(result, label)
    row = result["measures"].find { |entry| entry["measure"] == label }

    assert row, "no measure row for #{label}: #{result["reason"].inspect}"
    row["differences"]
  end

  # Every PatientRecord built inside the block raises NoMethodError from
  # user_population?, which every measure asks. Minitest restores
  # PatientRecord.new when the block returns.
  def with_a_broken_measure(&block)
    record_class = Rook::Crs::PatientRecord
    broken = lambda do |resource|
      record = record_class.allocate
      record.send(:initialize, resource)
      record.define_singleton_method(:user_population?) do |*|
        raise NoMethodError, "undefined method 'synthetic_bug' for nil"
      end
      record
    end
    record_class.stub(:new, broken, &block)
  end
end
