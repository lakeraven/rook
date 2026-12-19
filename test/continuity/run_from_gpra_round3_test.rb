# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "date"
require_relative "gpra_resources"

# rook#141, second slice, third review round. lab_in_taxonomy is unknown
# whenever the patient has a lab that is not mapped to the taxonomy (the
# decision on PR #250), and never false; clinic_mapped reads the unmapped signature only on an
# encounter dated in the look-back window; every value the evaluation reads is
# held to its shape; and a resource is counted once, under a resourceType.
# Synthetic patients only.
class Rook::Continuity::RunFromGpraRound3Test < Minitest::Test
  include ContinuityGpraResources

  UNEXPLAINED = { "explained" => false, "reasons" => [], "differing_facts" => {} }.freeze
  SYNTHETIC_LAB_SYSTEM = "https://example.test/synthetic/lab-code"
  GLUCOSE = "2345-7"
  CHOLESTEROL = "2093-3"

  # -- lab_in_taxonomy: a recognised candidate is what the evaluation uses ---

  # The gate's reproduction: the A1c result rose and came without a category,
  # beside a categorised glucose lab. The evaluation still reads that A1c, so
  # no lab code is why the patient left good control.
  def test_an_uncategorised_a1c_beside_a_glucose_lab_does_not_explain_a_changed_result
    before = build(diabetic("pt-001", a1c: 6.5))
    after = build(
      diabetic("pt-001", a1c: 9.5).map { |resource| observation?(resource) ? resource.except("category") : resource },
      lab("pt-001", id: "lab-glucose", code: GLUCOSE, value: 101),
      source: "epic-after"
    )

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal [ true ], [ fact(after, "lab_in_taxonomy") ]
    assert_equal %w[pt-001], before.population(GOOD, "numerator")
    assert_equal [], after.population(GOOD, "numerator")
    assert_equal %w[pt-001], after.population(POOR, "numerator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal [ left("numerator").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal [ left("numerator").merge(UNEXPLAINED, "change" => "entered") ], differences(result, POOR)
    assert_equal 2, result["unexplained_count"]
  end

  def test_lab_in_taxonomy_is_true_for_only_an_uncategorised_a1c_in_the_period
    run = build(patient("pt-001"), encounter("pt-001"), lab("pt-001").except("category"))

    assert run.readable?, run.reason
    assert_equal [ true ], [ fact(run, "lab_in_taxonomy") ]
  end

  def test_lab_in_taxonomy_is_true_for_an_a1c_in_the_period_whatever_its_category
    categories = {
      "vital-signs" => [ { "coding" => [ { "system" => OBS_CATEGORY, "code" => "vital-signs" } ] } ],
      "laboratory in another system" => [ { "coding" => [ { "system" => LOCAL_LAB_SYSTEM, "code" => "laboratory" } ] } ],
      "no coding" => [ { "text" => "chemistry" } ],
      "empty" => []
    }
    categories.each do |name, category|
      Rook::Crs::Terminology::A1C_LOINC.each do |code|
        run = build(patient("pt-001"), encounter("pt-001"), lab("pt-001", code: code).merge("category" => category))

        assert run.readable?, "#{name} #{code}: #{run.reason.inspect}"
        assert_equal [ true ], [ fact(run, "lab_in_taxonomy") ], "#{name} #{code}"
      end
    end
  end

  def test_lab_in_taxonomy_agrees_with_the_evaluation_about_an_uncategorised_a1c
    resources = diabetic("pt-001", a1c: 7.1).map do |resource|
      observation?(resource) ? resource.except("category") : resource
    end
    run = build(resources)

    assert_equal %w[pt-001], run.population(GOOD, "numerator")
    assert_equal [ true ], [ fact(run, "lab_in_taxonomy") ]
  end

  def test_an_uncategorised_a1c_is_a_candidate_only_when_dated_in_the_period
    {
      PERIOD.first - 1 => nil,
      PERIOD.first => true,
      PERIOD.last => true,
      PERIOD.last + 1 => nil,
      nil => nil
    }.each do |date, expected|
      run = build(patient("pt-001"), encounter("pt-001"), lab("pt-001", date: date).except("category"))

      assert_equal [ expected ], [ fact(run, "lab_in_taxonomy") ], date.inspect
    end
  end

  def test_a_recognised_candidate_is_dated_by_issued_before_effective
    issued_in = lab("pt-001", date: PERIOD.first - 10).except("category").merge("issued" => (PERIOD.first + 5).iso8601)
    issued_out = lab("pt-001", date: PERIOD.last - 5).except("category").merge("issued" => (PERIOD.last + 10).iso8601)

    assert_equal [ true ], [ fact(build(patient("pt-001"), issued_in), "lab_in_taxonomy") ]
    assert_nil fact(build(patient("pt-001"), issued_out), "lab_in_taxonomy")
  end

  def test_an_uncategorised_a1c_is_recognised_by_its_first_coding_only
    local = { "system" => LOCAL_LAB_SYSTEM, "code" => "X1" }
    a1c = { "system" => T::LOINC, "code" => "4548-4" }
    local_first = lab("pt-001").except("category").merge("code" => { "coding" => [ local, a1c ] })
    a1c_first = lab("pt-001").except("category").merge("code" => { "coding" => [ a1c, local ] })

    assert_nil fact(build(patient("pt-001"), local_first), "lab_in_taxonomy")
    assert_equal [ true ], [ fact(build(patient("pt-001"), a1c_first), "lab_in_taxonomy") ]
  end

  def test_an_unmapped_lab_outweighs_a_recognised_candidate
    unmapped = lab("pt-001", id: "lab-local", system: LOCAL_LAB_SYSTEM, code: "LAB-X")
    uncategorised_a1c = lab("pt-001", id: "lab-a1c").except("category")

    assert_equal [ true ], [ fact(build(patient("pt-001"), uncategorised_a1c), "lab_in_taxonomy") ]
    assert_equal [ nil ], [ fact(build(patient("pt-001"), unmapped, uncategorised_a1c), "lab_in_taxonomy") ]
  end

  # -- lab_in_taxonomy: an unmapped lab makes the fact unknown ---------------

  # A LOINC code that is not an A1c is a standard code for something else: no
  # taxonomy mapping would make it the A1c the evaluation looks for.
  def test_lab_in_taxonomy_is_nil_for_loinc_labs_that_are_not_an_a1c
    [ GLUCOSE, CHOLESTEROL ].each do |code|
      run = build(patient("pt-001"), encounter("pt-001"), lab("pt-001", code: code, value: 101))

      assert run.readable?, "#{code}: #{run.reason.inspect}"
      assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ], code
    end
    both = build(
      patient("pt-001"), lab("pt-001", id: "lab-a", code: GLUCOSE, value: 101),
      lab("pt-001", id: "lab-b", code: CHOLESTEROL, value: 180)
    )

    assert_equal [ nil ], [ fact(both, "lab_in_taxonomy") ]
  end

  # The gate's reproduction: the A1c was deleted and an unrelated glucose lab
  # remains. Nothing was coded outside the taxonomy.
  def test_a_deleted_a1c_beside_a_glucose_lab_is_unexplained
    glucose = lab("pt-001", id: "lab-glucose", code: GLUCOSE, value: 101)
    before = build(diabetic("pt-001", a1c: 6.5), glucose)
    after = build(diabetic("pt-001", a1c: 6.5).reject { |resource| observation?(resource) }, glucose, source: "epic-after")

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal [ nil ], [ fact(after, "lab_in_taxonomy") ]
    assert_equal %w[pt-001], after.population(GOOD, "denominator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal [ left("numerator").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal 1, result["unexplained_count"]
  end

  # The gate's reproduction: only a glucose lab before, an A1c CPT after. The
  # fact was unknown before, so it explains nothing.
  def test_an_a1c_cpt_appearing_beside_a_glucose_lab_is_unexplained
    glucose = lab("pt-001", id: "lab-glucose", code: GLUCOSE, value: 101)
    without_a1c = diabetic("pt-001", a1c: 6.5).reject { |resource| observation?(resource) }
    before = build(without_a1c, glucose)
    after = build(without_a1c, glucose, a1c_procedure("pt-001", code: "3044F"), source: "epic-after")

    assert_equal [ nil ], [ fact(before, "lab_in_taxonomy") ]
    assert_equal true, fact(after, "lab_in_taxonomy")
    assert_equal [], before.population(GOOD, "numerator")
    assert_equal %w[pt-001], after.population(GOOD, "numerator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "determined", result["status"]
    assert_equal [ left("numerator").merge(UNEXPLAINED, "change" => "entered") ], differences(result, GOOD)
    assert_equal 1, result["unexplained_count"]
  end

  # The gate's reproduction: an undated local lab leaves the fact unknown,
  # so it explains nothing.
  def test_an_undated_local_lab_beside_a_deleted_a1c_is_unexplained
    undated_local = lab("pt-001", id: "lab-local", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C", date: nil)
    before = build(diabetic("pt-001", a1c: 6.5))
    after = build(
      diabetic("pt-001", a1c: 6.5).reject { |resource| observation?(resource) }, undated_local, source: "epic-after"
    )

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal [ nil ], [ fact(after, "lab_in_taxonomy") ]

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal [ left("numerator").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal 1, result["unexplained_count"]
  end

  # The decision: the recoded A1c is a lab that is not mapped to the taxonomy,
  # so the fact is unknown after and the leave is reported as unexplained.
  def test_an_a1c_recoded_to_a_local_system_leaves_the_numerator_unexplained
    before = build(diabetic("pt-001", a1c: 7.1))
    after = build(
      diabetic("pt-001", a1c: 7.1, lab_system: SYNTHETIC_LAB_SYSTEM, lab_code: "4548-4"), source: "epic-after"
    )

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal [ nil ], [ fact(after, "lab_in_taxonomy") ]
    assert_equal %w[pt-001], before.population(GOOD, "numerator")
    assert_equal [], after.population(GOOD, "numerator")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal [ left("numerator").merge(UNEXPLAINED) ], differences(result, GOOD)
    assert_equal 1, result["unexplained_count"]
  end

  # Unmapped is decided by the FIRST coding, as the evaluation reads a lab.
  # Beside an A1c the evaluation recognises, a mapped lab leaves the fact true
  # and an unmapped one makes it unknown.
  def test_an_unmapped_lab_is_one_whose_first_coding_is_absent_or_not_loinc
    local = { "system" => LOCAL_LAB_SYSTEM, "code" => "X1" }
    glucose = { "system" => T::LOINC, "code" => GLUCOSE }
    a1c = lab("pt-001", id: "lab-a1c")
    {
      "local system" => [ { "coding" => [ local ] }, nil ],
      "local first, LOINC second" => [ { "coding" => [ local, glucose ] }, nil ],
      "LOINC first, local second" => [ { "coding" => [ glucose, local ] }, true ],
      "a coding without a system" => [ { "coding" => [ { "code" => GLUCOSE } ] }, nil ],
      "LOINC without a code" => [ { "coding" => [ { "system" => T::LOINC } ] }, true ],
      "no coding" => [ { "text" => "glucose" }, nil ],
      "an empty coding list" => [ { "coding" => [] }, nil ]
    }.each do |name, (code, expected)|
      other = lab("pt-001", value: 101).merge("code" => code)
      alone = build(patient("pt-001"), encounter("pt-001"), other)
      beside = build(patient("pt-001"), encounter("pt-001"), other, a1c)

      assert alone.readable?, "#{name}: #{alone.reason.inspect}"
      assert beside.readable?, "#{name}: #{beside.reason.inspect}"
      assert_equal [ nil ], [ fact(alone, "lab_in_taxonomy") ], name
      assert_equal [ expected ], [ fact(beside, "lab_in_taxonomy") ], name
    end
    without_code = lab("pt-001").except("code")

    assert_equal [ nil ], [ fact(build(patient("pt-001"), without_code), "lab_in_taxonomy") ]
    assert_equal [ nil ], [ fact(build(patient("pt-001"), without_code, a1c), "lab_in_taxonomy") ]
  end

  def test_an_unmapped_lab_carries_a_laboratory_category
    local = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-X")
    wrong_system = [ { "coding" => [ { "system" => LOCAL_LAB_SYSTEM, "code" => "laboratory" } ] } ]
    a1c = lab("pt-001", id: "lab-a1c")

    assert_equal [ nil ], [ fact(build(patient("pt-001"), local, a1c), "lab_in_taxonomy") ]
    assert_equal [ true ], [ fact(build(patient("pt-001"), local.except("category"), a1c), "lab_in_taxonomy") ]
    assert_equal [ true ], [ fact(build(patient("pt-001"), local.merge("category" => wrong_system), a1c), "lab_in_taxonomy") ]
    assert_nil fact(build(patient("pt-001"), local), "lab_in_taxonomy")
    assert_nil fact(build(patient("pt-001"), local.except("category")), "lab_in_taxonomy")
    assert_nil fact(build(patient("pt-001"), local.merge("category" => wrong_system)), "lab_in_taxonomy")
  end

  def test_an_unmapped_lab_makes_the_fact_unknown_whatever_its_date
    a1c = lab("pt-001", id: "lab-a1c")
    [ PERIOD.first - 1, PERIOD.first, PERIOD.last, PERIOD.last + 1, nil ].each do |date|
      local = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-X", date: date)

      assert_equal [ nil ], [ fact(build(patient("pt-001"), local), "lab_in_taxonomy") ], date.inspect
      assert_equal [ nil ], [ fact(build(patient("pt-001"), local, a1c), "lab_in_taxonomy") ], date.inspect
    end
  end

  def test_an_undated_unmapped_lab_makes_the_fact_unknown_beside_other_labs
    undated_local = lab("pt-001", id: "lab-local", system: LOCAL_LAB_SYSTEM, code: "LAB-X", date: nil)
    glucose = lab("pt-001", id: "lab-glucose", code: GLUCOSE, value: 101)
    undated_a1c = lab("pt-001", id: "lab-a1c", date: nil)
    a1c = lab("pt-001", id: "lab-a1c")

    assert_nil fact(build(patient("pt-001"), undated_local, glucose), "lab_in_taxonomy")
    assert_nil fact(build(patient("pt-001"), undated_local, undated_a1c), "lab_in_taxonomy")
    assert_equal [ nil ], [ fact(build(patient("pt-001"), undated_local, glucose, a1c), "lab_in_taxonomy") ]
  end

  # -- clinic_mapped: the unmapped signature needs a date in the window ------

  # An undated encounter can never be a visit, so its lost class and clinic
  # code are not why the patient has no visit.
  def test_clinic_mapped_is_true_for_an_undated_encounter_without_class_or_clinic_code
    run = build(patient("pt-001"), unmapped_encounter("pt-001", date: nil))

    assert run.readable?, run.reason
    assert_equal false, fact(run, "visit")
    assert_equal [ true ], [ fact(run, "clinic_mapped") ]
  end

  def test_clinic_mapped_is_decided_by_the_dated_encounters_beside_an_undated_unmapped_one
    undated = unmapped_encounter("pt-001", id: "enc-undated", date: nil)
    dated_unmapped = unmapped_encounter("pt-001", id: "enc-dated")
    outside = unmapped_encounter("pt-001", id: "enc-outside", date: (PERIOD.last << 36) - 1)
    kept_class = encounter("pt-001", id: "enc-hh", klass: "HH", clinic: nil)

    assert_equal [ false ], [ fact(build(patient("pt-001"), undated, dated_unmapped), "clinic_mapped") ]
    assert_equal [ true ], [ fact(build(patient("pt-001"), undated, kept_class), "clinic_mapped") ]
    assert_equal [ true ], [ fact(build(patient("pt-001"), undated, outside), "clinic_mapped") ]
    assert_nil fact(build(patient("pt-001"), outside), "clinic_mapped")
  end

  def test_an_encounter_that_lost_its_date_class_and_clinic_code_is_a_missing_visit_only
    before = build(patient("pt-001"), encounter("pt-001"))
    after = build(patient("pt-001"), unmapped_encounter("pt-001", date: nil), source: "epic-after")

    assert_equal true, fact(before, "clinic_mapped")
    assert_equal [ true ], [ fact(after, "clinic_mapped") ]
    assert_equal(
      [ left("denominator").merge(
        "explained" => true, "reasons" => [ "missing visit" ],
        "differing_facts" => { "visit" => { "before" => true, "after" => false } }
      ) ],
      differences(Rook::Continuity.compare(before, after).to_h, DEP18)
    )
  end

  # -- shapes never raise ----------------------------------------------------

  # Each row is one resource with one value of the wrong shape, in a set where
  # the evaluation reads that value. [ label, resource type, resource id,
  # resources, patient_key ]
  def malformed_shapes
    component = ->(value) { hypertensive("pt-001", blood_pressure("pt-001").merge("component" => value)) }
    systolic = lambda do |quantity|
      bp = blood_pressure("pt-001")
      bp["component"][0]["valueQuantity"] = quantity
      hypertensive("pt-001", bp)
    end
    component_code = lambda do |code|
      bp = blood_pressure("pt-001")
      bp["component"][0]["code"] = code
      hypertensive("pt-001", bp)
    end
    a1c = lambda do |quantity|
      diabetic("pt-001", a1c: 9.5).map { |resource| observation?(resource) ? resource.merge("valueQuantity" => quantity) : resource }
    end
    pregnancy = ->(concept) { hypertensive("pt-001", pregnancy_status("pt-001").merge("valueCodeableConcept" => concept)) }
    lab_category = ->(category) { [ patient("pt-001"), encounter("pt-001"), lab("pt-001").merge("category" => category) ] }
    condition_category = lambda do |category|
      [ patient("pt-001"), encounter("pt-001"), condition("pt-001", recorded: Date.new(2025, 3, 1)).merge("category" => category) ]
    end
    visit = ->(changes) { [ patient("pt-001"), encounter("pt-001").merge(changes) ] }
    status = lambda do |clinical_status|
      problem = condition("pt-001", id: "htn-pt-001", code: "I10", category: "problem-list-item", onset: Date.new(2025, 2, 1))
      [ patient("pt-001", dob: Date.new(1970, 2, 2)), encounter("pt-001"), problem.merge("clinicalStatus" => clinical_status) ]
    end
    procedure = ->(code) { [ patient("pt-001"), encounter("pt-001"), a1c_procedure("pt-001").merge("code" => code) ] }
    identified = lambda do |identifier|
      [ patient("pt-001", identifiers: { KEY_SYSTEM => "key-001" }).merge("identifier" => identifier), encounter("pt-001") ]
    end
    key_entry = { "system" => KEY_SYSTEM, "value" => "key-001" }
    reference = { "reference" => "Patient/pt-001" }

    [
      # Observation component: an Array of Hashes.
      [ "component [nil]", "Observation", "bp-pt-001", component.call([ nil ]) ],
      [ "component [\"x\"]", "Observation", "bp-pt-001", component.call([ "x" ]) ],
      [ "component a String", "Observation", "bp-pt-001", component.call("x") ],
      [ "component a Hash", "Observation", "bp-pt-001", component.call(blood_pressure("pt-001")["component"].first) ],
      # Each component's code.coding: an Array of Hashes.
      [ "component code.coding [nil]", "Observation", "bp-pt-001", component.call([ { "code" => { "coding" => [ nil ] } } ]) ],
      [ "component code.coding [\"x\"]", "Observation", "bp-pt-001", component_code.call({ "coding" => [ "x" ] }) ],
      [ "component code.coding a String", "Observation", "bp-pt-001", component_code.call({ "coding" => "8480-6" }) ],
      [ "component code a String", "Observation", "bp-pt-001", component_code.call("8480-6") ],
      # A component's valueQuantity: a Hash with a Numeric value.
      [ "component value true", "Observation", "bp-pt-001", systolic.call({ "value" => true }) ],
      [ "component value false", "Observation", "bp-pt-001", systolic.call({ "value" => false }) ],
      [ "component value a String", "Observation", "bp-pt-001", systolic.call({ "value" => "128" }) ],
      [ "component value an Array", "Observation", "bp-pt-001", systolic.call({ "value" => [ 128 ] }) ],
      [ "component value a Hash", "Observation", "bp-pt-001", systolic.call({ "value" => { "value" => 128 } }) ],
      [ "component valueQuantity a String", "Observation", "bp-pt-001", systolic.call("128") ],
      [ "component valueQuantity an Array", "Observation", "bp-pt-001", systolic.call([ { "value" => 128 } ]) ],
      # An Observation's valueQuantity: a Hash with a Numeric value.
      [ "A1c value true", "Observation", "lab-pt-001", a1c.call({ "value" => true }) ],
      [ "A1c value false", "Observation", "lab-pt-001", a1c.call({ "value" => false }) ],
      [ "A1c value [9]", "Observation", "lab-pt-001", a1c.call({ "value" => [ 9 ] }) ],
      [ "A1c value a String", "Observation", "lab-pt-001", a1c.call({ "value" => "9.5" }) ],
      [ "A1c value a Hash", "Observation", "lab-pt-001", a1c.call({ "value" => { "value" => 9.5 } }) ],
      [ "A1c valueQuantity a String", "Observation", "lab-pt-001", a1c.call("9.5") ],
      [ "A1c valueQuantity an Array", "Observation", "lab-pt-001", a1c.call([ { "value" => 9.5 } ]) ],
      [ "A1c valueQuantity a number", "Observation", "lab-pt-001", a1c.call(9.5) ],
      # valueCodeableConcept.coding: an Array of Hashes.
      [ "valueCodeableConcept.coding [nil]", "Observation", "preg-pt-001", pregnancy.call({ "coding" => [ nil ] }) ],
      [ "valueCodeableConcept.coding [\"x\"]", "Observation", "preg-pt-001", pregnancy.call({ "coding" => [ "x" ] }) ],
      [ "valueCodeableConcept.coding a Hash", "Observation", "preg-pt-001",
        pregnancy.call({ "coding" => { "system" => T::SNOMED, "code" => T::PREGNANT_SNOMED } }) ],
      [ "valueCodeableConcept a String", "Observation", "preg-pt-001", pregnancy.call("pregnant") ],
      # category: an Array of Hashes, each coding an Array of Hashes.
      [ "Observation category a String", "Observation", "lab-pt-001", lab_category.call("laboratory") ],
      [ "Observation category [\"x\"]", "Observation", "lab-pt-001", lab_category.call([ "laboratory" ]) ],
      [ "Observation category [nil]", "Observation", "lab-pt-001", lab_category.call([ nil ]) ],
      [ "Observation category a Hash", "Observation", "lab-pt-001", lab_category.call({ "coding" => [] }) ],
      [ "Observation category coding [\"x\"]", "Observation", "lab-pt-001", lab_category.call([ { "coding" => [ "x" ] } ]) ],
      [ "Observation category coding a String", "Observation", "lab-pt-001", lab_category.call([ { "coding" => "laboratory" } ]) ],
      [ "Condition category a String", "Condition", "cond-pt-001", condition_category.call("encounter-diagnosis") ],
      [ "Condition category [\"x\"]", "Condition", "cond-pt-001", condition_category.call([ "encounter-diagnosis" ]) ],
      [ "Condition category [nil]", "Condition", "cond-pt-001", condition_category.call([ nil ]) ],
      [ "Condition category coding [\"x\"]", "Condition", "cond-pt-001", condition_category.call([ { "coding" => [ "x" ] } ]) ],
      [ "Condition category coding [nil]", "Condition", "cond-pt-001", condition_category.call([ { "coding" => [ nil ] } ]) ],
      [ "Condition category coding a Hash", "Condition", "cond-pt-001",
        condition_category.call([ { "coding" => { "code" => "encounter-diagnosis" } } ]) ],
      # Encounter class: a Hash; type: an Array of Hashes, each coding too.
      [ "Encounter class a String", "Encounter", "enc-pt-001", visit.call("class" => "AMB") ],
      [ "Encounter class an Array", "Encounter", "enc-pt-001", visit.call("class" => [ { "code" => "AMB" } ]) ],
      [ "Encounter type [\"x\"]", "Encounter", "enc-pt-001", visit.call("type" => [ "x" ]) ],
      [ "Encounter type [nil]", "Encounter", "enc-pt-001", visit.call("type" => [ nil ]) ],
      [ "Encounter type a String", "Encounter", "enc-pt-001", visit.call("type" => "28") ],
      [ "Encounter type a Hash", "Encounter", "enc-pt-001", visit.call("type" => { "coding" => [] }) ],
      [ "Encounter type coding [\"x\"]", "Encounter", "enc-pt-001", visit.call("type" => [ { "coding" => [ "x" ] } ]) ],
      [ "Encounter type coding a String", "Encounter", "enc-pt-001", visit.call("type" => [ { "coding" => "28" } ]) ],
      # subject / beneficiary: a Hash.
      [ "subject a String", "Encounter", "enc-pt-001", visit.call("subject" => "Patient/pt-001") ],
      [ "subject a String beside a beneficiary", "Encounter", "enc-pt-001",
        visit.call("subject" => "Patient/pt-001", "beneficiary" => reference) ],
      [ "subject an Array", "Encounter", "enc-pt-001", visit.call("subject" => [ reference ]) ],
      [ "subject an Array beside a beneficiary", "Encounter", "enc-pt-001",
        visit.call("subject" => [ reference ], "beneficiary" => reference) ],
      [ "beneficiary a String", "Encounter", "enc-pt-001", [ patient("pt-001"), encounter("pt-001").except("subject").merge("beneficiary" => "Patient/pt-001") ] ],
      [ "beneficiary a String beside a subject", "Encounter", "enc-pt-001", visit.call("beneficiary" => "Patient/pt-001") ],
      # Condition clinicalStatus.coding: an Array of Hashes.
      [ "clinicalStatus a String", "Condition", "htn-pt-001", status.call("inactive") ],
      [ "clinicalStatus.coding [\"x\"]", "Condition", "htn-pt-001", status.call({ "coding" => [ "inactive" ] }) ],
      [ "clinicalStatus.coding [nil]", "Condition", "htn-pt-001", status.call({ "coding" => [ nil ] }) ],
      [ "clinicalStatus.coding a Hash", "Condition", "htn-pt-001", status.call({ "coding" => { "code" => "inactive" } }) ],
      [ "clinicalStatus.coding a String", "Condition", "htn-pt-001", status.call({ "coding" => "inactive" }) ],
      # Procedure code.coding: an Array of Hashes.
      [ "Procedure code.coding [nil]", "Procedure", "a1c-cpt-pt-001", procedure.call({ "coding" => [ nil ] }) ],
      [ "Procedure code.coding [\"x\"]", "Procedure", "a1c-cpt-pt-001", procedure.call({ "coding" => [ "3044F" ] }) ],
      [ "Procedure code.coding a String", "Procedure", "a1c-cpt-pt-001", procedure.call({ "coding" => "3044F" }) ],
      [ "Procedure code.coding a Hash", "Procedure", "a1c-cpt-pt-001", procedure.call({ "coding" => { "code" => "3044F" } }) ],
      [ "Procedure code a String", "Procedure", "a1c-cpt-pt-001", procedure.call("3044F") ],
      # Patient identifier: an Array of Hashes, whatever the patient key.
      [ "identifier [nil, entry] (identifier key)", "Patient", "pt-001", identified.call([ nil, key_entry ]), KEY_SYSTEM ],
      [ "identifier [entry, \"x\"] (identifier key)", "Patient", "pt-001", identified.call([ key_entry, "x" ]), KEY_SYSTEM ],
      [ "identifier a Hash (identifier key)", "Patient", "pt-001", identified.call(key_entry), KEY_SYSTEM ],
      [ "identifier a String (identifier key)", "Patient", "pt-001", identified.call("key-001"), KEY_SYSTEM ],
      [ "identifier [nil]", "Patient", "pt-001", identified.call([ nil ]) ],
      [ "identifier [\"x\"]", "Patient", "pt-001", identified.call([ "x" ]) ],
      [ "identifier a Hash", "Patient", "pt-001", identified.call(key_entry) ]
    ]
  end

  def test_a_value_of_the_wrong_shape_is_unreadable_and_never_raises
    failures = malformed_shapes.filter_map do |label, type, id, resources, patient_key|
      shape_failure(label, type, id, resources, patient_key || :resource_id)
    end

    assert failures.empty?, "#{failures.size} of #{malformed_shapes.size} shapes:\n#{failures.join("\n")}"
  end

  # The gate's reproductions, one by one: a blood pressure in the period for
  # a patient in the Controlling High Blood Pressure denominator.
  def test_a_malformed_blood_pressure_component_is_unreadable_not_raised
    [ [ nil ], [ "x" ], [ { "code" => { "coding" => [ nil ] } } ] ].each do |component|
      bp = blood_pressure("pt-001").merge("component" => component)

      assert_unreadable_naming "Observation", "bp-pt-001", hypertensive("pt-001", bp), component.inspect
    end
    bp = blood_pressure("pt-001")
    bp["component"][0]["valueQuantity"]["value"] = true

    assert_unreadable_naming "Observation", "bp-pt-001", hypertensive("pt-001", bp), "component value true"
  end

  def test_an_a1c_value_that_is_not_a_number_is_unreadable_not_raised
    [ true, false, [ 9 ] ].each do |value|
      resources = diabetic("pt-001", a1c: value)

      assert_unreadable_naming "Observation", "lab-pt-001", resources, value.inspect
    end
  end

  # The shapes the evaluation expects stay readable, and absent values stay
  # absent: they never verify and never fail.
  def test_values_of_the_expected_shape_stay_readable
    { "an Integer" => 7, "a Float" => 7.1, "null" => nil }.each do |name, value|
      run = build(diabetic("pt-001", a1c: value))

      assert run.readable?, "A1c value #{name}: #{run.reason.inspect}"
      assert_equal (value.nil? ? [] : %w[pt-001]), run.population(GOOD, "numerator"), name
    end
    absent = diabetic("pt-001", a1c: 7).map do |resource|
      observation?(resource) ? resource.merge("valueQuantity" => { "unit" => "%" }) : resource
    end
    without_quantity = diabetic("pt-001", a1c: 7).map { |resource| observation?(resource) ? resource.except("valueQuantity") : resource }

    assert build(absent).readable?, build(absent).reason
    assert build(without_quantity).readable?, build(without_quantity).reason
  end

  def test_a_well_formed_blood_pressure_stays_readable
    run = build(hypertensive("pt-001", blood_pressure("pt-001")))

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(CHBP, "denominator")
    assert_equal %w[pt-001], run.population(CHBP, "numerator")

    unresulted = blood_pressure("pt-001")
    unresulted["component"][0]["valueQuantity"] = { "value" => nil }
    unresulted["component"][1].delete("valueQuantity")
    [ unresulted, blood_pressure("pt-001").merge("component" => []), blood_pressure("pt-001").except("component") ].each do |bp|
      run = build(hypertensive("pt-001", bp))

      assert run.readable?, "#{bp["component"].inspect}: #{run.reason.inspect}"
      assert_equal %w[pt-001], run.population(CHBP, "denominator")
      assert_equal [], run.population(CHBP, "numerator")
    end
  end

  # -- resource identity -----------------------------------------------------

  # A resource the evaluation cannot type is silently dropped: a patient's
  # only visit would read as a missing visit.
  def test_a_resource_without_a_resource_type_is_unreadable
    visit = encounter("pt-001")
    {
      "absent" => visit.except("resourceType"),
      "misspelled key" => visit.except("resourceType").merge("resource_type" => "Encounter"),
      "wrong-case key" => visit.except("resourceType").merge("ResourceType" => "Encounter"),
      "Symbol keys" => visit.transform_keys(&:to_sym),
      "null" => visit.merge("resourceType" => nil),
      "empty" => visit.merge("resourceType" => ""),
      "a Symbol" => visit.merge("resourceType" => :Encounter),
      "a number" => visit.merge("resourceType" => 7),
      "an Array" => visit.merge("resourceType" => [ "Encounter" ])
    }.each do |name, resource|
      assert_unreadable build(patient("pt-001"), resource), name
    end
  end

  def test_a_patient_without_a_resource_type_is_unreadable
    [
      patient("pt-002").except("resourceType"),
      patient("pt-002").transform_keys(&:to_sym),
      patient("pt-002").except("resourceType").merge("resource_type" => "Patient")
    ].each do |resource|
      assert_unreadable build(patient("pt-001"), encounter("pt-001"), resource), resource.keys.inspect
    end
    assert_unreadable build({})
  end

  def test_a_resource_of_a_type_the_evaluation_does_not_read_is_still_ignored
    organization = { "resourceType" => "Organization", "id" => "org-001", "name" => "Synthetic Clinic" }
    run = build(patient("pt-001"), encounter("pt-001"), organization)

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(DEP18, "denominator")
  end

  # The evaluation would count the visit twice: one encounter sent twice
  # reads as the two visits the diabetes denominator asks for.
  def test_one_encounter_sent_twice_is_unreadable_not_two_visits
    once = diabetic("pt-001", a1c: 7.1).reject { |resource| resource["id"] == "enc-pt-001-a" }
    visit = once.find { |resource| resource["resourceType"] == "Encounter" }

    assert_equal [], build(once).population(GOOD, "denominator")
    assert_unreadable build(once, visit.dup)
  end

  def test_two_resources_of_one_type_with_the_same_id_are_unreadable
    {
      "Encounter" => [ encounter("pt-001", id: "dup-001"), encounter("pt-001", id: "dup-001", date: Date.new(2025, 7, 1)) ],
      "Encounter of two patients" => [ encounter("pt-001", id: "dup-001"), encounter("pt-002", id: "dup-001") ],
      "Observation" => [ lab("pt-001", id: "dup-001"), lab("pt-001", id: "dup-001", code: GLUCOSE) ],
      "Condition" => [ condition("pt-001", id: "dup-001"), condition("pt-001", id: "dup-001", code: "I10") ],
      "Procedure" => [ screening_procedure("pt-001", id: "dup-001"), a1c_procedure("pt-001", id: "dup-001") ],
      "Organization" => [ { "resourceType" => "Organization", "id" => "dup-001" }, { "resourceType" => "Organization", "id" => "dup-001" } ]
    }.each do |name, pair|
      run = build(patient("pt-001"), encounter("pt-001"), patient("pt-002"), encounter("pt-002"), pair)

      assert_unreadable run, name
    end
  end

  def test_the_same_id_under_two_resource_types_is_two_resources
    run = build(
      patient("pt-001"), encounter("pt-001", id: "shared-001"), lab("pt-001", id: "shared-001"),
      condition("pt-001", id: "shared-001"), screening_procedure("pt-001", id: "shared-001"),
      { "resourceType" => "Organization", "id" => "pt-001" }
    )

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(DEP18, "numerator")
    assert_equal true, fact(run, "lab_in_taxonomy")
  end

  def test_resources_other_than_patients_need_no_id
    resources = diabetic("pt-001", a1c: 7.1).map { |resource| resource["resourceType"] == "Patient" ? resource : resource.except("id") }
    run = build(resources, screening_procedure("pt-001").except("id"), lab("pt-001", code: GLUCOSE).except("id"))

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(GOOD, "denominator")
    assert_equal %w[pt-001], run.population(GOOD, "numerator")
    assert_equal %w[pt-001], run.population(DEP18, "numerator")
  end

  private

  def observation?(resource)
    resource["resourceType"] == "Observation"
  end

  def left(population)
    { "patient_key" => "pt-001", "population" => population, "change" => "left" }
  end

  def differences(result, label)
    row = result["measures"].find { |entry| entry["measure"] == label }

    assert row, "no measure row for #{label}: #{result["reason"].inspect}"
    row["differences"]
  end

  # nil when the set builds an unreadable run whose reason names the
  # resource; otherwise what went wrong, an exception included.
  def shape_failure(label, type, id, resources, patient_key)
    run = build(resources, patient_key: patient_key)
    return "#{label}: readable" if run.readable?
    return nil if run.reason.to_s.include?(type) && run.reason.to_s.include?(id)

    "#{label}: reason does not name #{type} #{id}: #{run.reason.inspect}"
  rescue StandardError => error
    "#{label}: raised #{error.class}: #{error.message}"
  end

  def assert_unreadable_naming(type, id, resources, message)
    run = build(resources)

    assert_unreadable run, message
    assert_includes run.reason, type, message
    assert_includes run.reason, id, message
  end

  # In the Controlling High Blood Pressure denominator: a User Population
  # adult with a hypertension diagnosis in the period.
  def hypertensive(id, *others)
    [
      patient(id, dob: Date.new(1970, 2, 2)),
      encounter(id, date: Date.new(2025, 3, 1)),
      condition(id, id: "htn-#{id}", code: "I10", recorded: Date.new(2025, 3, 1)),
      *others
    ]
  end

  def blood_pressure(patient_id, systolic: 128, diastolic: 78, date: Date.new(2025, 3, 1))
    {
      "resourceType" => "Observation",
      "id" => "bp-#{patient_id}",
      "status" => "final",
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY, "code" => "vital-signs" } ] } ],
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => "85354-9" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "encounter" => { "reference" => "Encounter/enc-#{patient_id}" },
      "effectiveDateTime" => date.iso8601,
      "component" => [
        { "code" => { "coding" => [ { "system" => T::LOINC, "code" => "8480-6" } ] },
          "valueQuantity" => { "value" => systolic } },
        { "code" => { "coding" => [ { "system" => T::LOINC, "code" => "8462-4" } ] },
          "valueQuantity" => { "value" => diastolic } }
      ]
    }
  end

  def pregnancy_status(patient_id, date: Date.new(2025, 3, 1))
    {
      "resourceType" => "Observation",
      "id" => "preg-#{patient_id}",
      "status" => "final",
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => T::PREGNANCY_STATUS_LOINC } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "effectiveDateTime" => date.iso8601,
      "valueCodeableConcept" => { "coding" => [ { "system" => T::SNOMED, "code" => T::PREGNANT_SNOMED } ] }
    }
  end
end
