# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "rook/crs/report_renderer"
require_relative "site_profile_report_support"

# rook#173 slice 2, gate round 2: patient references, unattributed
# undetermined Encounters, invisible versions, lone Hash extensions.
class CrsSiteProfileReportRound2Test < Minitest::Test
  include SiteProfileReportSupport

  REPORT = Rook::Crs::NationalGpraReport
  RENDERER = Rook::Crs::ReportRenderer
  MARKER = Rook::SiteProfile::UNDETERMINED_EXTENSION

  def versioned_application(reference)
    resources = fixture_profile.apply(mixed_population).resources
    resources.each do |r|
      next unless r["resourceType"] == "Encounter" && r["subject"]["reference"] == "Patient/P-MIX"
      next if r.dig("serviceType", "coding", 0, "code") == "DEPT-FM"

      r["subject"] = { "reference" => reference }
    end
    resources
  end

  def render(report)
    RENDERER.new(report, sources: report_sources, parity_table: verifying_parity_table(report))
  end

  def fake_application(version)
    app = Rook::SiteProfile::Application.allocate
    app.define_singleton_method(:version) { version }
    app.define_singleton_method(:resources) { [] }
    app.define_singleton_method(:undetermined) { [] }
    app
  end

  # -- G1 -------------------------------------------------------------------

  def test_versioned_reference_keeps_the_encounter_on_its_patient
    [ "Patient/P-MIX/_history/1", "https://fhir.example.org/base/Patient/P-MIX/_history/7",
      "https://fhir.example.org/Patient/P-MIX" ].each do |reference|
      report = REPORT.new(resources: versioned_application(reference), period: PERIOD)
      assert_equal UNDETERMINED_IDS, report.undetermined_patients, reference
      assert_equal 0, report.unattributed_undetermined_encounters, reference
      refute report.in_denominator?("P-MIX", POOR), reference
    end
  end

  def test_other_reference_shapes_resolve_to_no_patient
    # Round 3 returned to the last-segment rule: a bare id and other-type
    # prefixes resolve, so only references with no usable segment remain here.
    [ "Patient/P-GONE", "Patient/", "/", "", 7, nil ].each do |reference|
      report = REPORT.new(resources: versioned_application(reference), period: PERIOD)
      assert_equal 3, report.unattributed_undetermined_encounters, reference.inspect
    end
  end

  def test_unattributed_undetermined_encounter_holds_every_patient_out
    report = REPORT.new(resources: versioned_application("Patient/P-GONE"), period: PERIOD)
    every_id = %w[P-MAP P-UND P-NOA1C P-MIX P-CAN P-EIE]
    assert_equal every_id, report.undetermined_patients
    report.memberships.each_value do |sets|
      assert_empty sets[:denominator]
      assert_empty sets[:numerator]
    end
    assert_empty report.patient_list("diabetic patients without a documented A1c")
    assert_equal every_id, report.patient_records.map(&:id)
    report.results.each { |result| assert_equal 0, result.denominator }
  end

  def test_cancelled_unattributed_encounter_is_not_counted
    resources = mapped_only_population
    resources << department_encounter("P-GONE", 1, VISIT_DATES.first, "DEPT-XX", status: "cancelled")
    application = fixture_profile.apply(resources)
    report = REPORT.new(site_profile: application, period: PERIOD)
    assert_equal 0, report.unattributed_undetermined_encounters
    assert_empty report.undetermined_patients
  end

  def test_renderer_reads_not_verified_and_names_the_unattributed_count
    stray = department_encounter("P-V", 1, VISIT_DATES.first, "DEPT-XX")
    application = fixture_profile.apply([ *mapped_only_population, stray ])
    report = REPORT.new(site_profile: application, period: PERIOD)
    text = render(report).to_text
    assert_includes text, "Encounters not attributable to a patient: 1"
    assert_includes render(report).to_html, "Encounters not attributable to a patient: 1"
    refute_includes text, RENDERER::MATCHES
  end

  def test_renderer_omits_the_unattributed_line_when_zero
    report = REPORT.new(site_profile: fixture_profile.apply(mixed_population), period: PERIOD)
    refute_includes render(report).to_text, "not attributable"
  end

  # -- G2 -------------------------------------------------------------------

  def test_invisible_versions_are_refused_by_the_report
    [ "\u0001", "1\u0001", "ㅤ", "ᅟ", "ᅠ", "ﾠ", "⠀", "͏", "️",
      "1ㅤ", "A͏B", "\u007F" ].each do |version|
      assert_raises(ArgumentError, version.inspect) { REPORT.new(site_profile: fake_application(version), period: PERIOD) }
    end
  end

  def test_interior_newline_version_is_still_accepted
    report = REPORT.new(site_profile: fake_application("v1\nx"), period: PERIOD)
    assert_equal "v1\nx", report.site_profile_version
  end

  def test_profile_load_rejects_default_ignorable_and_filler_characters
    [ "ㅤ", "ᅟ", "ᅠ", "ﾠ", "⠀", "͏", "️" ].each do |char|
      version = "version: \"1#{char}x\"\nclinic_map:\n  source: s\n  system: https://example.org/s\n  entries: []\n"
      error = assert_raises(Rook::SiteProfile::InvalidProfileError, char.inspect) { load_yaml(version) }
      assert_match(/version/, error.message)
      code = "version: \"1\"\nclinic_map:\n  source: s\n  system: https://example.org/s\n  entries:\n" \
             "    - code: \"A#{char}B\"\n      ihs_clinic: \"01\"\n      service_category: outpatient\n"
      error = assert_raises(Rook::SiteProfile::InvalidProfileError, char.inspect) { load_yaml(code) }
      assert_match(/code/, error.message)
    end
  end

  # -- G3 -------------------------------------------------------------------

  def test_lone_hash_marker_is_replaced_when_the_profile_maps_the_encounter
    encounter = department_encounter("P-MAP", 1, VISIT_DATES.first, "DEPT-FM")
    encounter["extension"] = { "url" => MARKER, "valueString" => "stale" }
    out = fixture_profile.apply([ patient_resource("P-MAP"), encounter ]).resources.last
    refute out.key?("extension")
  end

  def test_lone_hash_marker_is_replaced_when_the_profile_cannot_map_the_encounter
    encounter = department_encounter("P-MAP", 1, VISIT_DATES.first, "DEPT-XX")
    encounter["extension"] = { "url" => MARKER, "valueString" => "stale" }
    out = fixture_profile.apply([ patient_resource("P-MAP"), encounter ]).resources.last
    assert_equal [ MARKER ], out["extension"].map { |e| e["url"] }
    assert_equal "unmapped", out["extension"].first["valueString"]
  end

  def test_other_lone_hash_extension_is_kept
    encounter = department_encounter("P-MAP", 1, VISIT_DATES.first, "DEPT-FM")
    other = { "url" => "https://example.org/other", "valueString" => "keep" }
    encounter["extension"] = other
    out = fixture_profile.apply([ patient_resource("P-MAP"), encounter ]).resources.last
    assert_equal other, out["extension"]
  end

  private

  def load_yaml(yaml)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "p.yml")
      File.write(path, yaml)
      Rook::SiteProfile.load(path)
    end
  end
end
