# frozen_string_literal: true

require "test_helper"
require "rook/crs/report_renderer"
require_relative "site_profile_report_support"

# rook#173 slice 2, gate round 3: reference resolution is the last non-empty
# segment (after one trailing /_history/<vid>), blank-id Patients, the
# renderer with unattributed encounters only, versions of combining marks.
class CrsSiteProfileReportRound3Test < Minitest::Test
  include SiteProfileReportSupport

  REPORT = Rook::Crs::NationalGpraReport
  RENDERER = Rook::Crs::ReportRenderer
  MARKER = Rook::SiteProfile::UNDETERMINED_EXTENSION

  def render(report)
    RENDERER.new(report, sources: report_sources, parity_table: verifying_parity_table(report))
  end

  def marked_encounter(reference)
    {
      "resourceType" => "Encounter", "id" => "enc-marked", "status" => "finished",
      "subject" => { "reference" => reference },
      "period" => { "start" => VISIT_DATES.first.iso8601 },
      "extension" => [ { "url" => MARKER } ]
    }
  end

  # -- H1 -------------------------------------------------------------------

  def test_reference_ids
    { "Patient/P-1/" => "P-1", "/Patient/P-1" => "P-1", "P-1" => "P-1", "patient/P-1" => "P-1",
      "fhir/Patient/P-1" => "P-1", "Patient/P-1/_history/2" => "P-1", "Patient/P-1/_history/2/" => "P-1",
      "" => nil, "/" => nil, 7 => nil, nil => nil }.each do |reference, expected|
      assert_equal expected, Rook::Crs::Population.reference_id(reference), reference.inspect
    end
  end

  def test_loose_subject_shapes_still_attribute_an_a1c_observation
    [ "Patient/P-MAP/", "/Patient/P-MAP", "P-MAP", "patient/P-MAP", "fhir/Patient/P-MAP" ].each do |reference|
      resources = mapped_only_population.map do |r|
        next r unless r["id"] == "a1c-P-MAP"

        r.merge("subject" => { "reference" => reference })
      end
      report = REPORT.new(resources: resources, period: PERIOD)
      refute_includes report.patient_list(NO_A1C_LIST), "P-MAP", reference
    end
  end

  # -- H2 -------------------------------------------------------------------

  def test_blank_id_patient_does_not_swallow_unattributed_encounters
    [ "", nil ].each do |blank|
      resources = [ *mapped_only_population, marked_encounter("Patient/P-GONE"),
                    { "resourceType" => "Patient", "id" => blank } ]
      report = REPORT.new(resources: resources, period: PERIOD)
      assert_equal 1, report.unattributed_undetermined_encounters, blank.inspect
      assert_equal %w[P-MAP P-NOA1C], report.undetermined_patients
      report.memberships.each_value do |sets|
        refute_includes sets[:denominator], "P-NOA1C"
        assert_empty sets[:denominator]
      end
      assert_equal %w[P-MAP P-NOA1C], report.patient_records.map(&:id)
    end
  end

  def test_unresolvable_reference_never_attaches_to_a_blank_id_patient
    resources = [ *mapped_only_population, marked_encounter(""), { "resourceType" => "Patient", "id" => "" } ]
    report = REPORT.new(resources: resources, period: PERIOD)
    assert_equal 1, report.unattributed_undetermined_encounters
  end

  # -- H3 -------------------------------------------------------------------

  def test_renderer_reads_unattributed_encounters_with_no_patient_held_out
    report = REPORT.new(resources: [ marked_encounter("Patient/P-GONE") ], period: PERIOD)
    assert_empty report.patient_records
    renderer = render(report)
    text = renderer.to_text
    assert_includes text, "Could not determine"
    assert_includes text, "Encounters not attributable to a patient: 1"
    refute_includes text, RENDERER::MATCHES
    assert_includes renderer.to_html, "Could not determine"
  end

  # -- H4 -------------------------------------------------------------------

  def test_versioned_encounter_reference_still_excludes_an_er_blood_pressure
    [ "Encounter/E-ER", "Encounter/E-ER/_history/2" ].each do |reference|
      record = er_bp_record(reference, version: "2")
      assert_empty record.last_day_bps(PERIOD), reference
      assert_equal 0, record.unresolved_bp_readings(PERIOD), reference
    end
  end

  # rook#251: a versioned reference to an encounter with no meta.versionId is
  # unplaced. It is reported as unresolved and still never counts.
  def test_versioned_reference_to_an_unversioned_er_encounter_is_unresolved
    record = er_bp_record("Encounter/E-ER/_history/2", version: nil)
    assert_empty record.last_day_bps(PERIOD)
    assert_equal 1, record.unresolved_bp_readings(PERIOD)
  end

  def er_bp_record(reference, version:)
    encounter = { "resourceType" => "Encounter", "id" => "E-ER", "status" => "finished",
                  "class" => { "code" => Rook::Crs::PatientRecord::BP_EXCLUDED_CLASSES.first },
                  "period" => { "start" => "2025-06-01" } }
    encounter["meta"] = { "versionId" => version } if version
    record = Rook::Crs::PatientRecord.new(patient_resource("P-BP"))
    record.add_encounter(encounter)
    record.add_observation(bp_observation(reference))
    record
  end

  def bp_observation(reference)
    loinc = Rook::Crs::Terminology::LOINC
    {
      "resourceType" => "Observation", "id" => "P-BP-bp", "status" => "final",
      "code" => { "coding" => [ { "system" => loinc, "code" => "85354-9" } ] },
      "subject" => { "reference" => "Patient/P-BP" },
      "effectiveDateTime" => "2025-06-01",
      "encounter" => { "reference" => reference },
      "component" => [
        { "code" => { "coding" => [ { "system" => loinc, "code" => "8480-6" } ] },
          "valueQuantity" => { "value" => 124 } },
        { "code" => { "coding" => [ { "system" => loinc, "code" => "8462-4" } ] },
          "valueQuantity" => { "value" => 80 } }
      ]
    }
  end

  # -- H5 -------------------------------------------------------------------

  def test_version_made_only_of_combining_marks_is_refused
    [ "́", "́̂", " ́" ].each do |version|
      app = Rook::SiteProfile::Application.allocate
      app.define_singleton_method(:version) { version }
      app.define_singleton_method(:resources) { [] }
      app.define_singleton_method(:undetermined) { [] }
      assert_raises(ArgumentError, version.inspect) { REPORT.new(site_profile: app, period: PERIOD) }
    end
  end

  def test_version_with_a_base_character_and_a_mark_is_accepted
    app = Rook::SiteProfile::Application.allocate
    app.define_singleton_method(:version) { "é" }
    app.define_singleton_method(:resources) { [] }
    app.define_singleton_method(:undetermined) { [] }
    assert_equal "é", REPORT.new(site_profile: app, period: PERIOD).site_profile_version
  end
end
