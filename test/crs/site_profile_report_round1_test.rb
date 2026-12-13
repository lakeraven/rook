# frozen_string_literal: true

require "json"
require "tmpdir"
require "test_helper"
require "rook/crs/report_renderer"
require "rook/continuity"
require_relative "site_profile_report_support"

# rook#173 slice 2, gate round 1: fail-closed behaviour around held-out
# patients, profile versions and invisible characters.
class CrsSiteProfileReportRound1Test < Minitest::Test
  include SiteProfileReportSupport

  REPORT = Rook::Crs::NationalGpraReport
  RENDERER = Rook::Crs::ReportRenderer

  def setup
    @application = fixture_profile.apply(mixed_population)
  end

  def run_for(resources)
    Rook::Continuity::GpraRunBuilder.build(resources: resources, period: PERIOD, source: "synthetic",
                                           patient_key: :resource_id)
  end

  def render(report)
    RENDERER.new(report, sources: report_sources, parity_table: verifying_parity_table(report))
  end

  # -- F1 -------------------------------------------------------------------

  def test_run_with_held_out_patients_is_unreadable_and_comparison_not_determined
    before = run_for(fixture_profile.apply(mapped_only_population).resources)
    after = run_for(@application.resources)

    refute after.readable? if after.respond_to?(:readable?)
    comparison = Rook::Continuity::Comparison.build(before, after).to_h
    assert_equal "not_determined", comparison["status"]
    comparison["measures"].each { |row| refute_equal "determined", row["status"] }
    assert_match(/2 patients could not be determined/, JSON.generate(comparison))
  end

  def test_parity_harness_refuses_a_held_out_patient
    require_relative "../../features/parity/support/parity_table"
    population = Struct.new(:period, :parity_ids).new(PERIOD, [])
    error = assert_raises(ArgumentError) do
      ParityHarness::ParityTable.send(:rook_by_measure, @application.resources, population, "rpms")
    end
    assert_match(/P-UND/, error.message)
    assert_match(/P-MIX/, error.message)
  end

  # -- F2 -------------------------------------------------------------------

  def test_stripped_extensions_still_read_not_verified_while_rows_are_listed
    application = fixture_profile.apply(mixed_population)
    application.resources.each { |r| r.delete("extension") if r["resourceType"] == "Encounter" }
    report = REPORT.new(site_profile: application, period: PERIOD)
    assert_empty report.undetermined_patients
    refute_empty report.undetermined_encounters
    refute_includes render(report).to_text, RENDERER::MATCHES
    refute_includes render(report).to_html, RENDERER::MATCHES
  end

  def test_unresolvable_subject_undetermined_row_reads_not_verified
    stray = department_encounter("P-V", 1, VISIT_DATES.first, "DEPT-XX")
    stray["subject"] = { "reference" => "Patient/P-V/_history/2" }
    application = fixture_profile.apply([ *mapped_only_population, stray ])
    report = REPORT.new(site_profile: application, period: PERIOD)
    # P-V is not in the set: the row cannot be attributed, so every patient is held out.
    assert_equal %w[P-MAP P-NOA1C], report.undetermined_patients
    assert_equal 1, report.unattributed_undetermined_encounters
    refute_empty report.undetermined_encounters
    refute_includes render(report).to_text, RENDERER::MATCHES
  end

  # -- F3 -------------------------------------------------------------------

  def test_bad_profile_versions_are_refused
    [ nil, "", " 1", "1 ", "1‮", "1​", "1 ", "1 ", "1\n", 1 ].each do |version|
      app = Rook::SiteProfile::Application.allocate
      app.define_singleton_method(:version) { version }
      app.define_singleton_method(:resources) { [] }
      app.define_singleton_method(:undetermined) { [] }
      assert_raises(ArgumentError, "version #{version.inspect}") { REPORT.new(site_profile: app, period: PERIOD) }
    end
  end

  def test_profile_load_rejects_line_and_paragraph_separators
    [ " ", " " ].each do |separator|
      [ "version: \"1#{separator}x\"\nclinic_map:\n  source: s\n  system: https://example.org/s\n  entries: []\n",
        "version: \"1\"\nclinic_map:\n  source: s\n  system: https://example.org/s\n  entries:\n" \
        "    - code: \"A#{separator}B\"\n      ihs_clinic: \"01\"\n      service_category: outpatient\n" ].each do |yaml|
        error = assert_raises(Rook::SiteProfile::InvalidProfileError) { load_yaml(yaml) }
        assert_match(/version|code/, error.message)
      end
    end
  end

  # -- F4 -------------------------------------------------------------------

  def test_invisible_characters_in_a_site_code_do_not_reach_text_or_html
    odd = department_encounter("P-V", 1, VISIT_DATES.first, "A\u202EB\u200BC\u2028D")
    application = fixture_profile.apply([ *mapped_only_population, odd ])
    report = REPORT.new(site_profile: application, period: PERIOD)
    [ render(report).to_text, render(report).to_html ].each do |out|
      refute_match(/[\u202E\u200B\u2028]/, out)
      assert_includes out, "A B C D"
    end
  end

  # -- F5 -------------------------------------------------------------------

  def test_hash_extension_with_the_undetermined_url_is_held_out
    resources = Marshal.load(Marshal.dump(mapped_only_population))
    enc = resources.find { |r| r["resourceType"] == "Encounter" && r["subject"]["reference"] == "Patient/P-MAP" }
    enc["extension"] = { "url" => Rook::SiteProfile::UNDETERMINED_EXTENSION }
    report = REPORT.new(resources: resources, period: PERIOD)
    assert_equal [ "P-MAP" ], report.undetermined_patients
  end

  # -- Counterfactual -------------------------------------------------------

  def test_without_the_extensions_p_mix_is_in_the_poor_control_denominator
    resources = Marshal.load(Marshal.dump(@application.resources))
    resources.each { |r| r.delete("extension") if r["resourceType"] == "Encounter" }
    report = REPORT.new(resources: resources, period: PERIOD)
    assert report.in_denominator?("P-MIX", POOR)
    assert report.on_patient_list?("P-MIX", NO_A1C_LIST)
    held = REPORT.new(site_profile: @application, period: PERIOD)
    refute held.in_denominator?("P-MIX", POOR)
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
