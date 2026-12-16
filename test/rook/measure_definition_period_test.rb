# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/measure_definition"

# The population readers take a Date Range as #evaluate does: the predicates
# always see a Rook::ReportingPeriod.
class Rook::MeasureDefinitionPeriodTest < Minitest::Test
  Patient = Struct.new(:id)

  # Every patient is in the denominator; "b" meets the numerator and needs
  # outreach. Each predicate checks the period it is handed.
  class PeriodCheckingMeasure < Rook::MeasureDefinition
    def id = "demo-period-checking"
    def title = "Period-checking demo measure"
    def interpretation = "Higher is better."
    def in_denominator?(_patient, period) = period.start_date == Date.new(2025, 1, 1)
    def in_numerator?(patient, period) = period.end_date == Date.new(2025, 12, 31) && patient.id == "b"
    def care_gap?(patient, period) = in_numerator?(patient, period)
    def gap_reason(_patient, _period) = "demo"
  end

  RANGE = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  def setup
    @measure = PeriodCheckingMeasure.new
    @patients = [ Patient.new("a"), Patient.new("b") ]
  end

  def test_readers_accept_a_date_range
    assert_equal %w[a b], @measure.denominator(@patients, RANGE).map(&:id)
    assert_equal %w[b], @measure.numerator(@patients, RANGE).map(&:id)
    assert_equal %w[b], @measure.care_gaps(@patients, RANGE).map(&:id)
    assert_in_delta 0.5, @measure.rate(@patients, RANGE)
  end

  def test_readers_agree_with_evaluate
    result = @measure.evaluate(@patients, RANGE)

    assert_equal @measure.denominator(@patients, RANGE).size, result.denominator
    assert_equal @measure.numerator(@patients, RANGE).size, result.numerator
    assert_equal %w[b], result.care_gaps.map { |gap| gap.patient.id }
  end
end
