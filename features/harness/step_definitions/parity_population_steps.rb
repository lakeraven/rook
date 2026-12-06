# frozen_string_literal: true

# Steps for features/harness/parity_population.feature (rook#144).

require "json"
require "tmpdir"
require "rook/crs"
require "rook/ingest"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/population_renderer"

module ParityPopulationHarnessWorld
  PARITY_ID_SYSTEM = ParityHarness::PopulationRenderer::PARITY_ID_SYSTEM
  SUPPLEMENTAL_FACT_SYSTEM = ParityHarness::PopulationRenderer::SUPPLEMENTAL_FACT_SYSTEM
  LAKE_RAVEN_PREFIX = "https://terminology.lakeraven.com/"
  T = Rook::Crs::Terminology

  def parity_pop_assert(condition, message)
    raise "parity population assertion failed: #{message}" unless condition
  end

  def population
    @population ||= ParityHarness::ParityPopulation.load
  end

  def renderer
    @renderer ||= ParityHarness::PopulationRenderer.new(population)
  end

  def render_root
    @render_root ||= Dir.mktmpdir("parity-population-")
  end

  def feeds_for(platform)
    @feeds_by_platform ||= {}
    @feeds_by_platform[platform] ||= renderer.render(platform, root: render_root)
  end

  def primary_resources(platform)
    dir = File.join(render_root, platform, "primary_fhir")
    load_ndjson_dir(dir)
  end

  def supplemental_resources(platform)
    dir = File.join(render_root, platform, "supplemental")
    return [] unless Dir.exist?(dir)

    load_ndjson_dir(dir)
  end

  def load_ndjson_dir(dir)
    Dir[File.join(dir, "*.ndjson")].sort.flat_map do |path|
      File.readlines(path).filter_map do |line|
        line = line.strip
        next if line.empty?

        JSON.parse(line)
      end
    end
  end

  def parity_id_on(patient)
    ident = patient.fetch("identifier").find { |i| i["system"] == PARITY_ID_SYSTEM }
    parity_pop_assert(ident, "Patient #{patient['id']} lacks parity id identifier")
    ident.fetch("value")
  end

  def resource_has_coding?(value, system)
    case value
    when Hash
      if value["system"] == system
        true
      else
        value.values.any? { |v| resource_has_coding?(v, system) }
      end
    when Array
      value.any? { |v| resource_has_coding?(v, system) }
    else
      false
    end
  end
end

World(ParityPopulationHarnessWorld)

When("the parity population is rendered for {string}") do |platform|
  @current_platform = platform
  @current_feeds = feeds_for(platform)
  parity_pop_assert(@current_feeds.any?, "render returned no feeds for #{platform}")
end

Then("it holds every parity id in the population exactly once") do
  platform = @current_platform
  parity_pop_assert(platform, "no platform — run the render step first")
  ids = primary_resources(platform).select { |r| r["resourceType"] == "Patient" }.map { |p| parity_id_on(p) }
  parity_pop_assert(ids.sort == population.parity_ids.sort, "parity ids #{ids.inspect} != #{population.parity_ids.inspect}")
  parity_pop_assert(ids.uniq.size == ids.size, "duplicate parity ids in rendering")
end

Then("the parity rendering loads through Rook::Ingest under platform {string}") do |platform|
  feeds = @feeds_by_platform&.fetch(platform) || feeds_for(platform)
  resources = Rook::Ingest.load(*feeds)
  parity_pop_assert(!resources.empty?, "Ingest.load returned no resources")
  expected = platform.to_sym
  platform_by_source = feeds.to_h { |feed| [ feed.source.id, feed.source.platform ] }
  resources.each do |resource|
    source_id = Rook::Ingest.source_id(resource)
    parity_pop_assert(source_id, "resource #{resource['resourceType']}/#{resource['id']} has no source")
    actual = platform_by_source[source_id]
    parity_pop_assert(actual == expected,
      "resource #{resource['resourceType']}/#{resource['id']} source #{source_id.inspect} " \
      "maps to platform #{actual.inspect}, expected #{expected.inspect}")
  end
end

Given("a fact {string} that the {string} FHIR export does not carry") do |fact_code, platform|
  @supplemental_fact_code = fact_code
  @supplemental_platform = platform
  supplemental_facts = ParityHarness::PopulationRenderer::SUPPLEMENTAL_FACTS.fetch(platform.to_s)
  parity_pop_assert(supplemental_facts.include?(fact_code),
    "expected #{fact_code} to be listed as non-exportable for #{platform}")
end

Then("the fact appears in the supplemental feed with its source") do
  platform = @supplemental_platform
  fact = @supplemental_fact_code
  parity_pop_assert(platform, "no platform selected in Given step")
  parity_pop_assert(fact, "no supplemental fact selected")
  primary_patients = primary_resources(platform).select { |r| r["resourceType"] == "Patient" }
  primary_patient_ids = primary_patients.to_h { |p| [ p.fetch("id"), p ] }

  feeds = feeds_for(platform)
  supplemental_feed = feeds.find { |f| f.source.supplemental? }
  parity_pop_assert(supplemental_feed, "no supplemental feed for #{platform}")
  loaded = supplemental_feed.each_resource.to_a
  matches = loaded.select do |r|
    r["resourceType"] == "Observation" &&
      r.dig("code", "coding")&.any? { |c| c["system"] == ParityPopulationHarnessWorld::SUPPLEMENTAL_FACT_SYSTEM && c["code"] == fact }
  end
  parity_pop_assert(!matches.empty?, "no supplemental Observation for fact #{fact}")
  expected_source = "urn:lakeraven:source:parity-#{platform}-supplemental"
  matches.each do |obs|
    parity_pop_assert(obs.dig("meta", "source") == expected_source,
      "Observation #{obs['id']} source #{obs.dig('meta', 'source').inspect} != #{expected_source}")
    ref = obs.dig("subject", "reference").to_s
    patient_id = ref.split("/").last
    parity_pop_assert(primary_patient_ids.key?(patient_id),
      "Observation #{obs['id']} subject #{ref.inspect} is not a Patient in the primary feed")
  end
end

Then("not as an invented FHIR extension in the primary feed") do
  platform = @supplemental_platform
  parity_pop_assert(platform, "no platform selected in Given step")
  primary = primary_resources(platform)
  patients = primary.select { |r| r["resourceType"] == "Patient" }
  patients.each do |patient|
    patient.fetch("extension", []).each do |ext|
      parity_pop_assert(!ext["url"].to_s.start_with?(ParityPopulationHarnessWorld::LAKE_RAVEN_PREFIX),
        "primary Patient #{patient['id']} carries lakeraven extension #{ext['url']}")
    end
  end
  primary.each do |resource|
    parity_pop_assert(!resource_has_coding?(resource, ParityPopulationHarnessWorld::SUPPLEMENTAL_FACT_SYSTEM),
      "primary #{resource['resourceType']}/#{resource['id']} carries supplemental-fact coding")
    parity_pop_assert(!resource_has_coding?(resource, Rook::Crs::Terminology::CLINIC_CODE_SYSTEM),
      "primary #{resource['resourceType']}/#{resource['id']} carries clinic-code coding")
  end
end
