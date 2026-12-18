# frozen_string_literal: true

require "test_helper"
require "json"
require "rook/crs/measures"
require "rook/demo"

# A MeasureReport names its Measure (rook#236, ADR 0004): a CRS measure class that cites
# definition clauses reports against the generated FHIR Measure's canonical and version
# (`<canonical>|<release>`); a measure without citations keeps today's id-based canonical.
# Citations that name more than one topic or release, or that come without a program, fail
# closed. All counts and measures here are synthetic.
class Rook::MeasureResultFhirMeasureTest < Minitest::Test
  BASE = Rook::MeasureResult::MEASURE_CANONICAL_BASE
  GLYCEMIC_CANONICAL = "https://rook.lakeraven.com/fhir/Measure/ihs-crs-diabetes-glycemic-control|26.0"
  FHIR_DIR = File.expand_path("../../definitions/ihs-crs/26.0/fhir", __dir__)
  CLAUSE_ID_SYSTEM = "https://rook.lakeraven.com/fhir/CodeSystem/definition-clause-id"

  def setup
    @period = Rook::ReportingPeriod.new(Date.new(2025, 7, 1), Date.new(2026, 6, 30))
  end

  def report_for(measure)
    Rook::MeasureResult.from_counts(measure: measure, period: @period, denominator: 10, numerator: 4).measure_report
  end

  def crs_instances(klass)
    case klass.name.split("::").last
    when "DepressionScreening"
      [ klass.new(age_range: 12..17, stratum_label: "12-17"), klass.new(age_range: 18.., stratum_label: "18+") ]
    when "InfluenzaImmunization"
      klass::STRATA.keys.map { |stratum| klass.new(stratum: stratum) }
    else
      [ klass.new ]
    end
  end

  def committed_measures
    paths = Dir.glob(File.join(FHIR_DIR, "*.json")).sort
    refute_empty paths, "definitions/ihs-crs/26.0/fhir/ holds no Measure"
    paths.map { |path| JSON.parse(File.read(path, encoding: "UTF-8")) }
  end

  # Synthetic measure classes that cite clauses of made-up topics.
  class SyntheticCitedMeasure < Rook::MeasureDefinition
    def id = "synthetic-cited-measure"
    def title = "Synthetic Cited Measure"
    def definition_program = "ihs-crs"
  end

  class SyntheticTwoTopics < SyntheticCitedMeasure
    implements "topic-a#numerator-1", release: "26.0"
    implements "topic-b#numerator-1", release: "26.0"
  end

  class SyntheticTwoReleases < SyntheticCitedMeasure
    implements "topic-a#denominator-1", release: "25.0"
    implements "topic-a#numerator-1", release: "26.0"
  end

  # Cites its one denominator too: a report names its denominator clause (round 2).
  class SyntheticWithPopulationCriterion < SyntheticCitedMeasure
    implements "topic-a#denominator-1", release: "26.0"
    implements "topic-a#numerator-1", release: "26.0"
    implements "populations#criterion-1.2.3.1-1", release: "26.0"
  end

  class SyntheticNoProgram < Rook::MeasureDefinition
    implements "topic-a#numerator-1", release: "26.0"

    def id = "synthetic-no-program"
    def title = "Synthetic No Program"
  end

  class SyntheticNoNumerator < SyntheticCitedMeasure
    implements "topic-a#denominator-1", release: "26.0"
  end

  class SyntheticTwoNumerators < SyntheticCitedMeasure
    implements "topic-a#denominator-1", release: "26.0"
    implements "topic-a#numerator-1", release: "26.0"
    implements "topic-a#numerator-2", release: "26.0"
  end

  # A subclass of a cited CRS measure that declares no citations of its own.
  class SyntheticUncitedPoorSubclass < Rook::Crs::Measures::PoorGlycemicControl
  end

  def group_code(report)
    code = report.group.first.code
    code&.to_hash
  end

  def clause_coding(clause_id) = { "coding" => [ { "system" => CLAUSE_ID_SYSTEM, "code" => clause_id } ] }

  # The single topic slug and release a class's non-population citations name.
  def cited_topic(klass)
    citations = klass.citations.reject { |c| c.clause_id.start_with?("populations#") }
    refute_empty citations, "#{klass.name} cites no topic clause"
    slugs = citations.map { |c| c.clause_id.split("#", 2).first }.uniq
    releases = citations.map(&:release).uniq
    assert_equal 1, slugs.size, "#{klass.name} cites one topic"
    assert_equal 1, releases.size, "#{klass.name} cites one release"
    [ slugs.first, releases.first ]
  end

  # --- CRS measures name their generated Measure ----------------------------

  def test_poor_glycemic_control_names_the_glycemic_control_measure_and_release
    report = report_for(Rook::Crs::Measures::PoorGlycemicControl.new)
    assert_equal GLYCEMIC_CANONICAL, report.measure
  end

  def test_good_glycemic_control_names_the_same_measure
    report = report_for(Rook::Crs::Measures::GoodGlycemicControl.new)
    assert_equal GLYCEMIC_CANONICAL, report.measure
  end

  def test_crs_measures_report_the_program
    assert_equal "ihs-crs", Rook::Crs::Measures::PoorGlycemicControl.new.definition_program
  end

  def test_every_crs_measure_names_a_committed_measure_url_and_version
    committed = committed_measures.map { |m| [ m["url"], m["version"] ] }
    assert_equal 26, committed.size
    classes = Rook::Crs::Measures.measure_classes
    refute_empty classes
    classes.each do |klass|
      crs_instances(klass).each do |measure|
        reference = report_for(measure).measure
        url, version = reference.split("|", 2)
        assert_includes committed, [ url, version ], "#{klass.name} (#{measure.id}) names #{reference}, no committed Measure"
      end
    end
  end

  def test_every_crs_measure_names_the_canonical_of_its_cited_topic_and_release
    require "rook/definitions"
    classes = Rook::Crs::Measures.measure_classes
    refute_empty classes
    classes.each do |klass|
      slug, release = cited_topic(klass)
      expected = "#{Rook::Definitions::FhirMeasure.canonical('ihs-crs', slug)}|#{release}"
      crs_instances(klass).each do |measure|
        assert_equal expected, report_for(measure).measure, "#{klass.name} (#{measure.id})"
      end
    end
  end

  # --- group code: the numerator clause the report counts --------------------

  def test_poor_glycemic_control_report_group_code_is_numerator_2
    assert_equal clause_coding("diabetes-glycemic-control#numerator-2"),
                 group_code(report_for(Rook::Crs::Measures::PoorGlycemicControl.new))
  end

  def test_good_glycemic_control_report_group_code_is_numerator_4
    assert_equal clause_coding("diabetes-glycemic-control#numerator-4"),
                 group_code(report_for(Rook::Crs::Measures::GoodGlycemicControl.new))
  end

  def test_every_crs_report_group_code_matches_exactly_one_group_of_its_measure
    by_url = committed_measures.to_h { |m| [ "#{m['url']}|#{m['version']}", m ] }
    assert_equal 26, by_url.size
    classes = Rook::Crs::Measures.measure_classes
    refute_empty classes
    classes.each do |klass|
      crs_instances(klass).each do |measure|
        report = report_for(measure)
        code = group_code(report)
        refute_nil code, "#{klass.name} (#{measure.id}): the report group carries no code"
        committed = by_url.fetch(report.measure) { flunk "#{klass.name}: no committed Measure #{report.measure}" }
        matches = committed.fetch("group").count { |group| group["code"] == code }
        assert_equal 1, matches, "#{klass.name} (#{measure.id}) group code #{code.inspect} matches one Measure group"
      end
    end
  end

  def test_a_demo_report_group_carries_no_code
    assert_nil group_code(report_for(Rook::Demo::Measures::DiabetesHbA1cPoorControl.new))
  end

  def test_population_citations_report_the_one_numerator_as_group_code
    assert_equal clause_coding("topic-a#numerator-1"), group_code(report_for(SyntheticWithPopulationCriterion.new))
  end

  def test_counts_and_score_are_unchanged
    result = Rook::MeasureResult.from_counts(measure: Rook::Crs::Measures::PoorGlycemicControl.new,
                                             period: @period, denominator: 10, numerator: 4)
    assert_equal 10, result.denominator
    assert_equal 4, result.numerator
    assert_in_delta 0.4, result.rate, 0.0001
    assert_equal "decrease", result.measure_report.improvementNotation.coding.first.code
  end

  # --- fail closed --------------------------------------------------------

  def test_citations_naming_two_topics_raise_naming_the_class
    error = assert_raises(ArgumentError) { report_for(SyntheticTwoTopics.new) }
    assert_includes error.message, "SyntheticTwoTopics"
  end

  def test_citations_naming_two_releases_raise_naming_the_class
    error = assert_raises(ArgumentError) { report_for(SyntheticTwoReleases.new) }
    assert_includes error.message, "SyntheticTwoReleases"
  end

  def test_citations_without_a_program_raise_naming_the_class
    error = assert_raises(ArgumentError) { report_for(SyntheticNoProgram.new) }
    assert_includes error.message, "SyntheticNoProgram"
  end

  def test_citations_naming_no_numerator_raise_naming_the_class
    error = assert_raises(ArgumentError) { report_for(SyntheticNoNumerator.new) }
    assert_includes error.message, "SyntheticNoNumerator"
  end

  def test_citations_naming_two_numerators_raise_naming_the_class
    error = assert_raises(ArgumentError) { report_for(SyntheticTwoNumerators.new) }
    assert_includes error.message, "SyntheticTwoNumerators"
  end

  def test_an_uncited_subclass_of_a_cited_measure_raises_naming_it
    error = assert_raises(ArgumentError) { report_for(SyntheticUncitedPoorSubclass.new) }
    assert_includes error.message, "SyntheticUncitedPoorSubclass"
  end

  def test_population_citations_do_not_name_the_topic
    assert_equal "#{BASE}/ihs-crs-topic-a|26.0", report_for(SyntheticWithPopulationCriterion.new).measure
  end

  # --- measures without citations keep today's canonical ------------------

  def test_a_demo_measure_without_citations_keeps_its_id_canonical
    measure = Rook::Demo::Measures::DiabetesHbA1cPoorControl.new
    assert_empty measure.class.citations
    assert_equal "#{BASE}/#{measure.id}", report_for(measure).measure
  end
end
