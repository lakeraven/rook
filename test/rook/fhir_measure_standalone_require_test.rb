# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Each of rook/definitions/fhir_measure and rook/measure_result loads on its own (rook#236,
# round 2): requiring one file alone, in a fresh Ruby, gives a working API. A subprocess keeps
# this process's already-loaded constants out of the check.
class Rook::FhirMeasureStandaloneRequireTest < Minitest::Test
  LIB = File.expand_path("../../lib", __dir__)

  def run_alone(script)
    Open3.capture3(RbConfig.ruby, "-rbundler/setup", "-I", LIB, "-e", script)
  end

  def test_fhir_measure_alone_gives_the_canonical
    script = <<~RUBY
      require "rook/definitions/fhir_measure"
      print Rook::Definitions::FhirMeasure.canonical("ihs-crs", "x")
    RUBY
    stdout, stderr, status = run_alone(script)
    assert status.success?, "require \"rook/definitions/fhir_measure\" alone fails: #{stderr}"
    assert_equal "https://rook.lakeraven.com/fhir/Measure/ihs-crs-x", stdout
  end

  def test_measure_result_alone_builds_a_report
    script = <<~RUBY
      require "rook/measure_result"
      measure = Struct.new(:id).new("synthetic-standalone")
      period = Rook::ReportingPeriod.new(Date.new(2025, 1, 1), Date.new(2025, 12, 31))
      result = Rook::MeasureResult.from_counts(measure: measure, period: period, denominator: 4, numerator: 1)
      print result.measure_report.measure, " ", result.denominator, " ", result.numerator
    RUBY
    stdout, stderr, status = run_alone(script)
    assert status.success?, "require \"rook/measure_result\" alone fails: #{stderr}"
    assert_equal "https://rook.lakeraven.com/fhir/Measure/synthetic-standalone 4 1", stdout
  end
end
