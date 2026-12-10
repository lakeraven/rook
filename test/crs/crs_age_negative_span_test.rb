# frozen_string_literal: true

require "test_helper"

class CrsAgeNegativeSpanTest < Minitest::Test
  def record_for(dob, id: "rpms-age-negative-span")
    patient = {
      "resourceType" => "Patient",
      "id" => id,
      "birthDate" => dob.iso8601
    }
    Rook::Crs::Population.new([ patient ]).record(id)
  end

  def test_crs_age_on_truncates_toward_zero_before_birth
    on = Date.new(2025, 1, 1)

    assert_equal 0, record_for(Date.new(2025, 1, 2)).crs_age_on(on)
    assert_equal(-1, record_for(Date.new(2026, 6, 1)).crs_age_on(on))
  end
end
