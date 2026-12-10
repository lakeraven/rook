# frozen_string_literal: true

require "date"
require "rook/source_descriptor"

# Same contract as +assert+ in quality_report_steps.rb; named +demo_assert+ because
# Ruby 4 +Kernel#assert+ and Cucumber World cannot host a replacement +assert+.
def demo_assert(condition, message)
  raise "BDD assertion failed: #{message}" unless condition
end

module OracleHealthSteps
  module_function

  def synthetic_sources_for(fixture_name)
    population = Rook::Demo::SyntheticPopulation
    if fixture_name == "rpms"
      return [ population::PRIMARY_SOURCE, population::SUPPLEMENTAL_SOURCE ]
    end

    prefix = fixture_name.upcase
    primary_name = :"#{prefix}_PRIMARY_SOURCE"
    supplemental_name = :"#{prefix}_SUPPLEMENTAL_SOURCE"

    unless population.const_defined?(primary_name, false)
      raise "missing Rook::Demo::SyntheticPopulation::#{primary_name} " \
            "for fixture #{fixture_name.inspect}"
    end
    unless population.const_defined?(supplemental_name, false)
      raise "missing Rook::Demo::SyntheticPopulation::#{supplemental_name} " \
            "for fixture #{fixture_name.inspect}"
    end

    [ population.const_get(primary_name), population.const_get(supplemental_name) ]
  end

  def source_platform_by_id
    Rook::Demo::SyntheticPopulation.constants
      .grep(/_SOURCE\z/)
      .map { |name| Rook::Demo::SyntheticPopulation.const_get(name) }
      .each_with_object({}) { |descriptor, map| map[descriptor.id] = descriptor.platform }
  end
end

Given("the {string} synthetic fixture set") do |fixture_name|
  primary, supplemental = OracleHealthSteps.synthetic_sources_for(fixture_name)
  fixtures_dir = Rook::Demo::SyntheticPopulation::FIXTURES_DIR
  primary_dir, supplemental_dir =
    if fixture_name == "rpms"
      [ File.join(fixtures_dir, "primary_fhir"), File.join(fixtures_dir, "supplemental") ]
    else
      [ File.join(fixtures_dir, fixture_name, "primary_fhir"),
        File.join(fixtures_dir, fixture_name, "supplemental") ]
    end
  @fixture_feeds = [
    Rook::Ingest::NdjsonFeed.directory(primary_dir, source: primary),
    Rook::Ingest::NdjsonFeed.directory(supplemental_dir, source: supplemental)
  ]
  @fixture_set_name = fixture_name
end

Then("Rook::SourceDescriptor::KNOWN_PLATFORMS includes {string}") do |platform|
  token = platform.to_sym
  demo_assert(Rook::SourceDescriptor::KNOWN_PLATFORMS.include?(token),
    "KNOWN_PLATFORMS #{Rook::SourceDescriptor::KNOWN_PLATFORMS.inspect} does not include #{token.inspect}")
end

Then("it loads through Rook::Ingest under platform {string}") do |platform|
  demo_assert(@fixture_feeds, "no fixture feeds built — run the Given step first")
  resources = Rook::Ingest.load(*@fixture_feeds)
  demo_assert(!resources.empty?, "Ingest.load returned no resources")

  patients = resources.select { |r| r["resourceType"] == "Patient" }
  demo_assert(!patients.empty?, "expected at least one Patient resource")

  expected = platform.to_sym
  platforms_by_source = OracleHealthSteps.source_platform_by_id
  resources.each do |resource|
    source_id = Rook::Ingest.source_id(resource)
    demo_assert(source_id, "resource #{resource['resourceType']}/#{resource['id']} has no ingest source_id")
    actual = platforms_by_source[source_id]
    demo_assert(actual == expected,
      "resource #{resource['resourceType']}/#{resource['id']} source #{source_id.inspect} " \
      "maps to platform #{actual.inspect}, expected #{expected.inspect}")
  end
end

Then("every CRS measure has a denominator greater than 0") do
  require "rook/crs"

  demo_assert(@fixture_feeds, "no fixture feeds built — run the Given step first")
  resources = Rook::Ingest.load(*@fixture_feeds)
  report = Rook::Crs::NationalGpraReport.new(
    resources: resources,
    period: Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  )

  results = report.results
  demo_assert(results.size >= 5,
    "expected at least 5 CRS measure results (one per distinct National GPRA measure), " \
    "got #{results.size}")

  results.each do |result|
    demo_assert(result.denominator.positive?,
      "measure #{result.measure.id} has denominator #{result.denominator}")
  end
end
