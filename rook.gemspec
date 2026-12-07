# frozen_string_literal: true

require "open3"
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
  spec.license     = "MIT"
  spec.metadata    = {
    "homepage_uri"    => "https://github.com/lakeraven/rook",
    "source_code_uri" => "https://github.com/lakeraven/rook"
  }

  spec.required_ruby_version = ">= 4.0.0"

  # git ls-files, not a glob: an untracked file must not be packaged, and a
  # package built without a git checkout must not be produced.
  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    output, status = Open3.capture2("git", "ls-files", "-z", "--", "lib", "MIT-LICENSE", "README.md")
    unless status.success?
      raise "git ls-files failed (#{status}); refusing to package rook without a git checkout"
    end

    output.split("\x0").select { |path| File.file?(path) }
  rescue Errno::ENOENT
    raise "git is unavailable; refusing to package rook without a git checkout"
  end

  # csv is a bundled gem, not a default gem, on Ruby 4.0. Under Bundler,
  # `require "csv"` fails unless the dependency is declared.
  spec.add_dependency "csv", "~> 3.3"
  # bigdecimal is a bundled gem, not a default gem, since Ruby 3.4.
  # fhir_models requires it but does not declare it.
  spec.add_dependency "bigdecimal", "~> 4.0"
  spec.add_dependency "fhir_models", "~> 4.3"
end
