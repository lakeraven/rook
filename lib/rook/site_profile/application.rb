# frozen_string_literal: true

module Rook
  class SiteProfile
    # One group of encounters the profile could not determine: the site code
    # when there is exactly one, the fail-closed reason, and how many
    # encounters fell in the group. +code+ is nil when no single code applies.
    Undetermined = Data.define(:code, :reason, :count)

    # One group of patients whose GPRA community could not be determined: the
    # fail-closed reason, the matched community names (frozen, sorted; empty
    # unless the reason is +multiple communities+), and how many patients
    # fell in the group. No address, ZIP, or patient id is kept.
    CommunityUndetermined = Data.define(:reason, :communities, :count)

    # Resources after +SiteProfile#apply+, in input order. +undetermined+ is
    # frozen and sorted by reason, then by code with nil first.
    # +community_undetermined+ is frozen and sorted by reason, then by
    # communities; it is empty when the profile has no communities.
    class Application
      attr_reader :version, :resources, :undetermined, :community_undetermined

      def initialize(version:, resources:, undetermined:, community_undetermined: [].freeze)
        @version = version
        @resources = resources
        @undetermined = undetermined
        @community_undetermined = community_undetermined
      end
    end
  end
end
