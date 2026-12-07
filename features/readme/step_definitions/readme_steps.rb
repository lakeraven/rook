# frozen_string_literal: true

# Steps for features/readme/readme.feature (rook#151).

require "fileutils"
require "json"
require "rubygems/package"
require "tmpdir"

require_relative "../support/readme_claims"
require_relative "../support/private_boundary"
require_relative "../../parity/support/parity_table"

module ReadmeHarnessWorld
  ROOT = File.expand_path("../../..", __dir__).freeze
  README_PATH = File.expand_path("README.md", ROOT).freeze
  PARITY_TABLE_JSON = File.expand_path("features/parity/report/parity_table.json", ROOT).freeze
  GEMSPEC_PATH = File.expand_path("rook.gemspec", ROOT).freeze

  def readme_assert(condition, message)
    raise "README assertion failed: #{message}" unless condition
  end

  def readme_text
    path = ReadmeHarnessWorld::README_PATH
    readme_assert(File.file?(path), "README.md is missing at repository root")
    File.read(path, encoding: "UTF-8")
  end

  def build_gem_into_tmpdir
    Dir.mktmpdir("rook-gem-build-") do |tmpdir|
      gem_path = File.join(tmpdir, "rook.gem")
      status = Dir.chdir(ReadmeHarnessWorld::ROOT) do
        spec = ReadmeHarnessWorld::GEMSPEC_PATH
        system("gem", "build", spec, "-o", gem_path, out: File::NULL, err: File::NULL)
      end
      readme_assert(status, "gem build failed")
      yield gem_path
    end
  end

  def packaged_readme_bytes(gem_path)
    dest = Dir.mktmpdir("rook-gem-extract-")
    package = Gem::Package.new(gem_path)
    package.extract_files(dest)
    File.binread(File.join(dest, "README.md"))
  ensure
    FileUtils.remove_entry(dest) if dest
  end

  def readme_claims_crs_sources
    ReadmeHarness::ReadmeClaims::CRS_SOURCES & ParityHarness::ParityTable::SOURCES
  end

  def readme_validation_result
    @readme_validation_result ||= ReadmeHarness::ReadmeClaims.validate(
      readme_text,
      @parity_table,
      crs_sources: readme_claims_crs_sources
    )
  end
end

World(ReadmeHarnessWorld)

When("the gem is built") do
  build_gem_into_tmpdir do |gem_path|
    package = Gem::Package.new(gem_path)
    @built_gem_contents = package.contents
    @packaged_readme = packaged_readme_bytes(gem_path) if @built_gem_contents.include?("README.md")
  end
end

Then("README.md is in the package") do
  readme_assert(@built_gem_contents, "expected a built gem package")
  readme_assert(@built_gem_contents.include?("README.md"),
                "built gem package does not include README.md")
end

Then("the packaged README matches the repository README") do
  repo_path = ReadmeHarnessWorld::README_PATH
  readme_assert(@packaged_readme, "packaged README.md is missing")
  readme_assert(@packaged_readme == File.binread(repo_path),
                "packaged README.md is not byte-identical to repository README.md")
end

Given("the committed parity table") do
  path = ReadmeHarnessWorld::PARITY_TABLE_JSON
  readme_assert(File.file?(path), "committed parity table JSON is missing")
  @parity_table = JSON.parse(File.read(path, encoding: "UTF-8"))
end

Then('every measure the README calls "matches CRS" has no unexplained mismatch in that table') do
  readme_assert(@parity_table, "committed parity table is required")
  errors = readme_validation_result.matches_errors
  readme_assert(errors.empty?, errors.join("\n"))
end

Then('every other capability is listed under "Designed, not built"') do
  readme_assert(@parity_table, "committed parity table is required")
  errors = readme_validation_result.designed_errors
  readme_assert(errors.empty?, errors.join("\n"))
end

Then("the private-boundary scan passes on README.md") do
  unless ReadmeHarness::PrivateBoundary.blocklist_configured?
    skip_this_scenario("the CI private-boundary job scans README.md on every PR")
  end

  path = ReadmeHarnessWorld::README_PATH
  readme_assert(File.file?(path), "README.md is missing at repository root")
  hits = ReadmeHarness::PrivateBoundary.scan_readme(path)
  readme_assert(hits.empty?, "private-boundary terms matched at #{hits.join(', ')}")
end
