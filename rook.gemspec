# frozen_string_literal: true

require_relative "lib/rook/version"

Gem::Specification.new do |spec|
  spec.name        = "rook"
  spec.version     = Rook::VERSION
  spec.authors     = [ "Lakeraven" ]
  spec.email       = [ "eng@lakeraven.com" ]
  spec.homepage    = "https://github.com/lakeraven/rook"
  spec.summary     = "Population health, quality measures, and clinical reporting compute library"
  spec.description = "Rails-free, EHR-agnostic Ruby library for quality-measure computation, " \
                     "population health reporting, and CRS-faithful GPRA measure logic " \
                     "(IHS/tribal/FQHC programs). FHIR R4 data input via NDJSON/Bulk Data ingest, " \
                     "FHIR MeasureReport output. A host application supplies persistence and HTTP; " \
                     "this gem is the engine-neutral core and boots with plain Ruby."
  spec.license     = "Apache-2.0"
  spec.metadata    = {
    "homepage_uri"    => "https://github.com/lakeraven/rook",
    "source_code_uri" => "https://github.com/lakeraven/rook"
  }

  spec.required_ruby_version = ">= 4.0.0"

  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    Dir["lib/**/*", "LICENSE", "NOTICE", "README.md"]
  end

  # csv is a bundled gem, not a default gem, on Ruby 4.0. Under Bundler,
  # require "csv" fails unless the dependency is declared.
  spec.add_dependency "csv", "~> 3.3"
  # bigdecimal is a bundled gem, not a default gem, since Ruby 3.4.
  # fhir_models requires it but does not declare it.
  spec.add_dependency "bigdecimal", ">= 3.1", "< 5"
  spec.add_dependency "fhir_models", "~> 4.3"
  # Run.load relies on JSON.parse(allow_duplicate_key: false), which json 2.13 added.
  spec.add_dependency "json", ">= 2.13"
  # .xlsx report extracts (#194): lib/rook/ingest/xlsx_table.rb inflates the
  # zip with rubyzip under a byte budget and pull-parses sheet XML with
  # Nokogiri, so formulas are seen (never evaluated) and nothing is trusted
  # from declared sizes. A higher-level reader (roo, rubyXL) hides those details.
  spec.add_dependency "nokogiri", ">= 1.18", "< 2"
  spec.add_dependency "rubyzip", "~> 3.0"
end
