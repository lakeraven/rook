# frozen_string_literal: true

module Rook
  class SiteProfile
    # One group of encounters the profile could not determine: the site code
    # when there is exactly one, the fail-closed reason, and how many
    # encounters fell in the group. +code+ is nil when no single code applies.
    Undetermined = Data.define(:code, :reason, :count)

    # Resources after +SiteProfile#apply+, in input order. +undetermined+ is
    # frozen and sorted by reason, then by code with nil first.
    class Application
      attr_reader :version, :resources, :undetermined

      def initialize(version:, resources:, undetermined:)
        @version = version
        @resources = resources
        @undetermined = undetermined
      end
    end
  end
end
