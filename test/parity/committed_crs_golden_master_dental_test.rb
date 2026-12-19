# frozen_string_literal: true

require "test_helper"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

# The committed CRS golden master carries CRS's patient-level membership for
# the dental measures (rook#150). It is recorded from the twin with
# rake parity:record_golden, never written by hand, so these tests check its
# shape and the one membership the issue pins (RP024, CRS age 15 on the
# period start and 16 by its end, stays in the Dental Sealants denominator),
# not CRS's other answers.
class CommittedCrsGoldenMasterDentalTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  TABLE = ParityHarness::ParityTable
  DENTAL_LABELS = [ "Dental Access", "Dental Sealants", "Topical Fluoride" ].freeze
  COMMITTED_CAUSES = File.expand_path("../../features/parity/mismatch_causes.yml", __dir__).freeze

  def setup
    @population = POP.load
    @path = TABLE.crs_golden_path(@population)
  end

  def test_committed_golden_master_records_the_three_dental_measures
    measures = document.fetch("measures")
    DENTAL_LABELS.each do |label|
      row = measures[label]
      refute_nil row, "committed CRS golden master lacks #{label} (re-record on the twin)"
      assert_equal %w[denominator exclusion numerator], row.keys.sort, label
      %w[denominator numerator exclusion].each do |kind|
        assert_kind_of Array, row.fetch(kind), "#{label} #{kind}"
      end
    end
  end

  def test_committed_golden_master_population_hash_is_the_shipped_population
    assert_equal @population.content_hash, document.fetch("population_hash"),
      "the CRS golden master must be re-recorded for the population with the dental patients"
  end

  def test_committed_golden_master_loads_with_the_dental_rows
    golden = TABLE.load_golden_master(@path, population: @population)
    DENTAL_LABELS.each { |label| assert golden.measures.key?(label), label }
  end

  # Issue scenario: age is taken on the first day of the period.
  def test_crs_keeps_rp024_in_the_dental_sealants_denominator
    denominator = document.fetch("measures").fetch("Dental Sealants").fetch("denominator")
    assert_includes denominator, "RP024"
  end

  def test_rook_keeps_rp024_in_the_dental_sealants_denominator_on_rpms
    assert rook_in_sealants_denominator?("rpms", "RP024"),
      "rook must keep RP024 (CRS age 15 on 2025-01-01) in the Dental Sealants denominator"
  end

  # rook#255: Rook reads beneficiary class and GPRA community from each
  # platform's supplemental feed, and mismatch_causes.yml records no
  # supplemental-fact cause, so RP024 must be in Rook's denominator on every
  # platform.
  def test_rook_keeps_rp024_in_the_dental_sealants_denominator_or_records_why_on_every_platform
    RENDERER::PLATFORMS.each do |platform|
      refute supplemental_fact_cause?(platform, "RP024"),
        "#{platform}: mismatch_causes.yml must not record a supplemental-fact cause for RP024"
      assert rook_in_sealants_denominator?(platform, "RP024"),
        "#{platform}: rook leaves RP024 out of the Dental Sealants denominator"
    end
  end

  private

  def document
    assert_path_exists @path, "committed CRS golden master is missing: #{File.basename(@path)}"
    @document ||= JSON.parse(File.read(@path, encoding: "UTF-8"))
  end

  def rook_in_sealants_denominator?(platform, parity_id)
    Dir.mktmpdir do |root|
      feeds = RENDERER.new(@population).render(platform, root: root)
      report = Rook::Crs::NationalGpraReport.new(
        resources: Rook::Ingest.load(*feeds), period: @population.period, sources: feeds.map(&:source)
      )
      report.in_denominator?("#{platform}-#{parity_id.downcase}", "Dental Sealants")
    end
  end

  def supplemental_fact_cause?(platform, parity_id)
    causes = YAML.safe_load_file(COMMITTED_CAUSES, aliases: false).fetch("causes")
    causes.any? do |cause|
      cause["measure"] == "Dental Sealants" && cause["platform"] == platform &&
        cause["population"] == "denominator" && cause["rook"] == "out" &&
        cause["cause"] == "supplemental-fact" && Array(cause["parity_ids"]).include?(parity_id)
    end
  end
end
