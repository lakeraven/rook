# frozen_string_literal: true

require "json"
require "rook/continuity"

module CompareRunsWorld
  FIXTURES_ROOT = File.expand_path("../fixtures", __dir__)
  MEASURE = "Depression Screening 18+"

  SCENARIO_FIXTURES = {
    "A mapping gap is named with the patients it moved" => "mapping_gap",
    "Offsetting differences are not a match" => "offsetting_differences",
    "A difference with no known cause is unexplained" => "unexplained_difference",
    "An unreadable run is not zero" => "unreadable_run"
  }.freeze

  def continuity_assert(condition, message)
    raise "continuity compare assertion failed: #{message}" unless condition
  end

  def fixture_dir
    continuity_assert @fixture_set, "fixture set not chosen for scenario"
    File.join(FIXTURES_ROOT, @fixture_set)
  end

  def load_runs_from_fixtures
    before_path = File.join(fixture_dir, "rpms-before.json")
    after_path = File.join(fixture_dir, "epic-after.json")
    @before_run = Rook::Continuity::Run.load(before_path)
    @after_run = Rook::Continuity::Run.load(after_path)
  end

  def comparison_hash
    continuity_assert @comparison, "compare has not been run"
    @comparison.to_h
  end

  def primary_measure
    rows = comparison_hash["measures"]
    continuity_assert rows.is_a?(Array), "expected measures array"
    row = rows.find { |entry| entry["measure"] == MEASURE }
    continuity_assert row, "expected measure #{MEASURE.inspect}"
    row
  end

  def parsed_epic_after_fixture
    JSON.parse(File.read(File.join(fixture_dir, "epic-after.json")))
  end

  def epic_unmapped_clinic_patient_keys
    patients = parsed_epic_after_fixture.fetch("patients")
    patients.select { |_key, facts| facts["clinic_mapped"] == false }.keys.sort
  end
end

World(CompareRunsWorld)

Before("@continuity") do |scenario|
  @fixture_set = CompareRunsWorld::SCENARIO_FIXTURES.fetch(scenario.name)
  @before_run = nil
  @after_run = nil
  @comparison = nil
end

Given("an RPMS-sourced run and an Epic-sourced run of the same measures and period") do
  load_runs_from_fixtures
  continuity_assert @before_run.source == "rpms-before", "before run must be rpms-before"
  continuity_assert @after_run.source == "epic-after" || !@after_run.readable?,
    "after run must be epic-after when readable"
  if @before_run.readable? && @after_run.readable?
    continuity_assert @before_run.period == @after_run.period, "runs must share the same period"
    continuity_assert @before_run.measure_labels.sort == @after_run.measure_labels.sort,
      "runs must share the same measures"
  end
end

Given("the Epic-sourced data has an unmapped clinic code for 2 patients") do
  continuity_assert @fixture_set == "mapping_gap", "scenario uses mapping_gap fixtures"
  continuity_assert @before_run.readable?, @before_run.reason
  continuity_assert @after_run.readable?, @after_run.reason
  unmapped_keys = epic_unmapped_clinic_patient_keys
  continuity_assert unmapped_keys.size == 2,
    "epic fixture must unmap clinic for 2 patients, saw #{unmapped_keys.inspect}"
end

Given("one patient leaves a numerator and another enters it") do
  continuity_assert @fixture_set == "offsetting_differences", "scenario uses offsetting_differences fixtures"
end

Given("a patient leaves a denominator with no input fact that differs") do
  continuity_assert @fixture_set == "unexplained_difference", "scenario uses unexplained_difference fixtures"
end

Given("the Epic-sourced run could not be read") do
  continuity_assert @fixture_set == "unreadable_run", "scenario uses unreadable_run fixtures"
  continuity_assert @before_run.readable?, @before_run.reason
  continuity_assert !@after_run.readable?, "epic-after fixture must be unreadable"
end

When("the runs are compared") do
  @comparison = Rook::Continuity.compare(@before_run, @after_run)
end

Then("those {int} patients are listed as leaving the denominator") do |count|
  expected_keys = epic_unmapped_clinic_patient_keys
  differences = primary_measure["differences"].select do |row|
    row["population"] == "denominator" && row["change"] == "left"
  end
  leaving_keys = differences.map { |row| row["patient_key"] }.sort
  continuity_assert differences.size == count,
    "expected #{count} denominator leaves, got #{leaving_keys.inspect}"
  continuity_assert leaving_keys == expected_keys,
    "expected leaving keys #{expected_keys.inspect}, got #{leaving_keys.inspect}"
end

Then("each difference is explained as {string}") do |reason|
  measure = primary_measure
  differences = measure["differences"].select { |row| row["population"] == "denominator" && row["change"] == "left" }
  continuity_assert !differences.empty?, "expected at least one selected denominator leave difference"
  differences.each do |row|
    continuity_assert row["explained"], "expected explained difference for #{row['patient_key']}"
    continuity_assert row["reasons"] == [ reason ],
      "expected reasons [#{reason}], got #{row['reasons'].inspect} for #{row['patient_key']}"
  end
  unexplained = measure["differences"].reject { |row| row["explained"] }
  continuity_assert unexplained.empty?,
    "expected no unexplained differences in the measure, got #{unexplained.inspect}"
end

Then("the numerator counts are equal") do
  counts = primary_measure["populations"]["numerator"]
  continuity_assert counts["before"] == counts["after"],
    "expected equal numerator counts, before=#{counts['before']} after=#{counts['after']}"
end

Then("the comparison reports {int} patient-level differences, not a match") do |count|
  measure = primary_measure
  continuity_assert measure["differences"].size == count,
    "expected #{count} patient-level differences, got #{measure['differences'].size}"
  continuity_assert measure["match"] == false, "expected match false, got #{measure['match'].inspect}"
  numerator_changes = measure["differences"].select { |row| row["population"] == "numerator" }.map { |row| row["change"] }
  continuity_assert numerator_changes.sort == %w[entered left],
    "expected one numerator left and one entered, got #{numerator_changes.inspect}"
  continuity_assert comparison_hash["difference_count"] == count,
    "expected difference_count #{count}, got #{comparison_hash['difference_count'].inspect}"
end

Then("that difference is unexplained") do
  row = primary_measure["differences"].find { |entry| entry["population"] == "denominator" && entry["change"] == "left" }
  continuity_assert row, "expected a denominator leave difference"
  continuity_assert !row["explained"], "expected unexplained difference"
  continuity_assert row["reasons"].empty?, "expected no reasons, got #{row['reasons'].inspect}"
end

Then("the unexplained count is {int}") do |count|
  continuity_assert comparison_hash["unexplained_count"] == count,
    "expected unexplained_count #{count}, got #{comparison_hash['unexplained_count'].inspect}"
end

Then('every measure reads "not determined"') do
  hash = comparison_hash
  continuity_assert hash["status"] == "not_determined", "expected top-level not_determined"
  continuity_assert hash["measures"].is_a?(Array) && !hash["measures"].empty?,
    "expected non-empty measures list"
  continuity_assert hash["difference_count"].nil?, "expected nil difference_count"
  continuity_assert hash["unexplained_count"].nil?, "expected nil unexplained_count"
  hash["measures"].each do |measure|
    continuity_assert measure["status"] == "not_determined",
      "expected measure #{measure['measure'].inspect} to be not_determined"
    continuity_assert measure["match"].nil?, "expected nil match for #{measure['measure'].inspect}"
    continuity_assert measure["differences"].empty?,
      "expected empty differences for #{measure['measure'].inspect}"
    continuity_assert measure["unexplained_count"].nil?,
      "expected nil unexplained_count for #{measure['measure'].inspect}"
    measure["populations"].each_value do |population|
      continuity_assert population["before"].nil?, "expected nil before for #{measure['measure'].inspect}"
      continuity_assert population["after"].nil?, "expected nil after for #{measure['measure'].inspect}"
      continuity_assert population["difference"].nil?,
        "expected nil difference for #{measure['measure'].inspect}"
    end
  end
end
