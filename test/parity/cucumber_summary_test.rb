# frozen_string_literal: true

require "test_helper"
require_relative "../../features/harness/step_definitions/cucumber_summary"

class CucumberSummaryTest < Minitest::Test
  include HarnessCucumberSummary

  Status = Struct.new(:ok, keyword_init: true) do
    def success?
      ok
    end
  end

  SUCCESS = Status.new(ok: true)
  FAILURE = Status.new(ok: false)

  def test_one_scenario_passed
    output = <<~OUT
      Feature: example

      1 scenario (1 passed)
      4 steps (4 passed)
      0m33s
    OUT
    assert cucumber_run_passed?(output, SUCCESS)
  end

  def test_four_scenarios_passed
    output = <<~OUT
      4 scenarios (4 passed)
      12 steps (12 passed)
      1m02s
    OUT
    assert cucumber_run_passed?(output, SUCCESS)
  end

  def test_mixed_results_not_all_passed
    output = <<~OUT
      3 scenarios (1 skipped, 2 passed)
      9 steps (7 passed, 2 skipped)
      0m45s
    OUT
    refute cucumber_run_passed?(output, SUCCESS)
  end

  def test_failing_scenarios_with_passing_steps_line
    output = <<~OUT
      4 scenarios (1 failed, 3 passed)
      12 steps (12 passed)
      0m50s
    OUT
    refute cucumber_run_passed?(output, SUCCESS)
  end

  def test_zero_scenarios
    output = <<~OUT
      0 scenarios (0 passed)
      0 steps
      0m01s
    OUT
    refute cucumber_run_passed?(output, SUCCESS)
  end

  def test_non_success_exit_status
    output = <<~OUT
      1 scenario (1 passed)
      4 steps (4 passed)
      0m33s
    OUT
    refute cucumber_run_passed?(output, FAILURE)
  end

  def test_no_summary_line
    refute cucumber_run_passed?("no cucumber summary here\n", SUCCESS)
  end
end
