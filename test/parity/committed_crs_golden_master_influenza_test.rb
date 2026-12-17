# frozen_string_literal: true

require "test_helper"
require "json"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/parity_table"

# Committed CRS golden master influenza membership (rook#257).
class CommittedCrsGoldenMasterInfluenzaTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  TABLE = ParityHarness::ParityTable
  PEDS = "Influenza 6 months-17"
  ADULT = "Influenza 18+"
  INFLUENZA_LABELS = [ PEDS, ADULT ].freeze

  def setup
    @population = POP.load
    @path = TABLE.crs_golden_path(@population)
    @period_start = @population.period.begin
  end

  def test_committed_golden_master_is_a_crs_recording_on_26_0_for_the_shipped_population
    doc = document
    assert_equal "crs", doc.fetch("source")
    assert doc.fetch("bgp_build").end_with?("26.0"), doc.fetch("bgp_build")
    assert_equal @population.content_hash, doc.fetch("population_hash")
  end

  def test_committed_golden_master_records_both_influenza_measures
    measures = document.fetch("measures")
    INFLUENZA_LABELS.each do |label|
      row = measures[label]
      refute_nil row, "committed CRS golden master lacks #{label} (re-record on the twin)"
      assert_equal %w[denominator exclusion numerator], row.keys.sort, label
      assert_empty row.fetch("exclusion"), label
    end
  end

  def test_peds_numerator_is_rp026_only
    numerator = document.dig("measures", PEDS, "numerator")
    assert_equal [ "RP026" ], numerator
  end

  def test_peds_denominator_includes_rp026_and_rp030_and_excludes_wrong_ages
    denominator = document.dig("measures", PEDS, "denominator")
    assert_includes denominator, "RP026"
    assert_includes denominator, "RP030"
    refute_includes denominator, "RP027"
    @population.patients.each do |patient|
      next if denominator.include?(patient.parity_id)

      age_months = completed_months(@period_start, patient.dob)
      crs_age = crs_age_on(@period_start, patient.dob)
      under_six_months = age_months < 6
      adult = crs_age >= 18
      assert under_six_months || adult,
        "#{patient.parity_id} is #{crs_age} yrs / #{age_months} months but is not in the peds denominator"
    end
  end

  def test_adult_numerator_is_rp027_rp028_and_rp031
    numerator = document.dig("measures", ADULT, "numerator")
    assert_equal %w[RP027 RP028 RP031].sort, numerator.sort
  end

  def test_adult_denominator_includes_the_four_adults_and_excludes_rp026_and_rp030
    denominator = document.dig("measures", ADULT, "denominator")
    %w[RP027 RP028 RP029 RP031].each { |id| assert_includes denominator, id }
    refute_includes denominator, "RP026"
    refute_includes denominator, "RP030"
  end

  private

  def document
    assert_path_exists @path, "committed CRS golden master is missing: #{File.basename(@path)}"
    @document ||= JSON.parse(File.read(@path, encoding: "UTF-8"))
  end

  def crs_age_on(date, dob) = ((date - dob).to_i * 4) / 1461

  def completed_months(date, dob)
    months = (date.year * 12) + date.month - ((dob.year * 12) + dob.month)
    months -= 1 if date.day < dob.day
    months
  end
end
