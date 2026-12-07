# frozen_string_literal: true

require "bundler"
require "fileutils"
require "json"
require "open3"
require "rubygems/package"
require "tmpdir"

require "test_helper"
require_relative "support/release_changelog"
require_relative "../features/readme/support/readme_claims"
require_relative "../features/parity/support/parity_table"

# rook#152: gem build, install, boot, package contents, version/changelog agreement.
class ReleasePackagingTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  GEMSPEC_PATH = File.expand_path("rook.gemspec", ROOT).freeze
  CHANGELOG_PATH = File.expand_path("CHANGELOG.md", ROOT).freeze
  README_PATH = File.expand_path("README.md", ROOT).freeze
  PARITY_TABLE_JSON = File.expand_path("features/parity/report/parity_table.json", ROOT).freeze

  class << self
    attr_accessor :install_artifact, :temp_directories

    def install_artifact!
      self.temp_directories ||= []
      return install_artifact if install_artifact

      build_dir = Dir.mktmpdir("rook-gem-build-")
      gem_home = Dir.mktmpdir("rook-gem-home-")
      boot_cwd = Dir.mktmpdir("rook-gem-boot-")
      temp_directories.push(build_dir, gem_home, boot_cwd)

      gem_path = File.join(build_dir, "rook.gem")
      status = Dir.chdir(ROOT) do
        system(RbConfig.ruby, "-S", "gem", "build", GEMSPEC_PATH, "-o", gem_path, out: File::NULL, err: File::NULL)
      end
      unless status && File.file?(gem_path)
        raise "gem build rook.gemspec failed"
      end

      gem_env = {
        "GEM_HOME" => gem_home,
        "GEM_PATH" => "#{gem_home}:#{Gem.path.join(':')}"
      }
      install_status = Bundler.with_unbundled_env do
        system(
          {
            "GEM_HOME" => gem_home,
            "GEM_PATH" => gem_env.fetch("GEM_PATH"),
            "BUNDLE_GEMFILE" => nil,
            "RUBYOPT" => nil,
            "RUBYLIB" => nil
          },
          RbConfig.ruby, "-S", "gem", "install", "--local", "--no-document", gem_path,
          chdir: ROOT,
          out: File::NULL,
          err: File::NULL
        )
      end
      unless install_status
        raise "gem install --local failed"
      end

      self.install_artifact = {
        gem_path: gem_path,
        gem_home: gem_home,
        boot_cwd: boot_cwd,
        gem_env: gem_env
      }
    end
  end

  Minitest.after_run do
    dirs = ReleasePackagingTest.temp_directories
    dirs&.each do |dir|
      FileUtils.remove_entry(dir)
    rescue StandardError
      nil
    end
  end

  def gemspec
    @gemspec ||= Gem::Specification.load(GEMSPEC_PATH)
  end

  def install_artifact
    self.class.install_artifact!
  end

  def built_gem_path
    install_artifact.fetch(:gem_path)
  end

  def package_contents
    @package_contents ||= Gem::Package.new(built_gem_path).contents
  end

  def parity_table_hash
    @parity_table_hash ||= JSON.parse(File.read(PARITY_TABLE_JSON, encoding: "UTF-8"))
  end

  def readme_crs_sources
    ReadmeHarness::ReadmeClaims::CRS_SOURCES & ParityHarness::ParityTable::SOURCES
  end

  def readme_text
    File.read(README_PATH, encoding: "UTF-8")
  end

  def readme_matches_bullet_names
    body = readme_section_body(ReadmeHarness::ReadmeClaims::HEADING_MATCHES)
    body.each_line.filter_map do |line|
      match = line.match(/\A- (.+?)\s*\z/)
      match&.[](1)
    end
  end

  def readme_section_body(heading_line)
    lines = readme_text.each_line.map(&:chomp)
    start_idx = lines.index(heading_line)
    return "" unless start_idx

    body = []
    lines[(start_idx + 1)..].each do |chomp|
      break if chomp.match?(/\A(?:# |## )/)

      body << chomp
    end
    body.join("\n")
  end

  def proven_match_measures
    result = ReadmeHarness::ReadmeClaims.validate(
      readme_text,
      parity_table_hash,
      crs_sources: readme_crs_sources
    )
    assert_empty result.matches_errors, result.matches_errors.join("\n")
    readme_matches_bullet_names
  end

  def parity_measure_names
    parity_table_hash.fetch("measures").map { |row| row.fetch("measure") }
  end

  def tracked_lib_files
    output, status = Open3.capture2("git", "ls-files", "lib", chdir: ROOT)
    assert_predicate status, :success?, "git ls-files lib failed"
    output.each_line.map(&:chomp).reject(&:empty?).sort
  end

  def test_installed_gem_boots_outside_repository
    artifact = install_artifact
    script = <<~RUBY
      require "rook"
      spec = Gem.loaded_specs["rook"]
      abort("rook gem spec missing") unless spec
      rook_rb = $LOADED_FEATURES.find { |path| path.end_with?("/rook.rb") }
      puts Rook::VERSION
      puts spec.full_gem_path
      puts rook_rb
      abort("Rook::Crs not defined") unless defined?(Rook::Crs)
    RUBY

    env = artifact.fetch(:gem_env).merge(
      "BUNDLE_GEMFILE" => nil,
      "RUBYOPT" => nil,
      "RUBYLIB" => nil
    )
    stdout, stderr, status = Bundler.with_unbundled_env do
      Open3.capture3(env, RbConfig.ruby, "-e", script, chdir: artifact.fetch(:boot_cwd))
    end

    assert_predicate status, :success?, "boot subprocess failed: #{stderr}"
    version, gem_path, rook_rb = stdout.strip.lines.map(&:chomp)
    assert_equal "0.1.0", version
    refute_empty gem_path
    refute_empty rook_rb
    assert rook_rb.start_with?(gem_path), "expected loaded rook.rb under installed gem, got #{rook_rb}"
    refute gem_path.start_with?(ROOT), "installed gem must not load from the repository checkout"
    assert rook_rb.start_with?(artifact.fetch(:gem_home)), "rook.rb must load from temporary GEM_HOME"
  end

  def test_package_holds_only_lib_license_and_readme
    allowed_root_files = %w[MIT-LICENSE README.md].freeze
    contents = package_contents

    contents.each do |path|
      if path.start_with?("lib/")
        next
      end

      assert_includes allowed_root_files, path,
                      "unexpected packaged file #{path.inspect} (only lib/, MIT-LICENSE, README.md allowed)"
    end

    assert_includes contents, "MIT-LICENSE"
    assert_includes contents, "README.md"
    refute_includes contents, "Rakefile"
    contents.each do |path|
      refute path.start_with?("test/"), "package must not include test/#{path}"
      refute path.start_with?("features/"), "package must not include features/#{path}"
    end

    missing = tracked_lib_files - contents
    assert_empty missing, "packaged gem is missing tracked lib files: #{missing.inspect}"
  end

  def test_version_and_gemspec_agree
    assert_equal "0.1.0", Rook::VERSION
    assert_equal Rook::VERSION, gemspec.version.to_s
  end

  def test_changelog_exists_and_matches_proven_measures
    proven = proven_match_measures
    entry = ReleaseChangelog.new(File.read(CHANGELOG_PATH, encoding: "UTF-8")).top_version_entry
    assert_equal Rook::VERSION, entry.fetch(:version),
                 "top CHANGELOG version must equal Rook::VERSION"
    ReleaseChangelog.validate_entry!(
      entry,
      proven_measures: proven,
      parity_measures: parity_measure_names
    )
  rescue ReleaseChangelog::ValidationError => error
    flunk error.message
  rescue Errno::ENOENT
    flunk "CHANGELOG.md is missing at repository root"
  end

  def test_changelog_rejects_unproven_measure_under_matches_crs
    proven = proven_match_measures
    synthetic = <<~MD
      ## [0.1.0] - 2026-01-01

      ### Matches CRS

      - Poor Glycemic Control

      ### Added

      - Initial release.
    MD
    entry = ReleaseChangelog.parse(synthetic).first
    error = assert_raises(ReleaseChangelog::ValidationError) do
      ReleaseChangelog.validate_entry!(
        entry,
        proven_measures: proven,
        parity_measures: parity_measure_names
      )
    end
    assert_match(/Poor Glycemic Control/, error.message)
    assert(
      error.message.match?(/does not prove/) || error.message.include?("parity-proven measures"),
      error.message
    )
  end

  def test_changelog_ignores_bullets_hidden_in_fences
    proven = proven_match_measures
    skip "fence test only applies when no measures are proven" unless proven.empty?

    synthetic = <<~MD
      ## [0.1.0] - 2026-01-01

      ### Matches CRS

      No measure is listed yet.

      ```
      - Poor Glycemic Control
      ```

      ### Added

      - Packaging checks.
    MD
    entry = ReleaseChangelog.parse(synthetic).first
    ReleaseChangelog.validate_entry!(
      entry,
      proven_measures: proven,
      parity_measures: parity_measure_names
    )
  end
end
