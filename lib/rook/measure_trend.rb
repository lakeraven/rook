# frozen_string_literal: true

require "date"

module Rook
  # Monthly trend of one measure against a clinic's own baseline (rook#124).
  #
  # Each month end is evaluated over its trailing 12 months through
  # MeasureDefinition#evaluate, and its rate is compared with the baseline
  # period's rate in percentage points. A baseline or month with an empty
  # denominator has an unknown rate (nil), not 0%, and no rate is ever carried
  # forward from another month.
  class MeasureTrend
    # One month of the trend. +rate+ and +change+ are nil when unknown.
    Month = Data.define(:month_end, :result, :period, :rate, :change)

    attr_reader :baseline, :baseline_rate, :months

    def initialize(measure:, patients:, baseline_period:, month_ends:, reporter_display: nil)
      raise ArgumentError, "measure is required" if measure.nil?

      validate_month_ends!(month_ends)
      @baseline = measure.evaluate(patients, ReportingPeriod.wrap(baseline_period), reporter_display: reporter_display)
      @baseline_rate = known_rate(@baseline)
      @months = month_ends.map do |month_end|
        build_month(measure, patients, month_end, reporter_display)
      end.freeze
      freeze
    end

    private

    def validate_month_ends!(month_ends)
      raise ArgumentError, "month_ends must be a non-empty Array" unless month_ends.is_a?(Array) && !month_ends.empty?

      month_ends.each do |date|
        next if date.instance_of?(Date) && date.next_day.day == 1

        raise ArgumentError, "month end must be the last day of a month Date, got #{date.inspect}"
      end
    end

    def build_month(measure, patients, month_end, reporter_display)
      period = ReportingPeriod.new(month_end.next_day << 12, month_end)
      result = measure.evaluate(patients, period, reporter_display: reporter_display)
      rate = known_rate(result)
      change = (rate - baseline_rate).round(1) if rate && baseline_rate
      Month.new(month_end: month_end, result: result, period: result.period, rate: rate, change: change)
    end

    # The rate in percent, or nil when the denominator is empty.
    def known_rate(result)
      result.rate_percent if result.denominator.positive?
    end
  end
end
