# frozen_string_literal: true

require_relative "community_taxonomy_setup"

module ParityHarness
  # One site entry per division. Both CRS and community scenarios use this
  # setup, so they share that entry.
  class SiteFileSetup
    class Failed < StandardError; end

    SITE_FILE = CommunityTaxonomySetup::SITE_FILE
    COMMUNITY = CommunityTaxonomySetup::COMMUNITIES.first

    def initialize(twin)
      @twin = twin
    end

    def run
      CommunityTaxonomySetup.new(@twin).run
    rescue StandardError => e
      raise Failed, "could not set up site file #{SITE_FILE}: #{e.message}"
    end
  end
end
