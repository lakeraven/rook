# frozen_string_literal: true

require "test_helper"

class CrsAgeTest < Minitest::Test
  def record_for(dob, id: "rpms-age-test")
    patient = {
      "resourceType" => "Patient",
      "id" => id,
      "birthDate" => dob.iso8601
    }
    Rook::Crs::Population.new([ patient ]).record(id)
  end

  def test_crs_age_on_period_start_examples_from_bgp0d25
    on = Date.new(2025, 1, 1)

    assert_equal 18, record_for(Date.new(2007, 1, 1)).crs_age_on(on)
    assert_equal 17, record_for(Date.new(2007, 1, 2)).crs_age_on(on)
    assert_equal 17, record_for(Date.new(2007, 12, 31)).crs_age_on(on)
    assert_equal 12, record_for(Date.new(2013, 1, 1)).crs_age_on(on)
    assert_equal 11, record_for(Date.new(2013, 1, 2)).crs_age_on(on)
  end

  def test_crs_age_on_can_differ_from_calendar_age_on_leap_year_spans
    record = record_for(Date.new(2008, 3, 1))

    assert_equal 17, record.crs_age_on(Date.new(2026, 3, 1))
    assert_equal 18, record.age_on(Date.new(2026, 3, 1))

    assert_equal 18, record.crs_age_on(Date.new(2026, 3, 2))
    assert_equal 18, record.age_on(Date.new(2026, 3, 2))
  end
end
