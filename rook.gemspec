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

  # Untracked files are never packaged from a checkout. A .git entry beside
  # this file is a checkout, so rev-parse and ls-files must succeed. Without
  # one (a source export, or a copy nested untracked inside another
  # repository), glob the same paths. An empty or rook-less list is refused.
  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    git_env = { "GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_INDEX_FILE" => nil }
    files = if File.exist?(File.join(__dir__, ".git"))
      begin
        _toplevel, toplevel_status = Open3.capture2(
          git_env, "git", "rev-parse", "--show-toplevel", err: File::NULL
        )
        raise "git rev-parse failed (#{toplevel_status.exitstatus})" unless toplevel_status.success?

        output, status = Open3.capture2(
          git_env, "git", "ls-files", "-z", "--", "lib", "MIT-LICENSE", "README.md", err: File::NULL
        )
      rescue Errno::ENOENT
        raise "git is not installed"
      end
      raise "git ls-files failed (#{status.exitstatus})" unless status.success?

      output.split("\x0")
    else
      Dir["lib/**/*", "MIT-LICENSE", "README.md"]
    end
    files = files.select { |path| File.file?(path) }
    raise "refusing to package rook without lib/rook.rb" unless files.include?("lib/rook.rb")

    files
  end

  # csv is a bundled gem, not a default gem, on Ruby 4.0. Under Bundler,
  # `require "csv"` fails unless the dependency is declared.
  spec.add_dependency "csv", "~> 3.3"
  # bigdecimal is a bundled gem, not a default gem, since Ruby 3.4.
  # fhir_models requires it but does not declare it.
  spec.add_dependency "bigdecimal", ">= 3.1", "< 5"
  spec.add_dependency "fhir_models", "~> 4.3"
end
