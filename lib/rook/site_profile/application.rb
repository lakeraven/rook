# frozen_string_literal: true

module Rook
  class SiteProfile
    # One group of encounters the profile could not determine: the site code
    # when there is exactly one, the fail-closed reason, and how many
    # encounters fell in the group. +code+ is nil when no single code applies.
    Undetermined = Data.define(:code, :reason, :count)

    # One group of Patients whose beneficiary status the profile could not
    # determine: the fail-closed reason and how many Patients had it.
    BeneficiaryUndetermined = Data.define(:reason, :count)

    # Resources after +SiteProfile#apply+, in input order. +undetermined+ is
    # frozen and sorted by reason, then by code with nil first.
    # +beneficiary_undetermined+ is frozen, sorted by reason, and empty when
    # every Patient was determined or the profile has no beneficiary section.
    class Application
      attr_reader :version, :resources, :undetermined, :beneficiary_undetermined

      def initialize(version:, resources:, undetermined:, beneficiary_undetermined: [].freeze)
        @version = version
        @resources = resources
        @undetermined = undetermined
        @beneficiary_undetermined = beneficiary_undetermined
      end
    end
  end
end
