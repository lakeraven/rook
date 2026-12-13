# frozen_string_literal: true

require_relative "continuity/run"
require_relative "continuity/comparison"
require_relative "continuity/gpra_run_builder"

module Rook
  # Compares two recorded runs of the same measures so a migration can be
  # explained patient by patient (rook#141). Equal totals are not a match when
  # patients moved in opposite directions. The report page is a later issue;
  # this module only computes the comparison.
  module Continuity
    def self.compare(before_run, after_run)
      unless before_run.is_a?(Run) && after_run.is_a?(Run)
        raise ArgumentError, "before_run and after_run must be Rook::Continuity::Run instances"
      end

      Comparison.build(before_run, after_run)
    end
  end
end
