# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "date"
require "json"

# rook#141, second slice: a continuity Run built from a National GPRA
# evaluation of an ingest-seam FHIR resource set. Synthetic patients only.
class Rook::Continuity::RunFromGpraTest < Minitest::Test
  T = Rook::Crs::Terminology
  Run = Rook::Continuity::Run

  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  # User Population look-back for PERIOD: (period end << 36)..period end.
  WINDOW_START = Date.new(2022, 12, 31)
  PERIOD_HASH = { "start" => "2025-01-01", "end" => "2025-12-31" }.freeze

  POOR = "Poor Glycemic Control"
  GOOD = "Good Glycemic Control"
  CHBP = "Controlling High Blood Pressure"
  DEP12 = "Depression Screening 12-17"
  DEP18 = "Depression Screening 18+"
  LABELS = [ POOR, GOOD, CHBP, DEP12, DEP18 ].freeze

  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  OBS_CATEGORY = "http://terminology.hl7.org/CodeSystem/observation-category"
  CONDITION_CATEGORY = "http://terminology.hl7.org/CodeSystem/condition-category"
  LOCAL_LAB_SYSTEM = "https://example.test/synthetic/local-lab-code"
  SITE_DEPARTMENT_SYSTEM = "https://example.test/synthetic/department"
  KEY_SYSTEM = "https://example.test/synthetic/patient-key"
  OTHER_SYSTEM = "https://example.test/synthetic/other-id"

  # -- shape -----------------------------------------------------------------

  def test_builds_a_readable_run_with_source_and_period
    run = build(patient("pt-001"), encounter("pt-001"))

    assert_instance_of Run, run
    assert run.readable?
    assert_nil run.reason
    assert_equal "rpms-before", run.source
    assert_equal PERIOD_HASH, run.period
  end

  def test_period_accepts_a_reporting_period
    period = Rook::ReportingPeriod.new(Date.new(2025, 1, 1), Date.new(2025, 12, 31))
    run = build(patient("pt-001"), encounter("pt-001"), period: period)

    assert run.readable?
    assert_equal PERIOD_HASH, run.period
    assert_equal [ "pt-001" ], run.population(DEP18, "denominator")
  end

  def test_period_of_an_exclusive_end_range_is_reported_inclusive
    run = build(patient("pt-001"), period: Date.new(2025, 1, 1)...Date.new(2026, 1, 1))

    assert_equal PERIOD_HASH, run.period
  end

  def test_an_empty_resource_set_is_a_readable_run_with_empty_populations
    run = build

    assert run.readable?
    assert_equal LABELS.sort, run.measure_labels.sort
    LABELS.each do |label|
      assert_equal [], run.population(label, "denominator")
      assert_equal [], run.population(label, "numerator")
    end
    assert_equal({}, run.to_h["patients"])
  end

  # -- measures --------------------------------------------------------------

  def test_measures_are_exactly_the_five_canonical_labels
    run = build(patient("pt-001"), encounter("pt-001"))

    assert_equal LABELS.sort, run.measure_labels.sort
    refute run.measure?("Diabetes: Glycemic Control")
    assert_nil run.population("Diabetes: Glycemic Control", "denominator")
  end

  def test_no_exclusion_population_is_reported
    run = build(patient("pt-001"), encounter("pt-001"))

    LABELS.each do |label|
      assert run.reports?(label, "denominator"), label
      assert run.reports?(label, "numerator"), label
      refute run.reports?(label, "exclusion"), label
      assert_nil run.population(label, "exclusion"), label
      assert_equal %w[denominator explained_by numerator], run.to_h["measures"][label].keys.sort, label
    end
  end

  def test_membership_is_what_the_national_gpra_report_computes
    resources = membership_resources
    run = Run.from_gpra(resources: resources, period: PERIOD, source: "rpms-before", patient_key: :resource_id)
    report = Rook::Crs::NationalGpraReport.new(resources: resources, period: PERIOD)
    ids = resources.select { |r| r["resourceType"] == "Patient" }.map { |r| r["id"] }

    assert run.readable?, run.reason
    LABELS.each do |label|
      assert_equal ids.select { |id| report.in_denominator?(id, label) }.sort,
        run.population(label, "denominator").sort, "#{label} denominator"
      assert_equal ids.select { |id| report.in_numerator?(id, label) }.sort,
        run.population(label, "numerator").sort, "#{label} numerator"
    end
  end

  def test_membership_values_for_a_mixed_population
    run = build(membership_resources)

    assert_equal %w[pt-004 pt-005], run.population(POOR, "denominator").sort
    assert_equal %w[pt-004], run.population(POOR, "numerator")
    assert_equal %w[pt-004 pt-005], run.population(GOOD, "denominator").sort
    assert_equal %w[pt-005], run.population(GOOD, "numerator")
    assert_equal %w[pt-006], run.population(CHBP, "denominator")
    assert_equal %w[pt-006], run.population(CHBP, "numerator")
    assert_equal %w[pt-003], run.population(DEP12, "denominator")
    assert_equal %w[pt-003], run.population(DEP12, "numerator")
    assert_equal %w[pt-001 pt-002 pt-004 pt-005 pt-006], run.population(DEP18, "denominator").sort
    assert_equal %w[pt-002], run.population(DEP18, "numerator")
  end

  # -- patients --------------------------------------------------------------

  def test_every_patient_has_an_entry_even_outside_every_population
    run = build(membership_resources)

    LABELS.each do |label|
      refute_includes run.population(label, "denominator"), "pt-007", label
    end
    assert_equal %w[pt-001 pt-002 pt-003 pt-004 pt-005 pt-006 pt-007], run.to_h["patients"].keys.sort
    assert_equal(
      { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => nil, "beneficiary_status" => true },
      run.patient_facts("pt-007")
    )
  end

  def test_a_patient_with_no_other_resources_has_all_four_facts
    run = build(patient("pt-001"))

    assert_equal(
      { "visit" => false, "clinic_mapped" => nil, "lab_in_taxonomy" => nil, "beneficiary_status" => true },
      run.patient_facts("pt-001")
    )
    assert_equal [], run.population(DEP18, "denominator")
  end

  def test_facts_come_only_from_the_patients_own_resources
    run = build(
      patient("pt-001"), encounter("pt-001"), lab("pt-001"),
      patient("pt-002")
    )

    assert_equal(
      { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true },
      run.patient_facts("pt-001")
    )
    assert_equal(
      { "visit" => false, "clinic_mapped" => nil, "lab_in_taxonomy" => nil, "beneficiary_status" => true },
      run.patient_facts("pt-002")
    )
  end

  # -- visit -----------------------------------------------------------------

  def test_visit_is_true_for_each_qualifying_class_in_the_window
    %w[AMB SS OBSENC IMP VR].each do |klass|
      run = build(patient("pt-001"), encounter("pt-001", klass: klass))

      assert_equal true, fact(run, "visit"), klass
    end
  end

  def test_visit_is_false_without_any_encounter
    assert_equal false, fact(build(patient("pt-001")), "visit")
  end

  def test_visit_is_false_for_a_class_that_does_not_qualify
    run = build(patient("pt-001"), encounter("pt-001", klass: "HH"))

    assert_equal false, fact(run, "visit")
    assert_equal true, fact(run, "clinic_mapped")
  end

  def test_visit_window_boundaries
    {
      WINDOW_START - 1 => false,
      WINDOW_START => true,
      PERIOD.last => true,
      PERIOD.last + 1 => false
    }.each do |date, expected|
      run = build(patient("pt-001"), encounter("pt-001", date: date))

      assert_equal expected, fact(run, "visit"), date.iso8601
    end
  end

  def test_visit_ignores_cancelled_and_entered_in_error_encounters
    %w[cancelled entered-in-error].each do |status|
      run = build(patient("pt-001"), encounter("pt-001", status: status))

      assert_equal false, fact(run, "visit"), status
      assert_nil fact(run, "clinic_mapped"), status
      assert_equal [], run.population(DEP18, "denominator"), status
    end
  end

  def test_visit_is_false_for_an_undated_encounter
    run = build(patient("pt-001"), encounter("pt-001", date: nil))

    assert_equal false, fact(run, "visit")
  end

  def test_an_encounter_that_lost_class_and_clinic_coding_is_no_visit_and_unmapped
    run = build(patient("pt-001"), undetermined_encounter("pt-001"))

    assert_equal false, fact(run, "visit")
    assert_equal false, fact(run, "clinic_mapped")
    assert_equal [], run.population(DEP18, "denominator")
  end

  # -- clinic_mapped ---------------------------------------------------------
  # false only for the site-profile "unmapped" signature: the patient has no
  # qualifying visit AND one of their encounters has neither a class nor an
  # IHS clinic coding, so the mapping gap is why there is no visit. nil
  # without encounters; true otherwise.

  def test_clinic_mapped_is_nil_without_encounters
    assert_nil fact(build(patient("pt-001")), "clinic_mapped")
  end

  def test_clinic_mapped_is_true_when_every_encounter_carries_a_clinic_code
    run = build(
      patient("pt-001"),
      encounter("pt-001", id: "enc-a", date: Date.new(2024, 2, 2), clinic: "01"),
      encounter("pt-001", id: "enc-b", date: Date.new(2025, 6, 1), clinic: "28")
    )

    assert_equal true, fact(run, "clinic_mapped")
  end

  # A lost clinic code alone cannot change a result: the evaluation counts a
  # visit by its class.
  def test_clinic_mapped_is_true_for_an_encounter_that_keeps_its_class_without_a_clinic_code
    run = build(
      patient("pt-001"),
      encounter("pt-001", id: "enc-a", date: Date.new(2025, 3, 1)),
      encounter("pt-001", id: "enc-b", date: Date.new(2025, 6, 1), clinic: nil)
    )

    assert_equal true, fact(run, "clinic_mapped")
    assert_equal true, fact(run, "visit")

    run = build(patient("pt-001"), encounter("pt-001", clinic: nil))

    assert_equal true, fact(run, "clinic_mapped")
    assert_equal true, fact(run, "visit")
  end

  def test_clinic_mapped_is_true_when_the_patient_has_a_visit_despite_an_unmapped_encounter
    run = build(patient("pt-001"), encounter("pt-001", id: "enc-a"), unmapped_encounter("pt-001", id: "enc-b"))

    assert_equal true, fact(run, "visit")
    assert_equal true, fact(run, "clinic_mapped")
  end

  def test_clinic_mapped_is_false_without_a_visit_when_any_one_encounter_lost_class_and_clinic_code
    mapped_without_class = encounter("pt-001", id: "enc-a", klass: nil)
    home_visit = encounter("pt-001", id: "enc-a", klass: "HH")
    [ [], [ mapped_without_class ], [ home_visit ] ].each do |others|
      run = build(patient("pt-001"), others, unmapped_encounter("pt-001", id: "enc-b"))

      assert_equal false, fact(run, "visit"), others.inspect
      assert_equal [ false ], [ fact(run, "clinic_mapped") ], others.inspect
    end
  end

  def test_clinic_mapped_is_true_without_a_visit_when_no_encounter_lost_both_class_and_clinic_code
    {
      "class without a clinic code" => encounter("pt-001", klass: "HH", clinic: nil),
      "undated visit class without a clinic code" => encounter("pt-001", date: nil, clinic: nil),
      "clinic code without a class" => encounter("pt-001", klass: nil)
    }.each do |name, kept|
      run = build(patient("pt-001"), kept)

      assert_equal false, fact(run, "visit"), name
      assert_equal true, fact(run, "clinic_mapped"), name
    end
  end

  def test_clinic_mapped_reads_a_class_without_a_string_code_as_no_class
    [ {}, { "system" => ACT_CODE }, { "system" => ACT_CODE, "code" => nil }, { "code" => 7 } ].each do |klass|
      run = build(patient("pt-001"), unmapped_encounter("pt-001").merge("class" => klass))

      assert run.readable?, "#{klass.inspect}: #{run.reason.inspect}"
      assert_equal false, fact(run, "visit"), klass.inspect
      assert_equal [ false ], [ fact(run, "clinic_mapped") ], klass.inspect
    end
  end

  def test_clinic_mapped_is_false_for_a_coding_in_another_system_only
    unmapped = unmapped_encounter("pt-001").merge(
      "type" => [ { "coding" => [ { "system" => SITE_DEPARTMENT_SYSTEM, "code" => "28" } ] } ]
    )

    assert_equal [ false ], [ fact(build(patient("pt-001"), unmapped), "clinic_mapped") ]
  end

  def test_clinic_mapped_needs_a_non_empty_string_code
    [ "", nil, 28 ].each do |code|
      unmapped = unmapped_encounter("pt-001").merge(
        "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => code } ] } ]
      )

      assert_equal [ false ], [ fact(build(patient("pt-001"), unmapped), "clinic_mapped") ], code.inspect
    end
  end

  def test_clinic_mapped_finds_the_clinic_coding_in_any_type_concept
    mapped = unmapped_encounter("pt-001").merge(
      "type" => [
        { "coding" => [ { "system" => SITE_DEPARTMENT_SYSTEM, "code" => "DEPT-A" } ] },
        { "coding" => [ { "system" => SITE_DEPARTMENT_SYSTEM, "code" => "DEPT-B" },
                        { "system" => T::CLINIC_CODE_SYSTEM, "code" => "28" } ] }
      ]
    )
    run = build(patient("pt-001"), mapped)

    assert_equal false, fact(run, "visit")
    assert_equal true, fact(run, "clinic_mapped")
  end

  # Every non-cancelled encounter in the window counts, whatever its class:
  # one of another class, such as HH, keeps its class, so it is not unmapped.
  def test_clinic_mapped_counts_an_encounter_of_any_class
    [ "28", nil ].each do |clinic|
      run = build(patient("pt-001"), encounter("pt-001", klass: "HH", clinic: clinic))

      assert_equal false, fact(run, "visit"), clinic.inspect
      assert_equal true, fact(run, "clinic_mapped"), clinic.inspect
    end
  end

  def test_clinic_mapped_window_boundaries
    {
      WINDOW_START - 1 => nil,
      WINDOW_START => false,
      PERIOD.last => false,
      PERIOD.last + 1 => nil
    }.each do |date, expected|
      run = build(patient("pt-001"), unmapped_encounter("pt-001", date: date))

      assert_equal [ expected ], [ fact(run, "clinic_mapped") ], date.iso8601
    end
  end

  def test_clinic_mapped_ignores_an_unmapped_encounter_outside_the_window
    [ WINDOW_START - 1, PERIOD.last + 1 ].each do |date|
      run = build(
        patient("pt-001"),
        unmapped_encounter("pt-001", id: "enc-a", date: date),
        encounter("pt-001", id: "enc-b", date: Date.new(2025, 6, 1), klass: nil)
      )

      assert_equal false, fact(run, "visit"), date.iso8601
      assert_equal true, fact(run, "clinic_mapped"), date.iso8601
    end
  end

  # An undated encounter is a candidate (so the fact is not nil), but it can
  # never be a visit, so it never shows the unmapped signature.
  def test_clinic_mapped_counts_undated_encounters
    assert_equal [ true ], [ fact(build(patient("pt-001"), unmapped_encounter("pt-001", date: nil)), "clinic_mapped") ]
    assert_equal true, fact(build(patient("pt-001"), encounter("pt-001", date: nil)), "clinic_mapped")
  end

  def test_clinic_mapped_ignores_cancelled_unmapped_encounters
    cancelled = [
      unmapped_encounter("pt-001", id: "enc-b", status: "cancelled"),
      unmapped_encounter("pt-001", id: "enc-c", status: "entered-in-error")
    ]
    run = build(patient("pt-001"), encounter("pt-001", id: "enc-a", klass: nil), cancelled)

    assert_equal false, fact(run, "visit")
    assert_equal true, fact(run, "clinic_mapped")
    assert_nil fact(build(patient("pt-001"), cancelled), "clinic_mapped")
  end

  # -- lab_in_taxonomy -------------------------------------------------------

  def test_lab_in_taxonomy_is_nil_without_observations
    assert_nil fact(build(patient("pt-001"), encounter("pt-001")), "lab_in_taxonomy")
  end

  def test_lab_in_taxonomy_is_true_for_an_a1c_loinc_lab_in_the_period
    run = build(patient("pt-001"), lab("pt-001", code: "4548-4"))

    assert_equal true, fact(run, "lab_in_taxonomy")
  end

  # The decision on rook#141 (PR #250): a lab that is not mapped to the
  # taxonomy makes the fact unknown for its patient, never true or false.
  def test_lab_in_taxonomy_is_unknown_for_a_local_lab_code
    run = build(patient("pt-001"), lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C"))

    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  def test_lab_in_taxonomy_is_unknown_for_an_a1c_code_in_another_system
    run = build(patient("pt-001"), lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "4548-4"))

    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  def test_lab_in_taxonomy_is_unknown_for_a_lab_without_a_code
    run = build(patient("pt-001"), lab("pt-001").except("code"))

    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  # An unmapped lab wins over the A1c the evaluation recognises, so adding or
  # removing that A1c cannot flip the fact.
  def test_lab_in_taxonomy_is_unknown_beside_a_recognised_lab_when_another_lab_is_unmapped
    run = build(
      patient("pt-001"),
      lab("pt-001", id: "lab-a", code: "4548-4"),
      lab("pt-001", id: "lab-b", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C"),
      lab("pt-001", id: "lab-c", code: "2345-7", value: 101)
    )

    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  def test_lab_in_taxonomy_is_unknown_when_no_lab_is_recognised
    run = build(
      patient("pt-001"),
      lab("pt-001", id: "lab-b", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C"),
      lab("pt-001", id: "lab-c", code: "2345-7", value: 101)
    )

    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  # The evaluation reads a lab by its FIRST code.coding entry
  # (Population#obs_code), so the fact does too.
  def test_lab_in_taxonomy_recognises_a_lab_by_its_first_coding_only
    local = { "system" => LOCAL_LAB_SYSTEM, "code" => "X1" }
    a1c = { "system" => T::LOINC, "code" => "17856-6" }
    local_first = lab("pt-001").merge("code" => { "coding" => [ local, a1c ] })
    a1c_first = lab("pt-001").merge("code" => { "coding" => [ a1c, local ] })

    assert_equal [ nil ], [ fact(build(patient("pt-001"), local_first), "lab_in_taxonomy") ]
    assert_equal true, fact(build(patient("pt-001"), a1c_first), "lab_in_taxonomy")
  end

  def test_lab_in_taxonomy_agrees_with_the_evaluation_about_a_lab_coded_local_first
    local_first = lab("pt-001", value: 7.1).merge(
      "code" => { "coding" => [ { "system" => LOCAL_LAB_SYSTEM, "code" => "X1" }, { "system" => T::LOINC, "code" => "4548-4" } ] }
    )
    resources = diabetic("pt-001", a1c: 7.1).reject { |resource| resource["resourceType"] == "Observation" }
    run = build(resources, local_first)

    assert_equal [ "pt-001" ], run.population(GOOD, "denominator")
    assert_equal [], run.population(GOOD, "numerator")
    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  def test_lab_in_taxonomy_ignores_observations_that_are_not_laboratory
    vital = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "VITAL-X", category: "vital-signs")
    uncategorised = lab("pt-001", id: "obs-b", system: LOCAL_LAB_SYSTEM, code: "LOCAL-Y").except("category")
    wrong_system = lab("pt-001", id: "obs-c", system: LOCAL_LAB_SYSTEM, code: "LOCAL-Z").merge(
      "category" => [ { "coding" => [ { "system" => LOCAL_LAB_SYSTEM, "code" => "laboratory" } ] } ]
    )

    a1c = lab("pt-001", id: "lab-a1c", code: "4548-4")

    assert_nil fact(build(patient("pt-001"), vital, uncategorised, wrong_system), "lab_in_taxonomy")
    assert_equal true, fact(build(patient("pt-001"), vital, uncategorised, wrong_system, a1c), "lab_in_taxonomy")
  end

  def test_lab_in_taxonomy_finds_the_laboratory_category_in_any_concept
    categorised = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C").merge(
      "category" => [
        { "coding" => [ { "system" => LOCAL_LAB_SYSTEM, "code" => "chem" } ] },
        { "coding" => [ { "system" => LOCAL_LAB_SYSTEM, "code" => "panel" },
                        { "system" => OBS_CATEGORY, "code" => "laboratory" } ] }
      ]
    )

    a1c = lab("pt-001", id: "lab-a1c", code: "4548-4")

    assert_equal [ nil ], [ fact(build(patient("pt-001"), categorised), "lab_in_taxonomy") ]
    assert_equal [ nil ], [ fact(build(patient("pt-001"), categorised, a1c), "lab_in_taxonomy") ]
  end

  # An unmapped lab makes the fact unknown whatever its date, alone or beside
  # an A1c the evaluation recognises in the period.
  def test_lab_in_taxonomy_is_unknown_for_an_unmapped_lab_on_either_side_of_the_period_boundaries
    a1c = lab("pt-001", id: "lab-a1c", code: "4548-4")
    [ PERIOD.first - 1, PERIOD.first, PERIOD.last, PERIOD.last + 1 ].each do |date|
      local = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C", date: date)

      assert_equal [ nil ], [ fact(build(patient("pt-001"), local), "lab_in_taxonomy") ], date.iso8601
      assert_equal [ nil ], [ fact(build(patient("pt-001"), local, a1c), "lab_in_taxonomy") ], date.iso8601
    end
  end

  def test_lab_in_taxonomy_is_unknown_for_an_unmapped_lab_whatever_its_issued_and_effective_dates
    a1c = lab("pt-001", id: "lab-a1c", code: "4548-4")
    issued_in = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C", date: PERIOD.first - 10, issued: PERIOD.first + 5)
    issued_out = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C", date: PERIOD.last - 5, issued: PERIOD.last + 10)

    [ issued_in, issued_out ].each do |local|
      assert_equal [ nil ], [ fact(build(patient("pt-001"), local), "lab_in_taxonomy") ], local["issued"]
      assert_equal [ nil ], [ fact(build(patient("pt-001"), local, a1c), "lab_in_taxonomy") ], local["issued"]
    end
  end

  # An undated unmapped lab is still a lab that is not mapped to the taxonomy.
  def test_lab_in_taxonomy_is_unknown_for_an_undated_unrecognised_lab
    a1c = lab("pt-001", id: "lab-a1c", code: "4548-4")
    undated_local = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C", date: nil)

    assert_equal [ nil ], [ fact(build(patient("pt-001"), undated_local), "lab_in_taxonomy") ]
    assert_equal [ nil ], [ fact(build(patient("pt-001"), undated_local, a1c), "lab_in_taxonomy") ]
  end

  # The evaluation cannot use an A1c without a date, so an undated recognised
  # lab is not "in the taxonomy" (true); the fact is unknown.
  def test_lab_in_taxonomy_is_nil_for_only_recognised_but_undated_labs
    undated_a1c = lab("pt-001", id: "lab-a", code: "4548-4", date: nil)
    other_undated_a1c = lab("pt-001", id: "lab-b", code: "17856-6", date: nil)

    assert_nil fact(build(patient("pt-001"), undated_a1c), "lab_in_taxonomy")
    assert_nil fact(build(patient("pt-001"), undated_a1c, other_undated_a1c), "lab_in_taxonomy")
  end

  def test_lab_in_taxonomy_is_decided_by_the_other_labs_of_a_patient_with_an_undated_recognised_lab
    undated_a1c = lab("pt-001", id: "lab-a", code: "4548-4", date: nil)
    local = lab("pt-001", id: "lab-b", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C")
    undated_local = lab("pt-001", id: "lab-b", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C", date: nil)
    dated_a1c = lab("pt-001", id: "lab-b", code: "4548-4")

    assert_equal [ nil ], [ fact(build(patient("pt-001"), undated_a1c, local), "lab_in_taxonomy") ]
    assert_equal [ nil ], [ fact(build(patient("pt-001"), undated_a1c, undated_local), "lab_in_taxonomy") ]
    assert_equal true, fact(build(patient("pt-001"), undated_a1c, dated_a1c), "lab_in_taxonomy")
  end

  def test_lab_in_taxonomy_is_nil_for_a_recognised_lab_outside_the_period
    [ PERIOD.first - 1, PERIOD.last + 1 ].each do |date|
      assert_nil fact(build(patient("pt-001"), lab("pt-001", code: "4548-4", date: date)), "lab_in_taxonomy"), date.iso8601
    end
  end

  def test_lab_in_taxonomy_is_unknown_when_the_only_recognised_lab_is_outside_the_period
    run = build(
      patient("pt-001"),
      lab("pt-001", id: "lab-a", code: "4548-4", date: PERIOD.first - 1),
      lab("pt-001", id: "lab-b", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C")
    )

    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  def test_lab_in_taxonomy_is_unknown_for_an_unrecognised_lab_outside_the_period_beside_an_a1c
    run = build(
      patient("pt-001"),
      lab("pt-001", id: "lab-a", code: "4548-4"),
      lab("pt-001", id: "lab-b", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C", date: PERIOD.first - 1)
    )

    assert_equal [ nil ], [ fact(run, "lab_in_taxonomy") ]
  end

  # -- beneficiary_status ----------------------------------------------------

  def test_beneficiary_status_is_true_for_any_non_empty_beneficiary_class
    assert_equal true, fact(build(patient("pt-001", beneficiary: "01")), "beneficiary_status")

    run = build(patient("pt-001", beneficiary: "06"), encounter("pt-001"))

    assert_equal true, fact(run, "beneficiary_status")
    assert_equal [], run.population(DEP18, "denominator")
  end

  # rook#255: a missing beneficiary class is "could not determine", never
  # "not 01". The patient is held out, so the run is unreadable.
  def test_a_patient_without_the_beneficiary_extension_makes_the_run_unreadable
    run = build(patient("pt-001", beneficiary: nil), encounter("pt-001"))

    assert_unreadable run
    assert_match(/1 patients could not be determined/, run.reason)
  end

  def test_a_patient_without_any_extension_array_makes_the_run_unreadable
    run = build(patient("pt-001").except("extension"))

    assert_unreadable run
    assert_match(/1 patients could not be determined/, run.reason)
  end

  # An unreadable beneficiary extension (no non-empty String valueCode) is not
  # a determined class either (rook#255).
  def test_an_unreadable_beneficiary_value_code_makes_the_run_unreadable
    [ "", 1 ].each do |value|
      run = build(patient("pt-001", beneficiary: value))

      assert_unreadable run, value.inspect
      assert_match(/1 patients could not be determined/, run.reason, value.inspect)
    end

    no_value = patient("pt-001", beneficiary: nil)
    no_value["extension"] << { "url" => T::IHS_BENEFICIARY_EXT }

    assert_unreadable build(no_value)
  end

  # -- patient key -----------------------------------------------------------

  def test_resource_id_key_uses_the_patient_id
    run = build(patient("pt-001", identifiers: { KEY_SYSTEM => "key-001" }), encounter("pt-001"))

    assert_equal [ "pt-001" ], run.population(DEP18, "denominator")
    assert_equal [ "pt-001" ], run.to_h["patients"].keys
    assert_nil run.patient_facts("key-001")
  end

  def test_identifier_key_maps_populations_and_patients
    run = build(
      patient("res-a", identifiers: { OTHER_SYSTEM => "other-1", KEY_SYSTEM => "pt-001" }),
      encounter("res-a"),
      phq9("res-a"),
      patient("res-b", identifiers: { KEY_SYSTEM => "pt-002" }, beneficiary: "04"),
      encounter("res-b", clinic: nil),
      patient_key: KEY_SYSTEM
    )

    assert run.readable?, run.reason
    assert_equal [ "pt-001" ], run.population(DEP18, "denominator")
    assert_equal [ "pt-001" ], run.population(DEP18, "numerator")
    assert_equal %w[pt-001 pt-002], run.to_h["patients"].keys.sort
    assert_equal(
      { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => nil, "beneficiary_status" => true },
      run.patient_facts("pt-001")
    )
    assert_equal(
      { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => nil, "beneficiary_status" => true },
      run.patient_facts("pt-002")
    )
    assert_nil run.patient_facts("res-a")
    assert_nil run.patient_facts("other-1")
  end

  def test_identifier_key_accepts_the_same_value_repeated
    repeated = patient("res-a", identifiers: { KEY_SYSTEM => "pt-001" })
    repeated["identifier"] << { "system" => KEY_SYSTEM, "value" => "pt-001" }
    run = build(repeated, encounter("res-a"), patient_key: KEY_SYSTEM)

    assert run.readable?, run.reason
    assert_equal [ "pt-001" ], run.population(DEP18, "denominator")
  end

  # -- data problems: unreadable, never raised -------------------------------

  def test_resources_that_are_not_an_array_are_unreadable
    [ nil, "resources", { "resourceType" => "Patient", "id" => "pt-001" }, 7 ].each do |resources|
      run = Run.from_gpra(resources: resources, period: PERIOD, source: "epic-after", patient_key: :resource_id)

      assert_unreadable run, resources.inspect
    end
  end

  def test_an_element_that_is_not_a_hash_is_unreadable
    [ nil, "Patient/pt-001", [ patient("pt-002") ] ].each do |element|
      assert_unreadable build(patient("pt-001"), encounter("pt-001"), [ element ]), element.inspect
    end
  end

  def test_two_patients_with_the_same_id_are_unreadable
    run = build(patient("pt-001"), patient("pt-001", beneficiary: nil), encounter("pt-001"))

    assert_unreadable run
  end

  def test_identifier_key_missing_on_a_patient_is_unreadable
    run = build(
      patient("res-a", identifiers: { KEY_SYSTEM => "pt-001" }),
      patient("res-b", identifiers: { OTHER_SYSTEM => "pt-002" }),
      patient_key: KEY_SYSTEM
    )

    assert_unreadable run
    assert_unreadable build(patient("res-a"), patient_key: KEY_SYSTEM)
  end

  def test_identifier_key_value_that_is_not_a_non_empty_string_is_unreadable
    [ "", nil, 1001 ].each do |value|
      run = build(patient("res-a", identifiers: { KEY_SYSTEM => value }), patient_key: KEY_SYSTEM)

      assert_unreadable run, value.inspect
    end
  end

  def test_identifier_key_with_two_different_values_is_unreadable
    conflicted = patient("res-a", identifiers: { KEY_SYSTEM => "pt-001" })
    conflicted["identifier"] << { "system" => KEY_SYSTEM, "value" => "pt-009" }

    assert_unreadable build(conflicted, encounter("res-a"), patient_key: KEY_SYSTEM)
  end

  def test_two_patients_sharing_one_identifier_key_are_unreadable
    run = build(
      patient("res-a", identifiers: { KEY_SYSTEM => "pt-001" }),
      patient("res-b", identifiers: { KEY_SYSTEM => "pt-001" }),
      patient_key: KEY_SYSTEM
    )

    assert_unreadable run
  end

  def test_an_unparseable_date_is_unreadable
    bad_visit = encounter("pt-001")
    bad_visit["period"]["start"] = "not-a-date"

    assert_unreadable build(patient("pt-001"), bad_visit)
  end

  def test_an_unparseable_birth_date_is_unreadable
    bad_birth = patient("pt-001").merge("birthDate" => "not-a-date")

    assert_unreadable build(bad_birth, encounter("pt-001"))
  end

  def test_a_patient_without_an_id_is_unreadable
    assert_unreadable build(patient("pt-001").except("id"))
    assert_unreadable build(patient("pt-001", identifiers: { KEY_SYSTEM => "pt-001" }).except("id"), patient_key: KEY_SYSTEM)
  end

  def test_a_patient_without_a_birth_date_is_unreadable
    assert_unreadable build(patient("pt-001").except("birthDate"), encounter("pt-001"))
  end

  def test_an_unreadable_built_run_compares_as_not_determined
    bad_visit = encounter("pt-001")
    bad_visit["period"]["start"] = "not-a-date"
    before = build(patient("pt-001"), encounter("pt-001"))
    after = build(patient("pt-001"), bad_visit, source: "epic-after")

    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "not_determined", result["status"]
    assert_nil result["difference_count"]
    assert_nil result["unexplained_count"]
    assert_equal LABELS.sort, result["measures"].map { |row| row["measure"] }
    result["measures"].each do |row|
      assert_equal "not_determined", row["status"], row["measure"]
      assert_nil row["populations"]["denominator"]["after"], row["measure"]
    end
  end

  # -- programmer errors: raised ---------------------------------------------

  def test_source_must_be_a_non_empty_string
    [ nil, "", :rpms, 7 ].each do |source|
      assert_raises(ArgumentError, source.inspect) do
        Run.from_gpra(resources: [], period: PERIOD, source: source, patient_key: :resource_id)
      end
    end
  end

  def test_patient_key_must_be_resource_id_or_a_non_empty_string
    [ nil, "", :mrn, 7, [ KEY_SYSTEM ] ].each do |patient_key|
      assert_raises(ArgumentError, patient_key.inspect) do
        Run.from_gpra(resources: [], period: PERIOD, source: "rpms-before", patient_key: patient_key)
      end
    end
  end

  def test_period_must_be_a_reporting_period_or_a_date_range
    [ nil, "2025", Date.new(2025, 1, 1), 1..2, "2025-01-01".."2025-12-31", PERIOD_HASH ].each do |period|
      assert_raises(ArgumentError, period.inspect) do
        Run.from_gpra(resources: [], period: period, source: "rpms-before", patient_key: :resource_id)
      end
    end
  end

  def test_a_programmer_error_is_raised_even_when_the_data_is_bad_too
    assert_raises(ArgumentError) do
      Run.from_gpra(resources: nil, period: PERIOD, source: "", patient_key: :resource_id)
    end
  end

  # -- to_h / to_json --------------------------------------------------------

  def test_to_h_is_the_json_shaped_document
    run = build(
      patient("pt-001"), encounter("pt-001"), phq9("pt-001"),
      patient("pt-002", beneficiary: "04"), undetermined_encounter("pt-002"),
      lab("pt-002", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C")
    )
    all_facts = %w[visit clinic_mapped lab_in_taxonomy beneficiary_status]
    no_lab = %w[visit clinic_mapped beneficiary_status]
    reads_no_lab = { "denominator" => no_lab, "numerator" => no_lab }
    glycemic = {
      "denominator" => [], "numerator" => [],
      "explained_by" => { "denominator" => no_lab, "numerator" => all_facts }
    }
    empty = { "denominator" => [], "numerator" => [], "explained_by" => reads_no_lab }

    assert_equal(
      {
        "source" => "rpms-before",
        "period" => { "start" => "2025-01-01", "end" => "2025-12-31" },
        "measures" => {
          POOR => glycemic, GOOD => glycemic, CHBP => empty, DEP12 => empty,
          DEP18 => { "denominator" => [ "pt-001" ], "numerator" => [ "pt-001" ], "explained_by" => reads_no_lab }
        },
        "patients" => {
          "pt-001" => {
            "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => nil, "beneficiary_status" => true
          },
          "pt-002" => {
            "visit" => false, "clinic_mapped" => false, "lab_in_taxonomy" => nil, "beneficiary_status" => true
          }
        }
      },
      run.to_h
    )
  end

  def test_to_h_of_a_loaded_run_is_the_document_it_was_built_from
    document = {
      "source" => "rpms-before",
      "period" => { "start" => "2025-07-01", "end" => "2026-06-30" },
      "measures" => {
        DEP18 => { "denominator" => %w[pt-001 pt-002], "numerator" => [ "pt-001" ], "exclusion" => [ "pt-003" ] }
      },
      "patients" => {
        "pt-001" => { "visit" => true, "clinic_mapped" => true },
        "pt-002" => { "visit" => true, "beneficiary_status" => nil },
        "pt-003" => {}
      }
    }

    assert_equal document, Run.from_h(document).to_h
  end

  def test_to_json_is_the_json_of_to_h
    run = build(membership_resources)
    document = run.to_h

    assert_equal document, JSON.parse(run.to_json)
    assert_equal "rpms-before", JSON.parse(run.to_json)["source"]
  end

  def test_from_h_round_trips_a_built_run
    run = build(membership_resources, lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-A1C"))
    copy = Run.from_h(JSON.parse(JSON.generate(run.to_h)))

    assert copy.readable?, copy.reason
    assert_equal "rpms-before", copy.source
    assert_equal PERIOD_HASH, copy.period
    assert_equal LABELS.sort, copy.measure_labels.sort
    LABELS.each do |label|
      assert_equal run.population(label, "denominator"), copy.population(label, "denominator"), label
      assert_equal run.population(label, "numerator"), copy.population(label, "numerator"), label
      refute copy.reports?(label, "exclusion"), label
    end
    assert_equal %w[pt-001 pt-002 pt-004 pt-005 pt-006], copy.population(DEP18, "denominator").sort
    %w[pt-001 pt-002 pt-003 pt-004 pt-005 pt-006 pt-007].each do |key|
      assert_equal run.patient_facts(key), copy.patient_facts(key), key
    end
    assert_equal(
      { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => nil, "beneficiary_status" => true },
      copy.patient_facts("pt-001")
    )
    assert_equal run.to_h, copy.to_h
  end

  def test_to_h_of_an_unreadable_run_carries_only_the_reason
    run = Run.unreadable("broken file")

    assert_equal({ "readable" => false, "reason" => "broken file" }, run.to_h)
    assert_equal({ "readable" => false, "reason" => "broken file" }, JSON.parse(run.to_json))
    refute Run.from_h(run.to_h).readable?
  end

  def test_to_h_of_an_unreadable_built_run_carries_its_reason
    run = build(patient("pt-001"), patient("pt-001"))

    assert_unreadable run
    assert_equal({ "readable" => false, "reason" => run.reason }, run.to_h)
  end

  # -- end to end ------------------------------------------------------------

  # rook#255: a lost beneficiary extension is "could not determine", never
  # "not 01". The after run holds the patient out, so the comparison is not
  # determined rather than explaining the patient leaving.
  def test_a_lost_beneficiary_extension_makes_the_comparison_not_determined
    before = build(
      patient("rpms-1", identifiers: { KEY_SYSTEM => "pt-001" }), encounter("rpms-1"),
      patient("rpms-2", identifiers: { KEY_SYSTEM => "pt-002" }), encounter("rpms-2"),
      source: "rpms-before", patient_key: KEY_SYSTEM
    )
    after = build(
      patient("epic-a", identifiers: { KEY_SYSTEM => "pt-001" }), encounter("epic-a"),
      patient("epic-b", identifiers: { KEY_SYSTEM => "pt-002" }, beneficiary: nil), encounter("epic-b"),
      source: "epic-after", patient_key: KEY_SYSTEM
    )

    assert before.readable?, before.reason
    assert_unreadable after
    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "not_determined", result["status"]
    result["measures"].each { |row| refute_equal "determined", row["status"] }
    assert_match(/1 patients could not be determined/, JSON.generate(result))
  end

  # A determined non-AI/AN class ("04") still takes the patient out of the
  # User Population: that is a membership change, not a missing fact.
  def test_a_changed_beneficiary_class_takes_the_patient_out_of_the_population
    before = build(
      patient("rpms-1", identifiers: { KEY_SYSTEM => "pt-001" }), encounter("rpms-1"),
      patient("rpms-2", identifiers: { KEY_SYSTEM => "pt-002" }), encounter("rpms-2"),
      source: "rpms-before", patient_key: KEY_SYSTEM
    )
    after = build(
      patient("epic-a", identifiers: { KEY_SYSTEM => "pt-001" }), encounter("epic-a"),
      patient("epic-b", identifiers: { KEY_SYSTEM => "pt-002" }, beneficiary: "04"), encounter("epic-b"),
      source: "epic-after", patient_key: KEY_SYSTEM
    )

    result = Rook::Continuity.compare(before, after).to_h
    measure = result["measures"].find { |row| row["measure"] == DEP18 }

    assert_equal "determined", result["status"]
    assert_equal({ "before" => 2, "after" => 1, "difference" => -1 }, measure["populations"]["denominator"])
    assert_equal(%w[pt-002], measure["differences"].map { |row| row["patient_key"] })
  end

  private

  def build(*resources, period: PERIOD, source: "rpms-before", patient_key: :resource_id)
    Run.from_gpra(resources: resources.flatten(1), period: period, source: source, patient_key: patient_key)
  end

  def fact(run, name, key = "pt-001")
    facts = run.patient_facts(key)

    assert_kind_of Hash, facts, "no facts for #{key} (#{run.reason.inspect})"
    assert facts.key?(name), "facts for #{key} lack #{name}: #{facts.inspect}"
    facts[name]
  end

  def assert_unreadable(run, message = nil)
    assert_instance_of Run, run, message
    refute run.readable?, message
    assert_kind_of String, run.reason, message
    refute_empty run.reason.strip, message
    assert_equal [], run.measure_labels, message
  end

  # A User Population adult unless told otherwise: AI/AN beneficiary in a GPRA
  # community. beneficiary: nil drops the beneficiary extension.
  def patient(id, dob: Date.new(1980, 5, 5), beneficiary: "01", identifiers: nil)
    extension = [ { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true } ]
    extension.unshift({ "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary }) unless beneficiary.nil?
    resource = {
      "resourceType" => "Patient",
      "id" => id,
      "gender" => "female",
      "birthDate" => dob.iso8601,
      "extension" => extension
    }
    if identifiers
      resource["identifier"] = identifiers.map { |system, value| { "system" => system, "value" => value } }
    end
    resource
  end

  # klass: nil drops class; clinic: nil drops the IHS clinic coding; date: nil
  # drops period.
  def encounter(patient_id, id: nil, date: Date.new(2025, 6, 1), klass: "AMB", clinic: "28", status: "finished")
    resource = {
      "resourceType" => "Encounter",
      "id" => id || "enc-#{patient_id}",
      "status" => status,
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["class"] = { "system" => ACT_CODE, "code" => klass } if klass
    resource["type"] = [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => clinic } ] } ] if clinic
    resource["period"] = { "start" => date.iso8601 } if date
    resource
  end

  # An encounter that lost its class and its IHS clinic coding.
  def unmapped_encounter(patient_id, id: nil, date: Date.new(2025, 6, 1), status: "finished")
    encounter(patient_id, id: id, date: date, klass: nil, clinic: nil, status: status)
  end

  # The site-profile mapping-gap shape (docs/measures/fhir-mapping.md): no IHS
  # clinic coding, no class, the site's own coding kept. It carries no
  # undetermined marker: a marked encounter holds its patient out and makes the
  # run unreadable (see site_profile_report_round1_test.rb).
  def undetermined_encounter(patient_id, date: Date.new(2025, 6, 1))
    encounter(patient_id, date: date, klass: nil, clinic: nil).merge(
      "type" => [ { "coding" => [ { "system" => SITE_DEPARTMENT_SYSTEM, "code" => "DEPT-X" } ] } ]
    )
  end

  def lab(patient_id, id: nil, system: T::LOINC, code: "4548-4", date: Date.new(2025, 6, 1), issued: nil,
          category: "laboratory", value: 6.5)
    resource = {
      "resourceType" => "Observation",
      "id" => id || "lab-#{patient_id}",
      "status" => "final",
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY, "code" => category } ] } ],
      "code" => { "coding" => [ { "system" => system, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "valueQuantity" => { "value" => value, "unit" => "%" }
    }
    resource["effectiveDateTime"] = date.iso8601 if date
    resource["issued"] = issued.iso8601 if issued
    resource
  end

  def phq9(patient_id, date: Date.new(2025, 6, 1))
    {
      "resourceType" => "Observation",
      "id" => "phq-#{patient_id}",
      "status" => "final",
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY, "code" => "survey" } ] } ],
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => T::PHQ9_LOINC } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "effectiveDateTime" => date.iso8601,
      "valueInteger" => 3
    }
  end

  def condition(patient_id, id:, code:, category:, onset: nil, recorded: nil)
    resource = {
      "resourceType" => "Condition",
      "id" => id,
      "category" => [ { "coding" => [ { "system" => CONDITION_CATEGORY, "code" => category } ] } ],
      "code" => { "coding" => [ { "system" => T::ICD10, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }
    resource["onsetDateTime"] = onset.iso8601 if onset
    resource["recordedDate"] = recorded.iso8601 if recorded
    resource
  end

  def blood_pressure(patient_id, systolic:, diastolic:, date:)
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

  def diabetic(id, a1c:)
    [
      patient(id, dob: Date.new(1970, 2, 2)),
      encounter(id, id: "enc-#{id}-a", date: Date.new(2025, 3, 1)),
      encounter(id, id: "enc-#{id}-b", date: Date.new(2025, 9, 1)),
      condition(id, id: "dm-#{id}", code: "E11.9", category: "problem-list-item", onset: Date.new(2020, 1, 1)),
      lab(id, date: Date.new(2025, 9, 1), value: a1c)
    ]
  end

  # pt-001 adult, unscreened; pt-002 adult, screened; pt-003 aged 14, screened;
  # pt-004 diabetic, A1c 10.2; pt-005 diabetic, A1c 7.1; pt-006 hypertensive
  # with a controlled blood pressure; pt-007 a non-AI/AN beneficiary class
  # ("04"). A missing beneficiary class is "could not determine" and would hold
  # the patient out of the run (rook#255), so pt-007 carries a known class.
  def membership_resources
    [
      patient("pt-001"), encounter("pt-001"),
      patient("pt-002"), encounter("pt-002"), phq9("pt-002"),
      patient("pt-003", dob: Date.new(2010, 3, 3)), encounter("pt-003"), phq9("pt-003"),
      diabetic("pt-004", a1c: 10.2),
      diabetic("pt-005", a1c: 7.1),
      patient("pt-006", dob: Date.new(1970, 2, 2)), encounter("pt-006", date: Date.new(2025, 3, 1)),
      condition("pt-006", id: "htn-pt-006", code: "I10", category: "encounter-diagnosis", recorded: Date.new(2025, 3, 1)),
      blood_pressure("pt-006", systolic: 128, diastolic: 78, date: Date.new(2025, 3, 1)),
      patient("pt-007", beneficiary: "04"), encounter("pt-007")
    ].flatten(1)
  end
end
