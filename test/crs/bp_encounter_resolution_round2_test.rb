# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/crs/report_renderer"

# rook#251, fix round 2: non-Hash meta, strict reference prefix, gap reason
# for unplaced readings, excluded-encounter readings with unparseable dates,
# and the renderer line. All ids are synthetic.
class BpEncounterResolutionRound2Test < Minitest::Test
  T = Rook::Crs::Terminology
  CHBP = "Controlling High Blood Pressure"
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  NO_KEY = Object.new.freeze
  UNPLACED = "Most recent blood pressure is not placed on a known visit"

  def test_string_meta_with_versioned_reference_is_unresolved_and_does_not_raise
    resources = hypertensive("R2-STR-PT") + [
      encounter("R2-STR-PT", "R2-E1", "2025-11-01").merge("meta" => "Encounter/R2-E1/_history/1"),
      bp("R2-STR-PT", ref("Encounter/R2-E1/_history/1"), 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "R2-STR-PT"
    assert_equal 1, record(resources, "R2-STR-PT").unresolved_bp_readings(PERIOD)
    assert_equal 1, report(resources).unresolved_bp_readings
  end

  def test_array_meta_with_versioned_reference_is_unresolved_and_does_not_raise
    resources = hypertensive("R2-ARR-PT") + [
      encounter("R2-ARR-PT", "R2-E1", "2025-11-01").merge("meta" => [ { "versionId" => "1" } ]),
      bp("R2-ARR-PT", ref("Encounter/R2-E1/_history/1"), 124, 80, "2025-11-01")
    ]

    refute_in_numerator resources, "R2-ARR-PT"
    assert_equal 1, record(resources, "R2-ARR-PT").unresolved_bp_readings(PERIOD)
    assert_equal 1, report(resources).unresolved_bp_readings
  end

  def test_unversioned_reference_resolves_whatever_the_meta_is
    resources = hypertensive("R2-META-PT") + [
      encounter("R2-META-PT", "R2-E1", "2025-11-01").merge("meta" => "junk"),
      bp("R2-META-PT", ref("Encounter/R2-E1"), 124, 80, "2025-11-01")
    ]

    assert_in_numerator resources, "R2-META-PT"
  end

  def test_reference_with_a_non_base_url_prefix_is_unresolved
    [ "Patient/R2-P9/Encounter/R2-E1", "foo/Encounter/R2-E1", "/Encounter/R2-E1",
      "ftp://example.test/fhir/Encounter/R2-E1" ].each do |reference|
      pid = "R2-PFX-PT"
      resources = hypertensive(pid) + [
        encounter(pid, "R2-E1", "2025-11-01"),
        bp(pid, ref(reference), 124, 80, "2025-11-01")
      ]

      refute_in_numerator resources, pid
      assert_equal 1, record(resources, pid).unresolved_bp_readings(PERIOD), reference
    end
  end

  def test_absolute_url_prefix_still_resolves
    %w[https://example.test/fhir/Encounter/R2-E1 http://example.test/Encounter/R2-E1].each do |reference|
      pid = "R2-URL-PT"
      resources = hypertensive(pid) + [
        encounter(pid, "R2-E1", "2025-11-01"),
        bp(pid, ref(reference), 124, 80, "2025-11-01")
      ]

      assert_in_numerator resources, pid
      assert_equal 0, record(resources, pid).unresolved_bp_readings(PERIOD), reference
    end
  end

  def test_gap_reason_names_an_unplaced_latest_reading
    pid = "R2-GAP-PT"
    resources = hypertensive(pid) + [
      encounter(pid, "R2-E1", "2025-06-01"),
      bp(pid, ref("Encounter/R2-E1"), 124, 80, "2025-06-01"),
      bp(pid, ref("Encounter/R2-GONE"), 150, 95, "2025-10-01")
    ]

    assert_equal UNPLACED, gap_reason(resources, pid)
  end

  def test_gap_reason_names_an_unplaced_only_reading
    pid = "R2-GAP2-PT"
    resources = hypertensive(pid) + [ bp(pid, ref("Encounter/R2-GONE"), 124, 80, "2025-10-01") ]

    assert_equal UNPLACED, gap_reason(resources, pid)
  end

  def test_gap_reason_is_unchanged_when_no_reading_is_unplaced
    pid = "R2-GAP3-PT"
    resources = hypertensive(pid) + [
      encounter(pid, "R2-E1", "2025-06-01"),
      bp(pid, ref("Encounter/R2-E1"), 150, 95, "2025-06-01"),
      bp(pid, ref("Encounter/R2-GONE"), 124, 80, "2025-03-01")
    ]
    assert_equal "Most recent blood pressure not controlled (below 140/90)", gap_reason(resources, pid)

    none = hypertensive("R2-GAP4-PT")
    assert_equal "No blood pressure recorded in the measurement period", gap_reason(none, "R2-GAP4-PT")
  end

  def test_excluded_encounter_reading_with_an_unparseable_date_is_dropped_before_parsing
    pid = "R2-ER-PT"
    resources = hypertensive(pid) + [
      encounter(pid, "R2-ER", "2025-11-01", klass: "EMER", clinic: "30"),
      encounter(pid, "R2-E1", "2025-06-01"),
      bp(pid, ref("Encounter/R2-E1"), 124, 80, "2025-06-01"),
      bp(pid, ref("Encounter/R2-ER"), 180, 100, "not-a-date")
    ]

    assert_in_numerator resources, pid
    assert_equal 0, record(resources, pid).unresolved_bp_readings(PERIOD)
  end

  def test_unresolved_reading_with_an_unparseable_date_still_raises
    pid = "R2-BAD-PT"
    resources = hypertensive(pid) + [ bp(pid, ref("Encounter/R2-GONE"), 124, 80, "not-a-date") ]

    assert_raises(StandardError) { record(resources, pid).last_day_bps(PERIOD) }
  end

  def test_renderer_shows_the_unplaced_count_only_when_positive
    pid = "R2-REND-PT"
    resources = hypertensive(pid) + [ bp(pid, ref("Encounter/R2-GONE"), 124, 80, "2025-10-01") ]
    line = "Blood pressure readings not placed on a known visit: 1"

    renderer = renderer_for(resources)
    assert_includes renderer.to_text, line
    assert_includes renderer.to_html, "<p>#{line}</p>"

    clean = renderer_for(hypertensive("R2-REND2-PT"))
    refute_includes clean.to_text, "not placed on a known visit"
    refute_includes clean.to_html, "not placed on a known visit"
  end

  private

  Source = Struct.new(:id, :platform)

  def renderer_for(resources)
    rep = report(resources)
    Rook::Crs::ReportRenderer.new(rep, sources: [ Source.new("synthetic-site", "rpms") ], parity_table: nil)
  end

  def gap_reason(resources, pid)
    measure = Rook::Crs::Measures::ControllingHighBloodPressure.new
    measure.gap_reason(Rook::Crs::Population.new(resources).record(pid), PERIOD)
  end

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
