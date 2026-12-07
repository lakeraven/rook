# frozen_string_literal: true

module HarnessCucumberSummary
  SUMMARY_LINE = /^(\d+) scenarios? \(([^)\n]+)\)$/

  def cucumber_run_passed?(output, status)
    summary = output.match(SUMMARY_LINE)
    return false unless summary && status.success?

    total = summary[1].to_i
    detail = summary[2]
    return false unless total.positive?

    passed = detail.match(/\A(\d+) passed\z/)
    return false unless passed

    passed[1].to_i == total
  end
end
