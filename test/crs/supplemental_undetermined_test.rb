# frozen_string_literal: true

require "test_helper"
require "rook/crs/national_gpra_report"
require_relative "site_profile_report_support"

# rook#157: a Patient the supplemental join could not determine is held out
# of every measure, the same way an undetermined Encounter holds it out.
# Synthetic patients only.
class SupplementalUndeterminedTest < Minitest::Test
  include SiteProfileReportSupport

  # Rook::Ingest::SupplementalJoin::UNDETERMINED_EXTENSION, spelled out so
  # this test fails on the hold-out rule rather than on a missing constant.
  UNDETERMINED_EXTENSION = "https://terminology.lakeraven.com/StructureDefinition/supplemental-undetermined"
  MARKER = { "url" => UNDETERMINED_EXTENSION, "valueString" => "no supplemental registration row" }.freeze

  def test_extension_constant_matches
    assert_equal UNDETERMINED_EXTENSION, Rook::Ingest::SupplementalJoin::UNDETERMINED_EXTENSION
  end

  def test_control_patient_without_the_extension_is_counted
    report = report_for(marked: [])
    assert_includes report.memberships.dig(POOR, :denominator), "P1"
    assert_includes report.memberships.dig(GOOD, :denominator), "P1"
    assert_includes report.memberships.dig(DEP18, :denominator), "P1"
    assert_empty report.undetermined_patients
    refute report.patient_records.find { |record| record.id == "P1" }.undetermined?
  end

  def test_patient_with_the_extension_is_undetermined
    report = report_for(marked: [ "P1" ])
    assert report.patient_records.find { |record| record.id == "P1" }.undetermined?
  end

  def test_patient_with_the_extension_is_in_undetermined_patients
    assert_equal [ "P1" ], report_for(marked: [ "P1" ]).undetermined_patients
  end

  def test_patient_with_the_extension_is_in_no_membership
    report = report_for(marked: [ "P1" ])
    report.memberships.each do |label, populations|
      refute_includes populations[:denominator], "P1", "#{label} denominator"
      refute_includes populations[:numerator], "P1", "#{label} numerator"
    end
    CANONICAL_LABELS.each do |label|
      refute report.in_denominator?("P1", label), "#{label} denominator"
      refute report.in_numerator?("P1", label), "#{label} numerator"
    end
  end

  def test_unmarked_patient_beside_a_marked_one_is_unchanged
    report = report_for(marked: [ "P1" ])
    assert_equal [ "P1" ], report.undetermined_patients
    assert_includes report.memberships.dig(POOR, :denominator), "P2"
    refute_includes report.memberships.dig(POOR, :denominator), "P1"
  end

  def test_held_out_patient_stays_in_patient_records
    ids = report_for(marked: [ "P1" ]).patient_records.map(&:id)
    assert_equal %w[P1 P2], ids
  end

  def test_held_out_patient_is_not_on_a_patient_list
    report = report_for(marked: [ "P1" ], a1c: nil)
    refute report.on_patient_list?("P1", NO_A1C_LIST)
    assert report.on_patient_list?("P2", NO_A1C_LIST)
  end

  def test_extension_as_a_lone_hash_still_holds_out
    resources = population
    p1 = resources.find { |resource| resource["resourceType"] == "Patient" && resource["id"] == "P1" }
    p1["extension"] = MARKER.dup
    report = Rook::Crs::NationalGpraReport.new(period: PERIOD, resources: resources)
    assert_includes report.undetermined_patients, "P1"
  end

  def test_other_patient_extension_url_does_not_hold_out
    resources = population
    p1 = resources.find { |resource| resource["resourceType"] == "Patient" && resource["id"] == "P1" }
    p1["extension"] += [ { "url" => "https://example.org/synthetic-other", "valueString" => "x" } ]
    report = Rook::Crs::NationalGpraReport.new(period: PERIOD, resources: resources)
    assert_empty report.undetermined_patients
    assert_includes report.memberships.dig(POOR, :denominator), "P1"
  end

  private

  # Two qualifying GPRA diabetic patients, P1 and P2, mapped through the
  # synthetic site profile so their visits carry clinic and class.
  def population(a1c: 7.2)
    raw = [
      *gpra_diabetic("P1", departments: MAPPED, a1c: a1c),
      *gpra_diabetic("P2", departments: MAPPED, a1c: a1c)
    ]
    fixture_profile.apply(raw).resources
  end

  def report_for(marked:, a1c: 7.2)
    resources = population(a1c: a1c).map do |resource|
      next resource unless resource["resourceType"] == "Patient" && marked.include?(resource["id"])

      resource.merge("extension" => resource["extension"] + [ MARKER.dup ])
    end
    Rook::Crs::NationalGpraReport.new(period: PERIOD, resources: resources)
  end
end
