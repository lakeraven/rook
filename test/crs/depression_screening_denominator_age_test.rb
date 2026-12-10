# frozen_string_literal: true

require "test_helper"
require "date"

class DepressionScreeningDenominatorAgeTest < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  PERIOD_2027 = Date.new(2027, 1, 1)..Date.new(2027, 12, 31)
  DEP12 = "Depression Screening 12-17"
  DEP18 = "Depression Screening 18+"

  def test_crs_day_count_not_calendar_age_at_period_start_2027
    period = PERIOD_2027
    dob_calendar_eighteen_crs_seventeen = Date.new(2009, 1, 1)
    dob_crs_eighteen = Date.new(2008, 12, 31)

    assert_equal 6574, (period.first - dob_calendar_eighteen_crs_seventeen).to_i
    assert_equal 6575, (period.first - dob_crs_eighteen).to_i

    visit_date = Date.new(2027, 6, 1)
    report = report_for(
      user_pop_patient("dep-2009-01-01", dob_calendar_eighteen_crs_seventeen, visit_date: visit_date),
      user_pop_patient("dep-2008-12-31", dob_crs_eighteen, visit_date: visit_date),
      period: period
    )

    assert report.in_denominator?("dep-2009-01-01", DEP12)
    refute report.in_denominator?("dep-2009-01-01", DEP18)

    assert report.in_denominator?("dep-2008-12-31", DEP18)
    refute report.in_denominator?("dep-2008-12-31", DEP12)
  end

  def test_boundary_dobs_at_period_start_for_depression_strata
    report = report_for(
      user_pop_patient("dep-2007-01-01", Date.new(2007, 1, 1)),
      user_pop_patient("dep-2007-12-31", Date.new(2007, 12, 31)),
      user_pop_patient("dep-2013-01-01", Date.new(2013, 1, 1)),
      user_pop_patient("dep-2013-01-02", Date.new(2013, 1, 2))
    )

    assert report.in_denominator?("dep-2007-01-01", DEP18)
    refute report.in_denominator?("dep-2007-01-01", DEP12)

    refute report.in_denominator?("dep-2007-12-31", DEP18)
    assert report.in_denominator?("dep-2007-12-31", DEP12)

    assert report.in_denominator?("dep-2013-01-01", DEP12)
    refute report.in_denominator?("dep-2013-01-01", DEP18)

    refute report.in_denominator?("dep-2013-01-02", DEP12)
    refute report.in_denominator?("dep-2013-01-02", DEP18)
  end

  private

  def user_pop_patient(id, dob, sex: "female", visit_date: Date.new(2025, 6, 1))
    [
      {
        "resourceType" => "Patient",
        "id" => id,
        "gender" => sex,
        "birthDate" => dob.iso8601,
        "extension" => [
          { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
          { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => true }
        ]
      },
      {
        "resourceType" => "Encounter",
        "id" => "enc-#{id}",
        "status" => "finished",
        "class" => {
          "system" => "http://terminology.hl7.org/CodeSystem/v3-ActCode",
          "code" => "AMB"
        },
        "type" => [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => "28" } ] } ],
        "subject" => { "reference" => "Patient/#{id}" },
        "period" => { "start" => visit_date.iso8601 }
      }
    ]
  end

  def report_for(*resource_groups, period: PERIOD)
    resources = resource_groups.flatten
    Rook::Crs::NationalGpraReport.new(resources: resources, period: period)
  end
end
