# frozen_string_literal: true

require "test_helper"
require "rook/demo"

# rook#133: a multi-clinic consortium rollup reports one site stratum per
# clinic (key = the clinic's profile name, counts = that clinic's own counts
# for the measure), and the site strata add up to the rollup totals.
class Rook::Demo::ConsortiumSiteStratifierTest < Minitest::Test
  def setup
    @consortium = Rook::Demo::Consortium.build
  end

  def test_every_rollup_has_a_site_stratifier
    @consortium.rollup.each do |rollup|
      assert_includes rollup.result.stratifier_codes, "site", rollup.measure.id
      refute_nil rollup.result.stratifier("site")
    end
  end

  def test_one_site_stratum_per_clinic_keyed_by_profile_name
    names = Rook::Demo::Consortium::PROFILES.map(&:name)

    @consortium.rollup.each do |rollup|
      assert_equal names, rollup.result.stratifier("site").keys, rollup.measure.id
    end
  end

  def test_site_strata_carry_each_clinics_own_counts
    @consortium.rollup.each do |rollup|
      site = rollup.result.stratifier("site")

      @consortium.clinic_reports.each do |clinic_report|
        clinic_result = clinic_report.report.results.find { |r| r.measure.id == rollup.measure.id }

        assert_equal({ denominator: clinic_result.denominator, numerator: clinic_result.numerator },
          site.fetch(clinic_report.name), "#{rollup.measure.id} at #{clinic_report.name}")
      end
    end
  end

  def test_site_strata_sum_to_rollup_totals
    @consortium.rollup.each do |rollup|
      site = rollup.result.stratifier("site")

      assert_equal rollup.denominator, site.values.sum { |c| c[:denominator] }, rollup.measure.id
      assert_equal rollup.numerator, site.values.sum { |c| c[:numerator] }, rollup.measure.id
    end
  end

  def test_site_stratifier_is_emitted_on_the_measure_report
    rollup = @consortium.rollup.first
    stratifiers = rollup.result.measure_report.group.first.stratifier
    site = stratifiers.find { |s| s.code.first.coding.first.code == "site" }

    refute_nil site
    assert_equal Rook::MeasureResult::STRATIFIER_SYSTEM, site.code.first.coding.first.system
    assert_equal @consortium.clinic_reports.map(&:name), site.stratum.map { |s| s.value.text }
  end

  def test_single_clinic_consortium_has_no_site_stratifier
    single = Rook::Demo::Consortium.new(profiles: [ Rook::Demo::Consortium::PROFILES.first ])

    single.rollup.each do |rollup|
      assert_nil rollup.result.stratifier("site")
      refute_includes rollup.result.stratifier_codes, "site"
    end
  end
end
