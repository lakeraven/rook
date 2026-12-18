# frozen_string_literal: true

# Steps for features/definitions/fhir_measure_projection.feature (rook#236). The generator runs
# in memory over the committed definitions YAML; the committed definitions/ tree is only read.
# The code under test loads lazily, so a missing piece fails these scenarios by name.

require "json"
require "date"
require_relative "../../../test/support/definitions_helpers"

module FhirMeasureProjectionWorld
  D = DefinitionsSpec
  CHECK = "FHIR Measure projection assertion failed"
  GLYCEMIC_CANONICAL = "https://rook.lakeraven.com/fhir/Measure/ihs-crs-diabetes-glycemic-control"

  def fmp_assert(condition, message)
    raise "#{CHECK}: #{message}" unless condition
  end

  def fmp_generator
    problem = D.api_load_problem
    fmp_assert problem.nil?, problem
    fmp_assert Rook::Definitions.const_defined?(:FhirMeasure, false),
               "Rook::Definitions::FhirMeasure is not defined (rook#236 not built yet)"
    Rook::Definitions::FhirMeasure
  end

  # Every YAML file of the committed release, as file name under <program>/<release>/ => text.
  def fmp_documents
    names = D.files_under(D::RELEASE_DIR).select { |rel| rel.end_with?(".yaml") && !rel.include?("/") }
    fmp_assert names.size > 26, "definitions/#{D::RELEASE_REL}/ holds too few YAML files"
    names.to_h { |name| [ name, File.read(File.join(D::RELEASE_DIR, name), encoding: "UTF-8") ] }
  end

  def fmp_topic(slug)
    path = File.join(D::RELEASE_DIR, "#{slug}.yaml")
    fmp_assert File.file?(path), "definitions/#{D.topic_rel(slug)} is not committed"
    D.load_data(path)
  end

  def fmp_project(release)
    generator = fmp_generator
    result = generator.project(program: D::PROGRAM, release: release, status: "active", documents: fmp_documents)
    @fmp_measures = result.files.transform_values { |bytes| JSON.parse(bytes) }
    @fmp_skipped = result.skipped
    fmp_assert !@fmp_measures.empty?, "the generator produced no Measure (skipped: #{Array(@fmp_skipped).inspect})"
  end

  def fmp_clause_id(population)
    extension = Array(population["extension"]).find do |e|
      e["url"] == Rook::Definitions::FhirMeasure::CLAUSE_ID_EXTENSION
    end
    fmp_assert extension, "a population carries no clause id extension"
    extension["valueString"]
  end

  def fmp_keys(node)
    case node
    when Hash then node.keys + node.values.flat_map { |value| fmp_keys(value) }
    when Array then node.flat_map { |value| fmp_keys(value) }
    else []
    end
  end
end

World(FhirMeasureProjectionWorld)

When("the generator runs for release 26.0") do
  fmp_project(DefinitionsSpec::RELEASE)
end

Then("there is one Measure per topic with version {string}") do |version|
  slugs = DefinitionsSpec.topic_slugs
  fmp_assert slugs.size == 26, "expected 26 topics, have #{slugs.size}"
  expected = slugs.map { |slug| "fhir/#{slug}.json" }.sort
  fmp_assert @fmp_measures.keys.sort == expected,
             "Measures differ from the topics: #{(@fmp_measures.keys - expected) | (expected - @fmp_measures.keys)}"
  @fmp_measures.each do |rel, measure|
    fmp_assert measure["resourceType"] == "Measure", "#{rel} is not a Measure"
    fmp_assert measure["version"] == version, "#{rel} version #{measure['version'].inspect}"
  end
end

Then("each population description equals its clause text") do
  checked = 0
  DefinitionsSpec.topic_slugs.each do |slug|
    topic = fmp_topic(slug)
    texts = (topic["denominators"] + topic["numerators"]).to_h { |clause| [ clause["id"], clause["text"] ] }
    measure = @fmp_measures.fetch("fhir/#{slug}.json")
    groups = Array(measure["group"])
    fmp_assert groups.size == topic["numerators"].size, "#{slug}: one group per numerator"
    groups.flat_map { |group| Array(group["population"]) }.each do |population|
      id = fmp_clause_id(population)
      fmp_assert texts.key?(id), "#{slug}: population cites #{id}, not a denominator or numerator of the topic"
      fmp_assert population["description"] == texts[id], "#{id}: description is not the clause text"
      checked += 1
    end
  end
  fmp_assert checked.positive?, "no population was checked"
end

When("Rook evaluates PoorGlycemicControl for release {float}") do |release|
  require "rook/crs/measures"
  measure = Rook::Crs::Measures::PoorGlycemicControl.new
  fmp_assert measure.class.citations.all? { |c| c.release == format("%.1f", release) },
             "PoorGlycemicControl is not verified against #{release}"
  period = Rook::ReportingPeriod.new(Date.new(2025, 7, 1), Date.new(2026, 6, 30))
  @fmp_report = Rook::MeasureResult.from_counts(measure: measure, period: period, denominator: 12, numerator: 3).measure_report
end

Then("the MeasureReport's measure is the glycemic control canonical with version {string}") do |version|
  expected = "#{FhirMeasureProjectionWorld::GLYCEMIC_CANONICAL}|#{version}"
  fmp_assert @fmp_report.measure == expected, "MeasureReport.measure is #{@fmp_report.measure.inspect}, want #{expected}"
  committed = File.join(DefinitionsSpec::RELEASE_DIR, "fhir", "diabetes-glycemic-control.json")
  fmp_assert File.file?(committed), "definitions/#{DefinitionsSpec::RELEASE_REL}/fhir/diabetes-glycemic-control.json is not committed"
  data = JSON.parse(File.read(committed, encoding: "UTF-8"))
  fmp_assert [ data["url"], data["version"] ] == expected.split("|", 2), "the committed Measure is not #{expected}"
end

Given("no CQL Library exists for a measure") do
  libraries = Dir.glob(File.join(DefinitionsSpec::DEFINITIONS_ROOT, "**", "*.cql"))
  fmp_assert libraries.empty?, "a CQL Library is committed under definitions/: #{libraries.inspect}"
end

When("the generator runs") do
  fmp_project(DefinitionsSpec::RELEASE)
end

Then("the Measure has no CQL criteria expression") do
  @fmp_measures.each do |rel, measure|
    keys = fmp_keys(measure)
    fmp_assert !keys.include?("expression"), "#{rel} has a criteria expression"
    fmp_assert !keys.include?("library"), "#{rel} references a Library"
    criteria = Array(measure["group"]).flat_map { |g| Array(g["population"]) }.map { |p| p["criteria"] }
    fmp_assert !criteria.empty?, "#{rel} has no criteria"
    criteria.each do |c|
      fmp_assert c["language"] == "text/plain", "#{rel}: criteria language is #{c['language'].inspect}, not text/plain"
      fmp_assert c["reference"].to_s.start_with?("urn:rook:definitions:"), "#{rel}: criteria does not reference its clause"
    end
  end
end
