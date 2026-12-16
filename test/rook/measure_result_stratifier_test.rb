# frozen_string_literal: true

require "test_helper"

begin
  require "rook/stratification"
rescue LoadError
  nil
end

# rook#133: MeasureResult.from_counts accepts stratum counts and emits them
# as MeasureReport.group[0].stratifier, exactly (nothing suppressed, rounded
# or merged), and refuses counts that cannot be right.
class Rook::MeasureResultStratifierTest < Minitest::Test
  FakeMeasure = Struct.new(:id, :title)
  STRATIFIER_SYSTEM = "https://rook.lakeraven.com/fhir/CodeSystem/measure-stratifier"
  POPULATION_SYSTEM = "http://terminology.hl7.org/CodeSystem/measure-population"

  RACE = {
    code: "race-aian",
    strata: {
      "aian-alone" => { denominator: 4, numerator: 1 },
      "aian-in-combination" => { denominator: 3, numerator: 2 },
      "not-aian" => { denominator: 2, numerator: 1 },
      "unknown" => { denominator: 1, numerator: 0 }
    }
  }.freeze

  TRIBAL = {
    code: "tribal-affiliation",
    strata: {
      "TE-DEMO-A" => { denominator: 3, numerator: 1 },
      "TE-DEMO-B" => { denominator: 0, numerator: 0 },
      "not-recorded" => { denominator: 7, numerator: 3 }
    }
  }.freeze

  # A not-recorded stratum covering the whole default group (10/4).
  COVERED = { "not-recorded" => { denominator: 10, numerator: 4 } }.freeze

  def setup
    @measure = FakeMeasure.new("demo-measure", "Demo Measure")
    @period = Rook::ReportingPeriod.new(Date.new(2025, 1, 1), Date.new(2025, 12, 31))
  end

  def build(stratifiers, denominator: 10, numerator: 4)
    Rook::MeasureResult.from_counts(measure: @measure, period: @period,
      denominator: denominator, numerator: numerator, stratifiers: stratifiers)
  end

  def test_stratifier_system_constant
    assert_equal STRATIFIER_SYSTEM, Rook::MeasureResult::STRATIFIER_SYSTEM
  end

  # -- emission shape --------------------------------------------------------

  def test_emits_one_stratifier_per_entry_in_order_with_coded_code
    group = build([ RACE, TRIBAL ]).measure_report.group.first

    assert_equal 2, group.stratifier.size
    codes = group.stratifier.map do |stratifier|
      assert_equal 1, stratifier.code.size
      coding = stratifier.code.first.coding.first
      assert_equal STRATIFIER_SYSTEM, coding.system
      coding.code
    end
    assert_equal %w[race-aian tribal-affiliation], codes
  end

  def test_strata_carry_value_text_in_given_order
    stratifier = build([ RACE, TRIBAL ]).measure_report.group.first.stratifier.first

    assert_equal %w[aian-alone aian-in-combination not-aian unknown],
      stratifier.stratum.map { |stratum| stratum.value.text }
  end

  def test_strata_carry_denominator_and_numerator_populations
    stratifier = build([ RACE ]).measure_report.group.first.stratifier.first
    stratum = stratifier.stratum.find { |s| s.value.text == "aian-in-combination" }

    by_code = stratum.population.to_h do |population|
      coding = population.code.coding.first
      assert_equal POPULATION_SYSTEM, coding.system
      [ coding.code, population.count ]
    end
    assert_equal({ "denominator" => 3, "numerator" => 2 }, by_code)
  end

  def test_measure_score_present_only_with_positive_denominator
    stratifier = build([ TRIBAL ]).measure_report.group.first.stratifier.first
    by_key = stratifier.stratum.to_h { |s| [ s.value.text, s ] }

    assert_in_delta 0.3333, by_key["TE-DEMO-A"].measureScore.value, 0.00001
    assert_in_delta 0.4286, by_key["not-recorded"].measureScore.value, 0.00001
    assert_nil by_key["TE-DEMO-B"].measureScore
  end

  def test_zero_count_strata_are_emitted_not_suppressed
    stratifier = build([ TRIBAL ]).measure_report.group.first.stratifier.first

    assert_includes stratifier.stratum.map { |s| s.value.text }, "TE-DEMO-B"
  end

  def test_small_counts_are_emitted_exactly
    tiny = { code: "site", strata: { "site-1" => { denominator: 1, numerator: 1 },
                                     "site-2" => { denominator: 2, numerator: 0 } } }
    result = build([ tiny ], denominator: 3, numerator: 1)

    assert_equal({ "site-1" => { denominator: 1, numerator: 1 }, "site-2" => { denominator: 2, numerator: 0 } },
      result.stratifier("site"))
  end

  def test_stratifiers_survive_fhir_round_trip
    report = build([ RACE ]).measure_report
    json = report.to_json

    assert_includes json, "aian-in-combination"
    assert_includes json, STRATIFIER_SYSTEM
  end

  # -- readers ---------------------------------------------------------------

  def test_stratifier_reader_projects_counts_back
    result = build([ RACE, TRIBAL ])

    assert_equal RACE[:strata], result.stratifier("race-aian")
    assert_equal TRIBAL[:strata], result.stratifier("tribal-affiliation")
  end

  def test_stratifier_reader_nil_for_absent_code
    assert_nil build([ RACE ]).stratifier("site")
    assert_nil build([]).stratifier("race-aian")
  end

  def test_stratifier_codes_in_order
    assert_equal %w[tribal-affiliation race-aian], build([ TRIBAL, RACE ]).stratifier_codes
    assert_equal [], build([]).stratifier_codes
  end

  def test_reader_projects_from_a_wrapped_measure_report
    built = build([ RACE ])
    rewrapped = Rook::MeasureResult.new(measure: @measure, period: @period,
      measure_report: FHIR::MeasureReport.new(JSON.parse(built.measure_report.to_json)))

    assert_equal RACE[:strata], rewrapped.stratifier("race-aian")
    assert_equal [ "race-aian" ], rewrapped.stratifier_codes
  end

  # -- no stratifiers: existing behaviour unchanged --------------------------

  def test_no_stratifiers_emits_no_stratifier
    [ build([]), legacy ].each do |result|
      stratifier = result.measure_report.group.first.stratifier
      assert(stratifier.nil? || stratifier.empty?, "expected no stratifier, got #{stratifier.inspect}")
      refute result.measure_report.to_hash.fetch("group").first.key?("stratifier")
    end
  end

  def test_group_totals_unchanged_by_stratifiers
    with = build([ RACE, TRIBAL ])
    without = legacy

    assert_equal without.denominator, with.denominator
    assert_equal without.numerator, with.numerator
    assert_equal without.rate, with.rate
    assert_equal without.measure_report.group.first.population.map(&:to_hash),
      with.measure_report.group.first.population.map(&:to_hash)
  end

  # -- ArgumentError cases ---------------------------------------------------

  # Per-stratum rules use the non-partition tribal-affiliation code so the
  # partition sum rule cannot be what raises, and add the COVERED stratum so
  # the coverage rule (strata cover every group patient) cannot either.
  def test_rejects_non_integer_or_negative_stratum_counts
    [ -1, 1.0, "1", nil ].each do |bad|
      assert_rejected("denominator #{bad.inspect}") do
        build([ { code: "tribal-affiliation", strata: { "TE-DEMO-A" => { denominator: bad, numerator: 0 } }.merge(COVERED) } ])
      end
      assert_rejected("numerator #{bad.inspect}") do
        build([ { code: "tribal-affiliation", strata: { "TE-DEMO-A" => { denominator: 2, numerator: bad } }.merge(COVERED) } ])
      end
    end
  end

  def test_rejects_stratum_numerator_above_its_denominator
    assert_rejected do
      build([ { code: "tribal-affiliation", strata: { "TE-DEMO-A" => { denominator: 1, numerator: 2 } }.merge(COVERED) } ])
    end
  end

  def test_rejects_stratum_denominator_above_group_denominator
    assert_rejected do
      build([ { code: "tribal-affiliation", strata: { "TE-DEMO-A" => { denominator: 11, numerator: 0 } }.merge(COVERED) } ])
    end
  end

  def test_rejects_stratum_numerator_above_group_numerator
    assert_rejected do
      build([ { code: "tribal-affiliation", strata: { "TE-DEMO-A" => { denominator: 6, numerator: 5 } }.merge(COVERED) } ])
    end
  end

  def test_rejects_blank_stratifier_code
    [ "", "   ", nil ].each do |code|
      assert_rejected("code #{code.inspect}") do
        build([ { code: code, strata: { "site-1" => { denominator: 10, numerator: 4 } } } ])
      end
    end
  end

  def test_rejects_duplicate_stratifier_code
    assert_rejected { build([ RACE, RACE ]) }
  end

  def test_rejects_blank_stratum_key
    [ "", "  ", nil ].each do |key|
      assert_rejected("key #{key.inspect}") do
        build([ { code: "tribal-affiliation", strata: { key => { denominator: 1, numerator: 0 } }.merge(COVERED) } ])
      end
    end
  end

  def test_rejects_other_or_multiracial_for_race_aian
    %w[other multiracial Other aian not-recorded].each do |key|
      error = assert_rejected("key #{key.inspect}") do
        build([ { code: "race-aian", strata: { key => { denominator: 10, numerator: 4 } } } ])
      end
      assert_includes error.message, key
    end
  end

  def test_other_is_allowed_as_a_key_for_non_race_stratifiers
    strata = { "site-1" => { denominator: 9, numerator: 4 }, "other" => { denominator: 1, numerator: 0 } }
    result = build([ { code: "site", strata: strata } ])

    assert_equal strata, result.stratifier("site")
  end

  def test_race_aian_accepts_exactly_the_standard_strata
    assert_equal Rook::Stratification::RACE_AIAN_STRATA, RACE[:strata].keys
    assert_equal RACE[:strata], build([ RACE ]).stratifier("race-aian")
  end

  # -- partition stratifiers add up exactly ---------------------------------

  def test_partition_stratifiers_constant
    assert_equal %w[race-aian site], Rook::Stratification::PARTITION_STRATIFIERS
    assert_predicate Rook::Stratification::PARTITION_STRATIFIERS, :frozen?
  end

  def test_rejects_race_aian_denominators_summing_short_of_the_group
    short = { code: "race-aian", strata: {
      "aian-alone" => { denominator: 4, numerator: 1 },
      "aian-in-combination" => { denominator: 3, numerator: 2 },
      "not-aian" => { denominator: 2, numerator: 1 }
    } }

    error = assert_rejected { build([ short ]) }
    assert_includes error.message, "race-aian"
  end

  def test_rejects_race_aian_denominators_summing_above_the_group
    above = { code: "race-aian", strata: {
      "aian-alone" => { denominator: 6, numerator: 2 },
      "not-aian" => { denominator: 6, numerator: 2 }
    } }

    error = assert_rejected { build([ above ]) }
    assert_includes error.message, "race-aian"
  end

  def test_rejects_site_numerators_not_summing_to_the_group
    mismatch = { code: "site", strata: {
      "site-1" => { denominator: 6, numerator: 2 },
      "site-2" => { denominator: 4, numerator: 1 }
    } }

    error = assert_rejected { build([ mismatch ]) }
    assert_includes error.message, "site"
  end

  def test_rejects_empty_site_strata_with_a_positive_group_denominator
    error = assert_rejected { build([ { code: "site", strata: {} } ]) }
    assert_includes error.message, "site"
  end

  def test_accepts_empty_partition_strata_with_a_zero_group_denominator
    result = build([ { code: "site", strata: {} }, { code: "race-aian", strata: {} } ],
      denominator: 0, numerator: 0)

    assert_equal %w[site race-aian], result.stratifier_codes
  end

  def test_accepts_tribal_strata_summing_above_the_group
    # A patient with two affiliations sits in both strata.
    multi = { code: "tribal-affiliation", strata: {
      "TE-DEMO-A" => { denominator: 6, numerator: 3 },
      "TE-DEMO-B" => { denominator: 6, numerator: 3 },
      "not-recorded" => { denominator: 4, numerator: 1 }
    } }

    assert_equal multi[:strata], build([ multi ]).stratifier("tribal-affiliation")
  end

  # -- non-partition stratifiers cover every group patient -----------------

  def test_rejects_empty_tribal_strata_with_a_positive_group
    error = assert_rejected { build([ { code: "tribal-affiliation", strata: {} } ]) }
    assert_includes error.message, "tribal-affiliation"
  end

  def test_rejects_tribal_strata_whose_denominators_fall_short_of_the_group
    error = assert_rejected do
      build([ { code: "tribal-affiliation", strata: { "TE-DEMO-A" => { denominator: 1, numerator: 0 } } } ])
    end
    assert_includes error.message, "tribal-affiliation"
  end

  def test_rejects_tribal_strata_whose_numerators_fall_short_of_the_group
    short = { code: "tribal-affiliation", strata: {
      "TE-DEMO-A" => { denominator: 6, numerator: 1 },
      "not-recorded" => { denominator: 4, numerator: 2 }
    } }

    error = assert_rejected { build([ short ]) }
    assert_includes error.message, "tribal-affiliation"
  end

  def test_rejects_any_other_non_partition_code_falling_short_of_the_group
    error = assert_rejected do
      build([ { code: "demo-custom", strata: { "k1" => { denominator: 9, numerator: 4 } } } ])
    end
    assert_includes error.message, "demo-custom"
  end

  def test_accepts_tribal_strata_summing_exactly_to_the_group
    exact = { code: "tribal-affiliation", strata: {
      "TE-DEMO-A" => { denominator: 6, numerator: 3 },
      "not-recorded" => { denominator: 4, numerator: 1 }
    } }

    assert_equal exact[:strata], build([ exact ]).stratifier("tribal-affiliation")
  end

  def test_accepts_empty_tribal_strata_with_a_zero_group
    result = build([ { code: "tribal-affiliation", strata: {} } ], denominator: 0, numerator: 0)

    assert_equal({}, result.stratifier("tribal-affiliation"))
  end

  private

  # ArgumentError from validation, not from the keyword being unknown: a
  # from_counts that does not accept stratifiers: must not pass these tests.
  def assert_rejected(message = nil, &block)
    error = assert_raises(ArgumentError, message, &block)
    refute_match(/unknown keyword/, error.message, "stratifiers: keyword not accepted yet")
    error
  end

  def legacy
    Rook::MeasureResult.from_counts(measure: @measure, period: @period, denominator: 10, numerator: 4)
  end
end
