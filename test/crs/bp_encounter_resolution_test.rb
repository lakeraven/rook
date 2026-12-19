# frozen_string_literal: true

require "test_helper"
require "date"

# rook#251: a blood pressure reading (Observation, LOINC 85354-9) counts toward
# the Controlling High Blood Pressure numerator only when its
# +encounter.reference+ resolves to exactly one of THAT patient's own
# Encounters (+Encounter/<id>+, optionally after a base URL, optionally with one
# +/_history/<vid>+ that must equal the encounter's +meta.versionId+). Anything
# else is unresolved: it never counts, it is reported, and it fails the
# numerator closed when it is dated after the last resolved, non-excluded
# reading. All ids are synthetic.
class BpEncounterResolutionTest < Minitest::Test
  T = Rook::Crs::Terminology
  CHBP = "Controlling High Blood Pressure"
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  NO_KEY = Object.new.freeze

  # -- Dangling reference -----------------------------------------------------

  def test_dangling_reference_does_not_count_and_is_reported
    resources = hypertensive("BP-DANGLE-PT") +
                [ bp("BP-DANGLE-PT", ref("Encounter/BP-DANGLE"), 124, 80, "2025-11-01") ]

    assert_in_denominator resources, "BP-DANGLE-PT"
    refute_in_numerator resources, "BP-DANGLE-PT"
    assert_empty record(resources, "BP-DANGLE-PT").last_day_bps(PERIOD)
    assert_equal 1, record(resources, "BP-DANGLE-PT").unresolved_bp_readings(PERIOD)
    assert_equal 1, report(resources).unresolved_bp_readings
  end

  # -- No reference never matches an encounter with no id ---------------------

  def test_reading_with_no_encounter_never_matches_an_encounter_without_id
    resources = hypertensive("BP-NOREF-PT") + [
      encounter("BP-NOREF-PT", NO_KEY, "2025-11-01"),
      encounter("BP-NOREF-PT", "", "2025-11-01"),
      bp("BP-NOREF-PT", NO_KEY, 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-NOREF-PT"
    assert_empty record(resources, "BP-NOREF-PT").last_day_bps(PERIOD)
    assert_equal 1, record(resources, "BP-NOREF-PT").unresolved_bp_readings(PERIOD)
  end

  def test_nil_encounter_reference_never_matches_an_encounter_with_nil_id
    resources = hypertensive("BP-NILREF-PT") + [
      encounter("BP-NILREF-PT", nil, "2025-11-01"),
      bp("BP-NILREF-PT", { "reference" => nil }, 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-NILREF-PT"
    assert_equal 1, record(resources, "BP-NILREF-PT").unresolved_bp_readings(PERIOD)
  end

  # An id-less ER encounter is not what places (and so excludes) the reading:
  # the reading is unresolved, and counted as such.
  def test_reading_with_no_encounter_is_not_placed_on_an_id_less_er_encounter
    resources = hypertensive("BP-NOREF-ER-PT") + [
      encounter("BP-NOREF-ER-PT", NO_KEY, "2025-11-01", klass: "IMP", clinic: "30"),
      bp("BP-NOREF-ER-PT", NO_KEY, 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-NOREF-ER-PT"
    assert_equal 1, record(resources, "BP-NOREF-ER-PT").unresolved_bp_readings(PERIOD)
    assert_equal 1, report(resources).unresolved_bp_readings
  end

  # -- Versioned references ---------------------------------------------------

  def test_versioned_reference_to_a_present_version_resolves_and_counts
    resources = hypertensive("BP-VER-PT") + [
      encounter("BP-VER-PT", "BP-VER", "2025-11-01", version: "2"),
      bp("BP-VER-PT", ref("Encounter/BP-VER/_history/2"), 124, 80, "2025-11-01")
    ]

    assert_in_numerator resources, "BP-VER-PT"
    assert_equal 0, record(resources, "BP-VER-PT").unresolved_bp_readings(PERIOD)
    assert_equal 0, report(resources).unresolved_bp_readings
  end

  def test_versioned_reference_to_an_absent_version_is_unresolved
    resources = hypertensive("BP-VERGONE-PT") + [
      encounter("BP-VERGONE-PT", "BP-VERGONE", "2025-11-01", version: "2"),
      bp("BP-VERGONE-PT", ref("Encounter/BP-VERGONE/_history/3"), 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-VERGONE-PT"
    assert_equal 1, record(resources, "BP-VERGONE-PT").unresolved_bp_readings(PERIOD)
  end

  def test_versioned_reference_to_an_encounter_without_meta_version_is_unresolved
    resources = hypertensive("BP-NOVID-PT") + [
      encounter("BP-NOVID-PT", "BP-NOVID", "2025-11-01"),
      bp("BP-NOVID-PT", ref("Encounter/BP-NOVID/_history/1"), 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-NOVID-PT"
    assert_equal 1, record(resources, "BP-NOVID-PT").unresolved_bp_readings(PERIOD)
  end

  def test_versioned_reference_to_a_present_er_version_resolves_and_is_excluded
    resources = hypertensive("BP-VERER-PT") + [
      encounter("BP-VERER-PT", "BP-VERER-AMB", "2025-06-01"),
      bp("BP-VERER-PT", ref("Encounter/BP-VERER-AMB"), 152, 96, "2025-06-01"),
      encounter("BP-VERER-PT", "BP-VERER", "2025-11-01", clinic: "30", version: "1"),
      bp("BP-VERER-PT", ref("Encounter/BP-VERER/_history/1"), 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-VERER-PT"
    last = record(resources, "BP-VERER-PT").last_day_bps(PERIOD)
    assert_equal [ Date.new(2025, 6, 1) ], last.map { |r| r[:date] }
    assert_equal 0, record(resources, "BP-VERER-PT").unresolved_bp_readings(PERIOD)
  end

  # -- Reference shapes -------------------------------------------------------

  def test_references_that_are_not_encounter_references_are_unresolved
    shapes = {
      "patient-type" => ref("Patient/BP-SHAPE"),
      "bare-id" => ref("BP-SHAPE"),
      "contained" => ref("#BP-SHAPE"),
      "empty" => ref(""),
      "integer" => { "reference" => 42 },
      "hash" => { "reference" => { "id" => "BP-SHAPE" } },
      "no-reference-key" => { "display" => "synthetic visit" },
      "string-encounter" => "Encounter/BP-SHAPE"
    }

    shapes.each do |label, encounter_value|
      pid = "BP-SHAPE-#{label}"
      resources = hypertensive(pid) + [
        encounter(pid, "BP-SHAPE", "2025-11-01"),
        bp(pid, encounter_value, 124, 80, "2025-11-01")
      ]

      refute report(resources).in_numerator?(pid, CHBP),
             "#{label}: #{encounter_value.inspect} must not place the reading"
      assert_equal 1, record(resources, pid).unresolved_bp_readings(PERIOD),
                   "#{label}: #{encounter_value.inspect} must be counted unresolved"
    end
  end

  def test_absolute_url_reference_resolves
    resources = hypertensive("BP-ABS-PT") + [
      encounter("BP-ABS-PT", "BP-ABS", "2025-11-01"),
      bp("BP-ABS-PT", ref("https://example.test/fhir/Encounter/BP-ABS"), 124, 80, "2025-11-01")
    ]

    assert_in_numerator resources, "BP-ABS-PT"
    assert_equal 0, record(resources, "BP-ABS-PT").unresolved_bp_readings(PERIOD)
  end

  def test_absolute_versioned_url_reference_resolves
    resources = hypertensive("BP-ABSVER-PT") + [
      encounter("BP-ABSVER-PT", "BP-ABSVER", "2025-11-01", version: "4"),
      bp("BP-ABSVER-PT", ref("https://example.test/fhir/Encounter/BP-ABSVER/_history/4"),
         124, 80, "2025-11-01")
    ]

    assert_in_numerator resources, "BP-ABSVER-PT"
    assert_equal 0, record(resources, "BP-ABSVER-PT").unresolved_bp_readings(PERIOD)
  end

  def test_two_encounters_sharing_the_id_are_ambiguous
    resources = hypertensive("BP-TWIN-PT") + [
      encounter("BP-TWIN-PT", "BP-TWIN", "2025-11-01"),
      encounter("BP-TWIN-PT", "BP-TWIN", "2025-11-01"),
      bp("BP-TWIN-PT", ref("Encounter/BP-TWIN"), 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-TWIN-PT"
    assert_equal 1, record(resources, "BP-TWIN-PT").unresolved_bp_readings(PERIOD)
  end

  def test_another_patients_encounter_does_not_place_the_reading
    resources = hypertensive("BP-MINE-PT") + hypertensive("BP-THEIRS-PT") + [
      encounter("BP-THEIRS-PT", "BP-THEIRS", "2025-11-01"),
      bp("BP-THEIRS-PT", ref("Encounter/BP-THEIRS"), 124, 80, "2025-11-01"),
      bp("BP-MINE-PT", ref("Encounter/BP-THEIRS"), 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-MINE-PT"
    assert_in_numerator resources, "BP-THEIRS-PT"
    assert_equal 1, record(resources, "BP-MINE-PT").unresolved_bp_readings(PERIOD)
    assert_equal 0, record(resources, "BP-THEIRS-PT").unresolved_bp_readings(PERIOD)
    assert_equal 1, report(resources).unresolved_bp_readings
  end

  # -- Fail-closed ordering ---------------------------------------------------

  def test_unresolved_reading_after_the_last_resolved_reading_fails_the_numerator
    resources = hypertensive("BP-LATE-PT") + [
      encounter("BP-LATE-PT", "BP-LATE-AMB", "2025-06-01"),
      bp("BP-LATE-PT", ref("Encounter/BP-LATE-AMB"), 124, 80, "2025-06-01"),
      bp("BP-LATE-PT", ref("Encounter/BP-LATE-GONE"), 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "BP-LATE-PT"
    assert_equal [ Date.new(2025, 6, 1) ],
                 record(resources, "BP-LATE-PT").last_day_bps(PERIOD).map { |r| r[:date] }
    assert_equal 1, record(resources, "BP-LATE-PT").unresolved_bp_readings(PERIOD)
  end

  def test_unresolved_reading_before_the_last_resolved_reading_does_not_change_it
    resources = hypertensive("BP-EARLY-PT") + [
      bp("BP-EARLY-PT", ref("Encounter/BP-EARLY-GONE"), 152, 96, "2025-06-01"),
      encounter("BP-EARLY-PT", "BP-EARLY-AMB", "2025-11-01"),
      bp("BP-EARLY-PT", ref("Encounter/BP-EARLY-AMB"), 124, 80, "2025-11-01")
    ]

    assert_in_numerator resources, "BP-EARLY-PT"
    assert_equal 1, record(resources, "BP-EARLY-PT").unresolved_bp_readings(PERIOD)
  end

  def test_unresolved_reading_on_the_same_day_does_not_change_it
    resources = hypertensive("BP-SAME-PT") + [
      encounter("BP-SAME-PT", "BP-SAME-AMB", "2025-11-01"),
      bp("BP-SAME-PT", ref("Encounter/BP-SAME-AMB"), 124, 80, "2025-11-01"),
      bp("BP-SAME-PT", ref("Encounter/BP-SAME-GONE"), 152, 96, "2025-11-01")
    ]

    assert_in_numerator resources, "BP-SAME-PT"
    last = record(resources, "BP-SAME-PT").last_day_bps(PERIOD)
    assert_equal [ [ 124, 80 ] ], last.map { |r| [ r[:systolic], r[:diastolic] ] }
    assert_equal 1, record(resources, "BP-SAME-PT").unresolved_bp_readings(PERIOD)
  end

  def test_unresolved_reading_outside_the_period_is_not_counted
    resources = hypertensive("BP-OUT-PT") + [
      bp("BP-OUT-PT", ref("Encounter/BP-OUT-GONE-1"), 124, 80, "2024-12-31"),
      bp("BP-OUT-PT", ref("Encounter/BP-OUT-GONE-2"), 152, 96, "2026-01-01"),
      encounter("BP-OUT-PT", "BP-OUT-AMB", "2025-06-01"),
      bp("BP-OUT-PT", ref("Encounter/BP-OUT-AMB"), 124, 80, "2025-06-01")
    ]

    assert_in_numerator resources, "BP-OUT-PT"
    assert_equal 0, record(resources, "BP-OUT-PT").unresolved_bp_readings(PERIOD)
    assert_equal 0, report(resources).unresolved_bp_readings
  end

  # -- Report-level count -----------------------------------------------------

  def test_report_counts_only_the_controlling_high_blood_pressure_denominator
    resources = hypertensive("BP-RPT-HTN-PT") + user_population("BP-RPT-NOHTN-PT") + [
      bp("BP-RPT-HTN-PT", ref("Encounter/BP-RPT-GONE-1"), 124, 80, "2025-11-01"),
      bp("BP-RPT-NOHTN-PT", ref("Encounter/BP-RPT-GONE-2"), 124, 80, "2025-11-01")
    ]

    report = report(resources)
    assert report.in_denominator?("BP-RPT-HTN-PT", CHBP)
    refute report.in_denominator?("BP-RPT-NOHTN-PT", CHBP)
    assert_equal 1, record(resources, "BP-RPT-NOHTN-PT").unresolved_bp_readings(PERIOD)
    assert_equal 1, report.unresolved_bp_readings
  end

  def test_report_sums_over_denominator_patients
    resources = hypertensive("BP-SUM-A-PT") + hypertensive("BP-SUM-B-PT") + [
      bp("BP-SUM-A-PT", ref("Encounter/BP-SUM-GONE-1"), 124, 80, "2025-10-01"),
      bp("BP-SUM-A-PT", ref("Encounter/BP-SUM-GONE-2"), 124, 80, "2025-11-01"),
      bp("BP-SUM-B-PT", NO_KEY, 124, 80, "2025-11-01")
    ]

    assert_equal 3, report(resources).unresolved_bp_readings
  end

  def test_fully_resolved_population_reports_zero
    resources = hypertensive("BP-OK-PT") + [
      encounter("BP-OK-PT", "BP-OK-AMB", "2025-11-01"),
      bp("BP-OK-PT", ref("Encounter/BP-OK-AMB"), 124, 80, "2025-11-01")
    ]

    assert_in_numerator resources, "BP-OK-PT"
    assert_equal 0, report(resources).unresolved_bp_readings
  end

  def test_empty_population_reports_zero
    assert_equal 0, report([]).unresolved_bp_readings
  end

  private

  def assert_in_denominator(resources, pid)
    assert report(resources).in_denominator?(pid, CHBP), "expected #{pid} in the #{CHBP} denominator"
  end

  def assert_in_numerator(resources, pid)
    assert_in_denominator(resources, pid)
    assert report(resources).in_numerator?(pid, CHBP), "expected #{pid} in the #{CHBP} numerator"
  end

  def refute_in_numerator(resources, pid)
    assert_in_denominator(resources, pid)
    refute report(resources).in_numerator?(pid, CHBP), "expected #{pid} NOT in the #{CHBP} numerator"
  end

  def report(resources)
    Rook::Crs::NationalGpraReport.new(resources: resources, period: PERIOD)
  end

  def record(resources, pid)
    Rook::Crs::Population.new(resources).record(pid)
  end

  def ref(reference)
    { "reference" => reference }
  end

  # User Population (beneficiary 01, GPRA community, an ambulatory visit in
  # the three years before period end), aged 62 at period end.
  def user_population(pid)
    [
      {
        "resourceType" => "Patient", "id" => pid, "gender" => "female",
        "birthDate" => "1963-06-01",
        "extension" => [
          { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
          { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
        ]
      },
      encounter(pid, "#{pid}-uv", "2024-07-01")
    ]
  end

  # User Population plus a hypertension POV (I10) during the period.
  def hypertensive(pid)
    user_population(pid) + [
      encounter(pid, "#{pid}-htn", "2025-02-01"),
      {
        "resourceType" => "Condition", "id" => "#{pid}-htn-pov",
        "category" => [ { "coding" => [ { "code" => "encounter-diagnosis" } ] } ],
        "code" => { "coding" => [ { "system" => T::ICD10, "code" => "I10" } ] },
        "subject" => { "reference" => "Patient/#{pid}" },
        "encounter" => { "reference" => "Encounter/#{pid}-htn" },
        "recordedDate" => "2025-02-01"
      }
    ]
  end

  # +id+ NO_KEY leaves the id key out entirely.
  def encounter(pid, id, date, klass: "AMB", clinic: "01", version: nil)
    resource = {
      "resourceType" => "Encounter", "status" => "finished",
      "class" => { "system" => ACT_CODE, "code" => klass },
      "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => clinic } ] } ],
      "subject" => { "reference" => "Patient/#{pid}" },
      "period" => { "start" => date }
    }
    resource["id"] = id unless id.equal?(NO_KEY)
    resource["meta"] = { "versionId" => version } if version
    resource
  end

  # +encounter_value+ NO_KEY leaves the encounter key out entirely.
  def bp(pid, encounter_value, systolic, diastolic, date)
    @bp_seq = (@bp_seq || 0) + 1
    resource = {
      "resourceType" => "Observation", "id" => "#{pid}-bp-#{@bp_seq}", "status" => "final",
      "category" => [ { "coding" => [ { "code" => "vital-signs" } ] } ],
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => "85354-9" } ] },
      "subject" => { "reference" => "Patient/#{pid}" },
      "effectiveDateTime" => date,
      "component" => [
        { "code" => { "coding" => [ { "system" => T::LOINC, "code" => "8480-6" } ] },
          "valueQuantity" => { "value" => systolic } },
        { "code" => { "coding" => [ { "system" => T::LOINC, "code" => "8462-4" } ] },
          "valueQuantity" => { "value" => diastolic } }
      ]
    }
    resource["encounter"] = encounter_value unless encounter_value.equal?(NO_KEY)
    resource
  end
end
