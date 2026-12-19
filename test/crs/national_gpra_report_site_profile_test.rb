# frozen_string_literal: true

require "test_helper"
require_relative "site_profile_report_support"

# rook#173 slice 2: a report built with a site profile records the profile
# version and holds every patient with an undetermined Encounter out of every
# measure — neither in nor out.
class NationalGpraReportSiteProfileTest < Minitest::Test
  include SiteProfileReportSupport

  REPORT = Rook::Crs::NationalGpraReport

  def setup
    @application = fixture_profile.apply(mixed_population)
  end

  # -- Construction ---------------------------------------------------------

  def test_site_profile_keyword_evaluates_the_application_resources
    report = profile_report

    assert report.in_denominator?("P-MAP", POOR)
    assert report.in_numerator?("P-MAP", GOOD)
    assert_equal PERIOD.first, report.period.start_date
    assert_equal PERIOD.last, report.period.end_date
  end

  def test_resources_and_site_profile_together_raise_argument_error
    profile_report # the keyword must exist, or the raise below proves nothing

    assert_raises(ArgumentError) do
      REPORT.new(resources: @application.resources, site_profile: @application, period: PERIOD)
    end
  end

  def test_neither_resources_nor_site_profile_raises_argument_error
    profile_report

    assert_raises(ArgumentError) { REPORT.new(period: PERIOD) }
    assert_raises(ArgumentError) { REPORT.new(site_profile: nil, period: PERIOD) }
  end

  def test_site_profile_that_is_not_an_application_raises_argument_error
    profile_report

    [ fixture_profile, @application.resources, { "version" => "1" }, "1" ].each do |not_an_application|
      assert_raises(ArgumentError, "accepted #{not_an_application.class} as site_profile:") do
        REPORT.new(site_profile: not_an_application, period: PERIOD)
      end
    end
  end

  def test_resources_keyword_still_builds_a_report_with_no_profile_facts
    applied = fixture_profile.apply(mapped_only_population).resources
    report = REPORT.new(resources: applied, period: PERIOD)

    assert_equal %w[P-MAP P-NOA1C], report.memberships.fetch(POOR).fetch(:denominator)
    assert_nil report.site_profile_version
    assert_equal [], report.undetermined_encounters
    assert_equal [], report.undetermined_patients
  end

  # -- Version and undetermined rows ---------------------------------------

  def test_site_profile_version_is_the_application_version
    assert_equal "1", profile_report.site_profile_version
  end

  def test_undetermined_encounters_are_the_application_rows
    assert_equal mixed_population_undetermined, @application.undetermined, "fixture drifted"
    assert_equal mixed_population_undetermined, profile_report.undetermined_encounters
  end

  def test_undetermined_encounters_is_empty_when_every_encounter_is_mapped
    report = REPORT.new(site_profile: fixture_profile.apply(mapped_only_population), period: PERIOD)

    assert_equal [], report.undetermined_encounters
    assert_equal [], report.undetermined_patients
    assert_equal "1", report.site_profile_version
  end

  # -- Undetermined patients ------------------------------------------------

  def test_undetermined_patients_are_string_ids_in_resource_order
    assert_equal UNDETERMINED_IDS, profile_report.undetermined_patients
    assert(profile_report.undetermined_patients.all?(String))
  end

  def test_cancelled_and_entered_in_error_undetermined_encounters_do_not_hold_a_patient_out
    report = profile_report

    refute_includes report.undetermined_patients, "P-CAN"
    refute_includes report.undetermined_patients, "P-EIE"
    assert report.in_denominator?("P-CAN", POOR)
    assert report.in_numerator?("P-CAN", POOR)
    assert report.in_denominator?("P-EIE", GOOD)
    assert report.in_numerator?("P-EIE", GOOD)
  end

  def test_undetermined_patients_is_read_from_resources_already_passed_through_a_profile
    assert_equal UNDETERMINED_IDS, applied_resources_report.undetermined_patients
  end

  # -- Neither in nor out ---------------------------------------------------

  def test_patient_whose_only_visits_are_undetermined_is_in_no_population
    assert_held_out(profile_report, "P-UND")
  end

  def test_patient_with_mapped_qualifying_visits_and_an_undetermined_visit_is_in_no_population
    assert_held_out(profile_report, "P-MIX")
  end

  def test_held_out_patients_are_in_no_population_of_a_report_built_from_applied_resources
    report = applied_resources_report

    assert_held_out(report, "P-UND")
    assert_held_out(report, "P-MIX")
  end

  def test_memberships_hold_only_the_determined_patients
    assert_equal mixed_population_memberships, profile_report.memberships
    assert_equal mixed_population_memberships, applied_resources_report.memberships
  end

  def test_results_do_not_count_held_out_patients
    expected = {
      POOR => [ 1, 4 ], GOOD => [ 2, 4 ], "Controlling High Blood Pressure" => [ 0, 0 ],
      "Depression Screening 12-17" => [ 0, 0 ], DEP18 => [ 0, 4 ]
    }

    [ profile_report, applied_resources_report ].each do |report|
      counts = report.results.to_h { |result| [ report.parity_label(result), [ result.numerator, result.denominator ] ] }
      assert_equal expected, counts
    end
  end

  def test_no_a1c_patient_list_keeps_the_mapped_patient_and_drops_the_held_out_one
    [ profile_report, applied_resources_report ].each do |report|
      assert_equal %w[P-NOA1C], report.patient_list(NO_A1C_LIST).map(&:id)
      assert report.on_patient_list?("P-NOA1C", NO_A1C_LIST)
      refute report.on_patient_list?("P-MIX", NO_A1C_LIST)
      refute report.on_patient_list?("P-UND", NO_A1C_LIST)
    end
  end

  # Continuity reads per-patient facts through patient_records, so a held-out
  # patient stays there: held out of the measures, not out of the record set.
  def test_patient_records_keep_held_out_patients
    [ profile_report, applied_resources_report ].each do |report|
      assert_equal UNDETERMINED_IDS, report.undetermined_patients
      assert_equal %w[P-MAP P-UND P-NOA1C P-MIX P-CAN P-EIE], report.patient_records.map(&:id)
    end
  end

  # The same mapped patients, evaluated with nobody undetermined beside them.
  def test_mapped_patients_are_evaluated_exactly_as_without_undetermined_neighbours
    alone = REPORT.new(resources: fixture_profile.apply(mapped_only_population).resources, period: PERIOD)
    report = profile_report

    %w[P-MAP P-NOA1C].each do |id|
      ALL_LABELS.each do |label|
        assert_equal alone.in_denominator?(id, label), report.in_denominator?(id, label), "#{id} #{label} denominator"
        assert_equal alone.in_numerator?(id, label), report.in_numerator?(id, label), "#{id} #{label} numerator"
      end
    end
    assert alone.in_denominator?("P-MAP", POOR), "control: a mapped patient is in the denominator"
  end

  private

  def profile_report
    @profile_report ||= REPORT.new(site_profile: @application, period: PERIOD)
  end

  # Built the old way from resources a profile already marked.
  def applied_resources_report
    @applied_resources_report ||= REPORT.new(resources: @application.resources, period: PERIOD)
  end

  def assert_held_out(report, id)
    assert_includes report.undetermined_patients, id
    ALL_LABELS.each do |label|
      refute report.in_denominator?(id, label), "#{id} is in the #{label} denominator"
      refute report.in_numerator?(id, label), "#{id} is in the #{label} numerator"
    end
    report.memberships.each do |label, members|
      refute_includes members.fetch(:denominator), id, "#{id} in #{label} denominator membership"
      refute_includes members.fetch(:numerator), id, "#{id} in #{label} numerator membership"
    end
    refute report.on_patient_list?(id, NO_A1C_LIST), "#{id} is on the no-A1c list"
    refute_includes report.patient_list(NO_A1C_LIST).map(&:id), id
    # Not vacuous: the report still evaluated the mapped patients.
    assert report.in_denominator?("P-MAP", POOR), "control: P-MAP should stay in the denominator"
  end
end
