# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "date"
require "json"
require_relative "gpra_resources"

# rook#141, second slice, review rounds: what Run.from_gpra must also hold.
# Facts explain only moves in populations that read them; the facts mirror
# what the evaluation reads; dates and references are strict; malformed
# shapes never raise. Synthetic patients only.
class Rook::Continuity::RunFromGpraAmendmentTest < Minitest::Test
  include ContinuityGpraResources

  ALL_FACTS = %w[visit clinic_mapped lab_in_taxonomy beneficiary_status].freeze
  NO_LAB = %w[visit clinic_mapped beneficiary_status].freeze
  # Lab results are read by the glycemic numerators and by nothing else.
  READS_NO_LAB = { "denominator" => NO_LAB, "numerator" => NO_LAB }.freeze
  GLYCEMIC = { "denominator" => NO_LAB, "numerator" => ALL_FACTS }.freeze
  EXPLAINED_BY = { POOR => GLYCEMIC, GOOD => GLYCEMIC, CHBP => READS_NO_LAB, DEP12 => READS_NO_LAB, DEP18 => READS_NO_LAB }.freeze
  GARBAGE_DATES = [ "June", "unknown 12", "2025/06/01", "20250601", "2025-06-01T10:00:00", "not-a-date" ].freeze
  PARTIAL_DATES = %w[2025 2025-06].freeze
  SAME_DAY = [ "2025-06-01", "2025-06-01T10:00:00Z", "2025-06-01T23:30:00-08:00", "2025-06-01T00:15:00.123+09:00" ].freeze

  # -- explained_by ----------------------------------------------------------

  def test_every_measure_names_the_facts_each_population_reads
    run = build(patient("pt-001"), encounter("pt-001"))

    assert run.readable?, run.reason
    EXPLAINED_BY.each do |label, listed|
      assert_equal listed, run.explained_by(label), label
      assert_predicate run.explained_by(label), :frozen?, label
    end
  end

  def test_to_h_carries_explained_by_for_every_measure
    measures = build(patient("pt-001"), encounter("pt-001")).to_h["measures"]

    assert_equal LABELS.sort, measures.keys.sort
    EXPLAINED_BY.each do |label, listed|
      assert_equal listed, measures[label]["explained_by"], label
      assert_equal %w[denominator explained_by numerator], measures[label].keys.sort, label
    end
  end

  def test_an_empty_resource_set_still_names_the_facts
    run = build

    assert run.readable?, run.reason
    assert_equal GLYCEMIC, run.explained_by(GOOD)
    assert_equal READS_NO_LAB, run.explained_by(DEP18)
  end

  def test_explained_by_survives_a_json_round_trip_of_a_built_run
    run = build(diabetic("pt-001", a1c: 7.1))
    copy = Run.from_h(JSON.parse(run.to_json))

    assert copy.readable?, copy.reason
    LABELS.each { |label| assert_equal run.explained_by(label), copy.explained_by(label), label }
    assert_equal READS_NO_LAB, copy.explained_by(CHBP)
    assert_equal GLYCEMIC, copy.explained_by(POOR)
    assert_equal run.to_h, copy.to_h
  end

  # The gate's reproduction: the patient leaves the User Population because
  # the GPRA community extension is gone. An unrelated lab code appearing at
  # the same time must not be offered as the explanation.
  def test_an_unrelated_lab_change_does_not_explain_leaving_depression_screening
    before = build(patient("pt-001"), encounter("pt-001"), lab("pt-001", id: "lab-a1c"))
    after = build(
      patient("pt-001", community: false), encounter("pt-001"),
      lab("pt-001", id: "lab-a1c"), lab("pt-001", id: "lab-glucose", code: "2345-7", value: 101),
      source: "epic-after"
    )

    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal true, fact(after, "lab_in_taxonomy")
    assert_equal %w[pt-001], before.population(DEP18, "denominator")
    assert_equal [], after.population(DEP18, "denominator")

    result = Rook::Continuity.compare(before, after).to_h
    measure = result["measures"].find { |row| row["measure"] == DEP18 }

    assert_equal "determined", result["status"]
    assert_equal(
      [ {
        "patient_key" => "pt-001", "population" => "denominator", "change" => "left",
        "explained" => false, "reasons" => [], "differing_facts" => {}
      } ],
      measure["differences"]
    )
    assert_equal 1, measure["unexplained_count"]
    assert_equal 1, result["unexplained_count"]
  end

  # The decision on PR #250: the recoded A1c is a lab that is not mapped to
  # the taxonomy, so the fact is unknown after and the leave is unexplained.
  def test_a_lab_code_leaving_the_taxonomy_leaves_the_glycemic_numerator_unexplained
    before = build(diabetic("pt-001", a1c: 7.1))
    after = build(diabetic("pt-001", a1c: 7.1, lab_system: LOCAL_LAB_SYSTEM, lab_code: "LAB-A1C"), source: "epic-after")

    assert_equal ALL_FACTS, before.explained_by(GOOD)["numerator"]
    assert_equal ALL_FACTS, after.explained_by(GOOD)["numerator"]
    assert_equal %w[pt-001], before.population(GOOD, "numerator")
    assert_equal [], after.population(GOOD, "numerator")
    assert_equal true, fact(before, "lab_in_taxonomy")
    assert_equal [ nil ], [ fact(after, "lab_in_taxonomy") ]

    result = Rook::Continuity.compare(before, after).to_h
    rows = result["measures"].find { |row| row["measure"] == GOOD }["differences"]

    assert_equal(
      [ {
        "patient_key" => "pt-001", "population" => "numerator", "change" => "left",
        "explained" => false, "reasons" => [], "differing_facts" => {}
      } ],
      rows.select { |row| row["population"] == "numerator" }
    )
    assert_equal 1, result["unexplained_count"]
    assert_equal [], result["measures"].find { |row| row["measure"] == DEP18 }["differences"]
  end

  # -- clinic_mapped: an encounter of another class is never the mapping gap --

  def test_clinic_mapped_ignores_an_unmapped_encounter_of_a_class_that_cannot_qualify
    run = build(
      patient("pt-001"),
      encounter("pt-001", id: "enc-a"),
      encounter("pt-001", id: "enc-b", klass: "HH", clinic: nil)
    )

    assert_equal true, fact(run, "clinic_mapped")
    assert_equal true, fact(run, "visit")
  end

  # An encounter of another class keeps its class, so it does not carry the
  # unmapped signature, with or without a clinic code.
  def test_clinic_mapped_is_true_when_only_encounters_of_another_class_exist
    [ "28", nil ].each do |clinic|
      run = build(patient("pt-001"), encounter("pt-001", klass: "HH", clinic: clinic))

      assert_equal true, fact(run, "clinic_mapped"), clinic.inspect
      assert_equal false, fact(run, "visit"), clinic.inspect
    end
  end

  def test_clinic_mapped_is_true_for_each_qualifying_class_that_lost_only_its_clinic_code
    %w[AMB SS OBSENC IMP VR].each do |klass|
      run = build(patient("pt-001"), encounter("pt-001", klass: klass, clinic: nil), encounter("pt-001", id: "enc-hh", klass: "HH"))

      assert_equal true, fact(run, "visit"), klass
      assert_equal true, fact(run, "clinic_mapped"), klass
    end
  end

  def test_clinic_mapped_is_false_for_an_encounter_without_class_or_clinic_code_beside_a_home_visit
    run = build(patient("pt-001"), unmapped_encounter("pt-001"), encounter("pt-001", id: "enc-hh", klass: "HH"))

    assert_equal false, fact(run, "visit")
    assert_equal [ false ], [ fact(run, "clinic_mapped") ]
  end

  def test_a_home_visit_that_lost_its_clinic_code_does_not_explain_a_lost_visit
    before = build(patient("pt-001"), encounter("pt-001"), encounter("pt-001", id: "enc-hh", klass: "HH"))
    after = build(
      patient("pt-001", community: false), encounter("pt-001"),
      encounter("pt-001", id: "enc-hh", klass: "HH", clinic: nil), source: "epic-after"
    )
    row = Rook::Continuity.compare(before, after).to_h["measures"].find { |entry| entry["measure"] == DEP18 }

    assert_equal true, fact(after, "clinic_mapped")
    assert_equal 1, row["differences"].size
    assert_equal false, row["differences"].first["explained"]
  end

  # -- strict dates ----------------------------------------------------------

  def test_an_encounter_start_must_be_a_full_fhir_date_or_date_time
    SAME_DAY.each do |value|
      run = build(patient("pt-001"), dated(encounter("pt-001"), "period", { "start" => value }))

      assert run.readable?, "#{value}: #{run.reason.inspect}"
      assert_equal true, fact(run, "visit"), value
    end
    assert_dates_rejected { |value| [ patient("pt-001"), dated(encounter("pt-001"), "period", { "start" => value }) ] }
  end

  def test_an_encounter_start_is_strict_whatever_the_encounter_class
    assert_dates_rejected do |value|
      [ patient("pt-001"), encounter("pt-001"),
        dated(encounter("pt-001", id: "enc-b", klass: nil, clinic: nil), "period", { "start" => value }) ]
    end
  end

  def test_a_birth_date_must_be_a_full_fhir_date
    assert_dates_rejected { |value| [ dated(patient("pt-001"), "birthDate", value), encounter("pt-001") ] }
  end

  def test_a_deceased_date_time_must_be_a_full_fhir_date_or_date_time
    SAME_DAY.each do |value|
      run = build(dated(patient("pt-001"), "deceasedDateTime", value), encounter("pt-001"))

      assert run.readable?, "#{value}: #{run.reason.inspect}"
      assert_equal [], run.population(DEP18, "denominator"), value
    end
    assert_dates_rejected { |value| [ dated(patient("pt-001"), "deceasedDateTime", value), encounter("pt-001") ] }
  end

  def test_a_lab_date_must_be_a_full_fhir_date_or_date_time
    %w[effectiveDateTime issued].each do |field|
      SAME_DAY.each do |value|
        run = build(patient("pt-001"), encounter("pt-001"), dated(lab("pt-001", date: nil), field, value))

        assert run.readable?, "#{field} #{value}: #{run.reason.inspect}"
        assert_equal true, fact(run, "lab_in_taxonomy"), "#{field} #{value}"
      end
      assert_dates_rejected(field) do |value|
        [ patient("pt-001"), encounter("pt-001"), dated(lab("pt-001", date: nil), field, value) ]
      end
    end
  end

  # Only the builder reads the date of a lab the taxonomy does not recognise.
  def test_the_date_of_an_unrecognised_lab_is_strict_too
    %w[effectiveDateTime issued].each do |field|
      assert_dates_rejected(field) do |value|
        local = lab("pt-001", system: LOCAL_LAB_SYSTEM, code: "LAB-X", date: nil)
        [ patient("pt-001"), encounter("pt-001"), dated(local, field, value) ]
      end
    end
  end

  def test_a_condition_date_must_be_a_full_fhir_date_or_date_time
    assert_dates_rejected("recordedDate") do |value|
      [ patient("pt-001"), encounter("pt-001"), dated(condition("pt-001"), "recordedDate", value) ]
    end
    assert_dates_rejected("onsetDateTime") do |value|
      [ patient("pt-001"), encounter("pt-001"),
        dated(condition("pt-001", category: "problem-list-item"), "onsetDateTime", value) ]
    end
  end

  def test_a_procedure_date_must_be_a_full_fhir_date_or_date_time
    SAME_DAY.each do |value|
      run = build(patient("pt-001"), encounter("pt-001"), dated(screening_procedure("pt-001"), "performedDateTime", value))

      assert run.readable?, "#{value}: #{run.reason.inspect}"
      assert_equal %w[pt-001], run.population(DEP18, "numerator"), value
    end
    assert_dates_rejected do |value|
      [ patient("pt-001"), encounter("pt-001"), dated(screening_procedure("pt-001"), "performedDateTime", value) ]
    end
  end

  def test_a_bad_date_reason_names_the_patient_it_belongs_to
    bad = dated(lab("pt-002", system: LOCAL_LAB_SYSTEM, code: "LAB-X", date: nil), "effectiveDateTime", "June")
    run = build(patient("pt-001"), encounter("pt-001"), patient("pt-002"), encounter("pt-002"), bad)

    assert_unreadable run
    assert_includes run.reason, "pt-002"
    refute_includes run.reason, "pt-001"
  end

  # -- unresolved references -------------------------------------------------

  def test_a_versioned_reference_is_unreadable_not_a_missing_resource
    each_clinical_resource do |type, resource|
      resource["subject"] = { "reference" => "Patient/pt-001/_history/2" }

      assert_unresolved build(patient("pt-001"), encounter("pt-001", id: "enc-ok"), resource), type, resource["id"]
    end
  end

  def test_a_reference_to_a_patient_outside_the_set_is_unreadable
    ignored = [
      { "resourceType" => "Coverage", "id" => "cov-1", "beneficiary" => { "reference" => "Patient/pt-999" } },
      { "resourceType" => "MedicationRequest", "id" => "med-1", "subject" => { "reference" => "Patient/pt-001/_history/2" } },
      { "resourceType" => "Organization", "id" => "org-1" }
    ]
    run = build(patient("pt-001"), encounter("pt-001"), ignored)

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(DEP18, "denominator")

    each_clinical_resource do |type, resource|
      resource["subject"] = { "reference" => "Patient/pt-999" }

      assert_unresolved build(patient("pt-001"), encounter("pt-001", id: "enc-ok"), resource), type, resource["id"]
    end
  end

  def test_a_resource_without_a_patient_reference_is_unreadable
    each_clinical_resource do |type, resource|
      [ nil, {}, { "display" => "synthetic patient" },
        { "identifier" => { "system" => KEY_SYSTEM, "value" => "pt-001" } }, "Patient/pt-001" ].each do |subject|
        candidate = resource.dup
        subject.nil? ? candidate.delete("subject") : candidate["subject"] = subject

        assert_unresolved build(patient("pt-001"), encounter("pt-001", id: "enc-ok"), candidate), type, resource["id"]
      end
    end
  end

  def test_a_reference_that_is_not_exactly_patient_slash_id_is_unreadable
    references = [
      7, nil, "", "pt-001", "Patient/", "Patient/pt-001/", "/Patient/pt-001", "patient/pt-001", "Group/pt-001",
      "https://example.test/fhir/Patient/pt-001", "urn:uuid:00000000-0000-4000-8000-000000000001",
      [ "Patient/pt-001" ], { "reference" => "Patient/pt-001" }
    ]
    each_clinical_resource do |type, resource|
      references.each do |reference|
        candidate = resource.merge("subject" => { "reference" => reference })
        run = build(patient("pt-001"), encounter("pt-001", id: "enc-ok"), candidate)

        assert_unresolved run, type, resource["id"], reference.inspect
      end
    end
  end

  def test_a_beneficiary_reference_is_held_to_the_same_rule
    each_clinical_resource do |type, resource|
      candidate = resource.except("subject").merge("beneficiary" => { "reference" => "Patient/pt-001/_history/2" })

      assert_unresolved build(patient("pt-001"), encounter("pt-001", id: "enc-ok"), candidate), type, resource["id"]
    end
  end

  def test_an_unresolved_reference_compares_as_not_determined_not_as_a_lost_visit
    before = build(patient("pt-001"), encounter("pt-001"))
    versioned = encounter("pt-001").merge("subject" => { "reference" => "Patient/pt-001/_history/2" })
    after = build(patient("pt-001"), versioned, source: "epic-after")
    result = Rook::Continuity.compare(before, after).to_h

    assert_equal "not_determined", result["status"]
    assert_nil result["difference_count"]
    assert_nil result["unexplained_count"]
    assert_equal LABELS.sort, result["measures"].map { |row| row["measure"] }
    assert(result["measures"].all? { |row| row["status"] == "not_determined" })
  end

  # -- malformed shapes never raise ------------------------------------------

  def test_a_patient_extension_entry_that_is_not_an_object_is_unreadable
    [ [ nil ], [ "x" ], [ 7 ] ].each do |extension|
      run = build(patient("pt-001").merge("extension" => extension), encounter("pt-001"))

      assert_unreadable run, extension.inspect
    end
  end

  def test_an_observation_coding_entry_that_is_not_an_object_is_unreadable
    [ [ "x" ], [ nil ] ].each do |coding|
      run = build(patient("pt-001"), encounter("pt-001"), lab("pt-001").merge("code" => { "coding" => coding }))

      assert_unreadable run, coding.inspect
    end
  end

  def test_a_condition_coding_entry_that_is_not_an_object_is_unreadable
    [ [ nil ], [ "x" ] ].each do |coding|
      malformed = condition("pt-001", recorded: Date.new(2025, 3, 1)).merge("code" => { "coding" => coding })

      assert_unreadable build(patient("pt-001"), encounter("pt-001"), malformed), coding.inspect
    end
  end

  def test_a_malformed_shape_is_reported_with_the_other_patients_undetermined_too
    malformed = lab("pt-002").merge("code" => { "coding" => [ "x" ] })
    run = build(patient("pt-001"), encounter("pt-001"), patient("pt-002"), encounter("pt-002"), malformed)

    assert_unreadable run
    assert_nil run.patient_facts("pt-001")
    assert_equal({ "readable" => false, "reason" => run.reason }, run.to_h)
  end

  # Round 3: these shapes are no longer ignorable. Every value the builder or
  # the evaluation reads is held to its shape.
  def test_shapes_only_the_builder_reads_are_unreadable_too
    {
      "Encounter type" => encounter("pt-001").merge("type" => [ "x" ]),
      "Observation category" => lab("pt-001").merge("category" => "laboratory"),
      "Patient identifier" => patient("pt-002", identifiers: { KEY_SYSTEM => "pt-002" }).merge("identifier" => [ nil, "x" ])
    }.each do |name, malformed|
      run = build(patient("pt-001"), encounter("pt-001", id: "enc-001"), malformed)

      assert_unreadable run, name
    end
  end

  # -- beneficiary_status mirrors the evaluation -----------------------------

  # rook#255: every beneficiary extension is a source. An unreadable one (no
  # non-empty String valueCode) beside a readable "01" is not determined, so
  # the patient is held out and the run is unreadable, whichever comes first.
  def test_an_unreadable_beneficiary_extension_beside_a_readable_one_makes_the_run_unreadable
    first_empty = patient("pt-001", beneficiary: "")
    first_empty["extension"] << { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "01" }
    run = build(first_empty, encounter("pt-001"))

    assert_unreadable run
    assert_match(/1 patients could not be determined/, run.reason)

    first_set = patient("pt-001", beneficiary: "01")
    first_set["extension"] << { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "" }
    run = build(first_set, encounter("pt-001"))

    assert_unreadable run
    assert_match(/1 patients could not be determined/, run.reason)
  end

  def test_a_beneficiary_extension_with_no_value_code_makes_the_run_unreadable
    no_value = patient("pt-001", beneficiary: nil)
    no_value["extension"] << { "url" => T::IHS_BENEFICIARY_EXT }
    no_value["extension"] << { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "01" }
    run = build(no_value, encounter("pt-001"))

    assert_unreadable run
    assert_match(/1 patients could not be determined/, run.reason)
  end

  # -- period ----------------------------------------------------------------

  def test_a_date_time_range_is_not_a_period
    date_subclass = Class.new(Date)
    periods = [
      DateTime.new(2025, 1, 1)..DateTime.new(2025, 12, 31),
      Date.new(2025, 1, 1)..DateTime.new(2025, 12, 31),
      DateTime.new(2025, 1, 1)..Date.new(2025, 12, 31),
      date_subclass.new(2025, 1, 1)..date_subclass.new(2025, 12, 31)
    ]
    periods.each do |period|
      assert_raises(ArgumentError, period.inspect) do
        Run.from_gpra(resources: [], period: period, source: "rpms-before", patient_key: :resource_id)
      end
    end
  end

  # -- patient key -----------------------------------------------------------

  def test_an_identifier_value_of_only_whitespace_is_not_a_key
    [ " ", "   ", "\t", "\n", " \t\r\n " ].each do |value|
      run = build(patient("res-a", identifiers: { KEY_SYSTEM => value }), patient_key: KEY_SYSTEM)

      assert_unreadable run, value.inspect
      assert_includes run.reason, "res-a", value.inspect
    end
  end

  def test_a_whitespace_identifier_value_does_not_compete_with_the_real_key
    keyed = patient("res-a", identifiers: { KEY_SYSTEM => "   " })
    keyed["identifier"] << { "system" => KEY_SYSTEM, "value" => "pt-001" }
    run = build(keyed, encounter("res-a"), patient_key: KEY_SYSTEM)

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(DEP18, "denominator")
    assert_equal %w[pt-001], run.to_h["patients"].keys
  end

  private

  def dated(resource, field, value)
    resource.merge(field => value)
  end

  # Each garbage or partial date makes the run unreadable with a reason that
  # names the patient; the block returns the resources for one date value.
  def assert_dates_rejected(field = nil)
    (GARBAGE_DATES + PARTIAL_DATES).each do |value|
      run = build(yield(value))
      message = [ field, value.inspect ].compact.join(" ")

      assert_unreadable run, message
      assert_includes run.reason, "pt-001", message
    end
  end

  # One resource of each type the evaluation attaches to a patient.
  def each_clinical_resource
    {
      "Encounter" => encounter("pt-001", id: "enc-x"),
      "Condition" => condition("pt-001", id: "cond-x", recorded: Date.new(2025, 3, 1)),
      "Observation" => lab("pt-001", id: "obs-x"),
      "Procedure" => screening_procedure("pt-001", id: "proc-x")
    }.each { |type, resource| yield type, resource }
  end

  def assert_unresolved(run, type, id, message = nil)
    label = [ type, message ].compact.join(" ")

    assert_unreadable run, label
    assert_includes run.reason, type, label
    assert_includes run.reason, id, label
  end
end
