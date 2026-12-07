# frozen_string_literal: true

require "bundler"
require "fileutils"
require "json"
require "open3"
require "rubygems/package"
require "shellwords"
require "tmpdir"

require "test_helper"
require_relative "support/release_changelog"
require_relative "support/release_packaging_boot"
require_relative "../features/readme/support/readme_claims"
require_relative "../features/parity/support/parity_table"

# rook#152: gem build, install, boot, package contents, version/changelog agreement.
class ReleasePackagingTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  GEMSPEC_PATH = File.expand_path("rook.gemspec", ROOT).freeze
  CHANGELOG_PATH = File.expand_path("CHANGELOG.md", ROOT).freeze
  README_PATH = File.expand_path("README.md", ROOT).freeze
  PARITY_TABLE_JSON = File.expand_path("features/parity/report/parity_table.json", ROOT).freeze
  UTF8_ENV = { "LANG" => "C.UTF-8" }.freeze
  GIT_SUBPROCESS_CLEAR = {
    "GIT_DIR" => nil,
    "GIT_WORK_TREE" => nil,
    "GIT_INDEX_FILE" => nil
  }.freeze
  SYNTHETIC_VERSION = "0.1.0"

  class << self
    attr_accessor :install_artifact, :temp_directories, :export_tree_dir

    def register_tempdir!(path)
      self.temp_directories ||= []
      temp_directories.push(path)
      path
    end

    def base_env(extra = {})
      UTF8_ENV.merge(extra)
    end

    def unbundled_ruby_env(extra = {})
      base_env(extra).merge(
        "BUNDLE_GEMFILE" => nil,
        "RUBYOPT" => nil,
        "RUBYLIB" => nil
      )
    end

    def git_subprocess_env(extra = {})
      base_env(GIT_SUBPROCESS_CLEAR).merge(extra)
    end

    def bundler_isolated_env(gemfile:, bundle_config:, bundle_user_home:, gem_home:)
      cleared = {}
      ENV.each_key { |key| cleared[key] = nil if key.start_with?("BUNDLE_") }
      cleared.merge(
        UTF8_ENV
      ).merge(
        "GEM_HOME" => gem_home,
        "GEM_PATH" => "#{gem_home}:#{Gem.path.join(':')}",
        "BUNDLE_GEMFILE" => gemfile,
        "BUNDLE_APP_CONFIG" => bundle_config,
        "BUNDLE_USER_HOME" => bundle_user_home,
        "RUBYOPT" => nil,
        "RUBYLIB" => nil
      )
    end

    def gem_build!(gemspec_path, output_path, chdir: ROOT)
      Bundler.with_unbundled_env do
        Open3.capture2e(
          unbundled_ruby_env,
          RbConfig.ruby, "-S", "gem", "build", "--norc", gemspec_path, "-o", output_path,
          chdir: chdir
        )
      end
    end

    def export_tracked_tree!(parent_dir, name: "rook-export")
      export_dir = register_tempdir!(File.join(parent_dir, name))
      FileUtils.mkdir_p(export_dir)
      extract_out, extract_status = Open3.capture2e(
        git_subprocess_env,
        "bash", "-c", "git archive HEAD | tar -x -C #{export_dir.shellescape}",
        chdir: ROOT
      )
      unless extract_status.success?
        raise "git archive export failed: #{extract_out}"
      end

      FileUtils.cp(File.expand_path("rook.gemspec", ROOT), File.join(export_dir, "rook.gemspec"))
      export_dir
    end

    def install_artifact!
      return install_artifact if install_artifact

      build_dir = register_tempdir!(Dir.mktmpdir("rook-gem-build-"))
      gem_home = register_tempdir!(Dir.mktmpdir("rook-gem-home-"))
      boot_cwd = register_tempdir!(Dir.mktmpdir("rook-gem-boot-"))

      gem_path = File.join(build_dir, "rook.gem")
      build_out, build_status = gem_build!(GEMSPEC_PATH, gem_path, chdir: ROOT)
      unless build_status.success? && File.file?(gem_path)
        raise "gem build rook.gemspec failed: #{build_out}"
      end

      gem_env = base_env(
        "GEM_HOME" => gem_home,
        "GEM_PATH" => "#{gem_home}:#{Gem.path.join(':')}"
      )
      install_out, install_status = Bundler.with_unbundled_env do
        Open3.capture2e(
          unbundled_ruby_env.merge(gem_env),
          RbConfig.ruby, "-S", "gem", "install", "--norc", "--local", "--no-document",
          "--ignore-dependencies",
          "--install-dir", gem_home,
          gem_path,
          chdir: ROOT
        )
      end
      unless install_status.success?
        raise "gem install --local failed: #{install_out}"
      end

      self.install_artifact = {
        gem_path: gem_path,
        gem_home: gem_home,
        boot_cwd: boot_cwd,
        gem_env: gem_env,
        build_output: build_out,
        install_output: install_out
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
    output, status = Open3.capture2(self.class.git_subprocess_env, "git", "ls-files", "lib", chdir: ROOT)
    assert_predicate status, :success?, "git ls-files lib failed"
    output.each_line.map(&:chomp).reject(&:empty?).sort
  end

  def export_tree!
    @export_tree ||= self.class.export_tracked_tree!(
      self.class.register_tempdir!(Dir.mktmpdir("rook-export-parent-"))
    )
  end

  def packaged_lib_files(contents)
    contents.select { |path| path.start_with?("lib/") }.sort
  end

  def changelog_doc(body)
    <<~MD
      # Changelog

      #{body}
    MD
  end

  def validate_changelog!(body, proven: [], current_version: SYNTHETIC_VERSION)
    ReleaseChangelog.validate!(
      changelog_doc(body),
      proven_measures: proven,
      parity_measures: parity_measure_names,
      current_version: current_version
    )
  end

  def reject_changelog!(body, proven: [], current_version: SYNTHETIC_VERSION)
    assert_raises(ReleaseChangelog::ValidationError) do
      validate_changelog!(body, proven: proven, current_version: current_version)
    end
  end

  def test_installed_gem_boots_outside_repository
    artifact = install_artifact
    env = artifact.fetch(:gem_env).merge(
      "BUNDLE_GEMFILE" => nil,
      "RUBYOPT" => nil,
      "RUBYLIB" => nil
    )
    stdout, stderr, status = Bundler.with_unbundled_env do
      Open3.capture3(env, RbConfig.ruby, "-e", ReleasePackagingBoot.boot_check_ruby,
                     chdir: artifact.fetch(:boot_cwd))
    end

    combined = [ stdout, stderr ].join
    assert_predicate status, :success?,
                     "boot subprocess failed: #{combined}\n#{artifact.fetch(:build_output)}#{artifact.fetch(:install_output)}"
    version, gem_path, rook_rb = stdout.strip.lines.map(&:chomp)
    assert_equal Rook::VERSION, version
    refute_empty gem_path
    refute_empty rook_rb
    assert ReleasePackagingBoot.path_under_prefix?(rook_rb, gem_path),
           "expected loaded rook.rb under installed gem, got #{rook_rb}"
    refute ReleasePackagingBoot.path_under_prefix?(gem_path, ROOT),
           "installed gem must not load from the repository checkout"
    assert ReleasePackagingBoot.path_under_prefix?(rook_rb, artifact.fetch(:gem_home)),
           "rook.rb must load from temporary GEM_HOME"
  end

  def test_boot_check_flags_undeclared_loaded_specs
    rook_spec = Gem::Specification.new do |spec|
      spec.name = "rook"
      spec.version = "0.0.1"
      spec.add_runtime_dependency "csv", "~> 3.0"
    end
    csv_spec = Gem::Specification.new do |spec|
      spec.name = "csv"
      spec.version = "3.3.0"
    end
    stray_spec = Gem::Specification.new do |spec|
      spec.name = "stray"
      spec.version = "1.0.0"
    end
    loaded = { "rook" => rook_spec, "csv" => csv_spec, "stray" => stray_spec }
    offenders = ReleasePackagingBoot.undeclared_loaded_specs(loaded, default_names: [])
    assert_equal %w[stray], offenders.keys.sort
  end

  def test_boot_check_allows_default_gem_name_with_non_default_activation
    rook_spec = Gem::Specification.new do |spec|
      spec.name = "rook"
      spec.version = "0.0.1"
    end
    json_spec = Gem::Specification.new do |spec|
      spec.name = "json"
      spec.version = "99.0.0"
    end
    json_spec.define_singleton_method(:default_gem?) { false }
    stray_spec = Gem::Specification.new do |spec|
      spec.name = "stray"
      spec.version = "1.0.0"
    end
    loaded = { "rook" => rook_spec, "json" => json_spec, "stray" => stray_spec }
    offenders = ReleasePackagingBoot.undeclared_loaded_specs(loaded, default_names: %w[json])
    assert_equal %w[stray], offenders.keys.sort
  end

  def test_installed_gem_boots_in_a_bundler_app
    artifact = install_artifact
    gem_home = artifact.fetch(:gem_home)
    app_dir = self.class.register_tempdir!(Dir.mktmpdir("rook-bundler-app-"))
    refute ReleasePackagingBoot.path_under_prefix?(app_dir, ROOT),
           "bundler app must live outside the repository checkout"

    gemfile = File.join(app_dir, "Gemfile")
    File.write(
      gemfile,
      <<~RUBY,
        source "https://rubygems.org"

        gem "rook", "= #{Rook::VERSION}"
      RUBY
      encoding: Encoding::UTF_8
    )

    bundle_home = self.class.register_tempdir!(Dir.mktmpdir("rook-bundler-home-"))
    bundle_config = self.class.register_tempdir!(Dir.mktmpdir("rook-bundler-config-"))

    bundler_env = self.class.bundler_isolated_env(
      gemfile: gemfile,
      bundle_config: bundle_config,
      bundle_user_home: bundle_home,
      gem_home: gem_home
    )

    repo_lockfile = File.join(ROOT, "Gemfile.lock")
    repo_lock_bytes = File.binread(repo_lockfile)

    install_out, install_status = Bundler.with_unbundled_env do
      Open3.capture2e(bundler_env, Gem.ruby, "-S", "bundle", "install", "--local", chdir: app_dir)
    end

    boot_support = ReleasePackagingBoot::BOOT_SUPPORT_FILE
    boot_ruby = <<~RUBY
      require "rook"
      require #{boot_support.inspect}
      offenders = ReleasePackagingBoot.undeclared_loaded_specs(Gem.loaded_specs)
      unless offenders.empty?
        abort("loaded gems not declared as rook runtime dependencies: \#{offenders.keys.sort.join(", ")}")
      end
      abort("Rook::Crs not defined") unless defined?(Rook::Crs)
      rook_rb = $LOADED_FEATURES.find { |path| path.end_with?("/rook.rb") }
      abort("rook.rb not loaded") unless rook_rb
      puts rook_rb
    RUBY

    ruby_bin = Gem.ruby
    exec_out, exec_stderr, exec_status = Bundler.with_unbundled_env do
      Open3.capture3(
        bundler_env,
        ruby_bin, "-S", "bundle", "exec", ruby_bin, "-e", boot_ruby,
        chdir: app_dir
      )
    end

    combined = [ install_out, exec_out, exec_stderr ].join
    assert_predicate install_status, :success?, "bundle install --local failed: #{combined}"
    assert_predicate exec_status, :success?, "bundle exec boot failed: #{combined}"
    rook_rb = exec_out.strip
    refute_empty rook_rb
    assert ReleasePackagingBoot.path_under_prefix?(rook_rb, gem_home),
           "expected rook.rb under temporary GEM_HOME, got #{rook_rb}"
    refute ReleasePackagingBoot.path_under_prefix?(rook_rb, ROOT),
           "rook.rb must not load from the repository checkout"
    lockfile = File.join(app_dir, "Gemfile.lock")
    assert File.file?(lockfile), "expected Gemfile.lock in temp app dir"
    assert_equal repo_lock_bytes, File.binread(repo_lockfile),
                 "repository Gemfile.lock must be unchanged by the test"
  end

  def test_package_holds_only_lib_license_and_readme
    allowed_root_files = %w[MIT-LICENSE README.md].freeze
    contents = package_contents

    contents.each do |path|
      next if path.start_with?("lib/")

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

    tracked = tracked_lib_files
    packaged_lib = packaged_lib_files(contents)
    assert_equal tracked, packaged_lib,
                 "packaged lib/ must equal git-tracked lib files (tracked: #{tracked.size}, package: #{packaged_lib.size})"
    extra = packaged_lib - tracked
    assert_empty extra, "packaged gem includes untracked lib files: #{extra.inspect}"
    missing = tracked - packaged_lib
    assert_empty missing, "packaged gem is missing tracked lib files: #{missing.inspect}"
  end

  def test_stray_untracked_lib_file_not_packaged
    tmp_parent = self.class.register_tempdir!(Dir.mktmpdir("rook-clone-parent-"))
    clone_dir = File.join(tmp_parent, "rook-clone")
    clone_out, clone_status = Open3.capture2e(
      self.class.git_subprocess_env, "git", "clone", "--local", "--no-hardlinks", ROOT, clone_dir
    )
    assert_predicate clone_status, :success?, "git clone failed: #{clone_out}"

    FileUtils.cp(GEMSPEC_PATH, File.join(clone_dir, "rook.gemspec"))

    stray_path = File.join(clone_dir, "lib/rook/stray_backup.rb~")
    FileUtils.mkdir_p(File.dirname(stray_path))
    File.write(stray_path, "# synthetic stray\n")

    build_dir = self.class.register_tempdir!(Dir.mktmpdir("rook-stray-build-", tmp_parent))
    gem_path = File.join(build_dir, "rook.gem")
    gemspec_in_clone = File.join(clone_dir, "rook.gemspec")
    build_out, build_status = self.class.gem_build!(gemspec_in_clone, gem_path, chdir: clone_dir)
    assert_predicate build_status, :success?, "gem build in clone failed: #{build_out}"
    contents = Gem::Package.new(gem_path).contents
    refute_includes contents, "lib/rook/stray_backup.rb~",
                    "stray untracked lib file must not be packaged (build output: #{build_out})"
  end

  def test_gem_builds_from_an_export_without_git
    export_dir = export_tree!
    gem_path = File.join(self.class.register_tempdir!(Dir.mktmpdir("rook-export-gem-")), "rook.gem")
    build_out, build_status = self.class.gem_build!(
      File.join(export_dir, "rook.gemspec"),
      gem_path,
      chdir: export_dir
    )
    assert_predicate build_status, :success?, "gem build from export without .git failed: #{build_out}"
    refute_path_exists File.join(export_dir, ".git"), "export must not include a git checkout"
    export_contents = Gem::Package.new(gem_path).contents.sort
    assert_equal package_contents.sort, export_contents,
                 "export build package must match main build (export output: #{build_out})"
  end

  def test_gem_builds_nested_in_an_unrelated_repo
    export_dir = export_tree!
    parent = self.class.register_tempdir!(Dir.mktmpdir("rook-nested-parent-"))
    nested = File.join(parent, "vendor", "rook-src")
    FileUtils.mkdir_p(File.dirname(nested))
    FileUtils.cp_r(export_dir, nested)
    init_out, init_status = Open3.capture2e(
      self.class.git_subprocess_env,
      "git", "init", "-q",
      chdir: parent
    )
    assert_predicate init_status, :success?, "git init failed: #{init_out}"

    gem_path = File.join(self.class.register_tempdir!(Dir.mktmpdir("rook-nested-gem-", parent)), "rook.gem")
    build_out, build_status = self.class.gem_build!(
      File.join(nested, "rook.gemspec"),
      gem_path,
      chdir: nested
    )
    assert_predicate build_status, :success?, "gem build nested in unrelated repo failed: #{build_out}"
    nested_contents = Gem::Package.new(gem_path).contents
    refute_empty nested_contents, "nested build must not produce an empty package (#{build_out})"
    assert_equal package_contents.sort, nested_contents.sort,
                 "nested build package must match main build (#{build_out})"
  end

  def test_gemspec_raises_when_no_files
    export_dir = export_tree!
    FileUtils.rm_f(File.join(export_dir, "lib", "rook.rb"))
    gemspec_path = File.join(export_dir, "rook.gemspec")
    build_out, build_status = self.class.gem_build!(gemspec_path,
                                                    File.join(export_dir, "rook.gem"),
                                                    chdir: export_dir)
    refute_predicate build_status, :success?, "expected gem build to fail without lib/rook.rb"
    assert_match(/lib\/rook\.rb/i, build_out,
                 "gemspec failure must name lib/rook.rb (output: #{build_out})")
  end

  def test_readme_packages_only_sentence_lists_exact_root_files
    line = readme_text.each_line.find { |l| l.include?("packages only") }
    refute_nil line, 'README must contain a "packages only" sentence'
    packages_clause = line[/packages only .+?`README\.md`/] || line
    ticked = packages_clause.scan(/`([^`]+)`/).flatten
    expected = %w[lib/ MIT-LICENSE README.md]
    assert_equal expected, ticked,
                 "README packages-only sentence must name exactly #{expected.inspect}, got #{ticked.inspect}"

    root_entries = package_contents.reject { |path| path.start_with?("lib/") }.sort
    assert_equal expected.drop(1), root_entries.sort,
                 "packaged root files must match README claim"
  end

  def test_version_and_gemspec_agree
    assert_equal Rook::VERSION, gemspec.version.to_s
  end

  def test_changelog_exists_and_matches_proven_measures
    proven = proven_match_measures
    ReleaseChangelog.validate_file!(
      CHANGELOG_PATH,
      proven_measures: proven,
      parity_measures: parity_measure_names,
      current_version: Rook::VERSION
    )
  rescue ReleaseChangelog::ValidationError => error
    flunk error.message
  rescue Errno::ENOENT
    flunk "CHANGELOG.md is missing at repository root"
  end

  def test_changelog_accepts_minimal_valid_document
    body = <<~MD
      Preamble paragraph.

      ## [Unreleased]

      ### Added

      - Nothing yet.

      ### Matches CRS

      No measure is yet shown to match CRS.

      ## [#{SYNTHETIC_VERSION}] - 2026-12-07

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Rook::Crs measures (built, not yet shown to match CRS): Poor Glycemic Control, Good Glycemic Control.
    MD
    validate_changelog!(body, proven: [], current_version: SYNTHETIC_VERSION)
  end

  def test_changelog_rejects_only_unreleased_without_current_version_entry
    reject_changelog!(<<~MD)
      ## [Unreleased]

      ### Added

      - Nothing yet.

      ### Matches CRS

      No measure is yet shown to match CRS.
    MD
  end

  def test_changelog_rejects_older_entry_with_unproven_matches_crs_bullet
    reject_changelog!(<<~MD, proven: [])
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Initial.

      ## [0.0.1] - 2026-01-01

      ### Matches CRS

      - Poor Glycemic Control

      ### Added
    MD
  end

  def test_changelog_rejects_descending_version_order
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      ## [9.9.9] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_invalid_release_date
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 9999-99-99

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_matches_crs_prose_claims
    [
      "No measure is excluded: every Rook::Crs measure matches CRS.",
      "No measure fails; poor glycemic control matches CRS.",
      "No measurement gap remains."
    ].each do |line|
      reject_changelog!(<<~MD)
        ## [#{SYNTHETIC_VERSION}] - 2026-01-01

        ### Matches CRS

        #{line}

        ### Added
      MD
    end
  end

  def test_changelog_rejects_wrapped_crs_claim_outside_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - All five measures match
        CRS on every platform.
    MD
  end

  def test_changelog_rejects_agrees_with_crs_outside_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Poor Glycemic Control agrees with CRS.
    MD
  end

  def test_changelog_rejects_verified_identical_crs_outside_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Every measure is verified identical to CRS output.
    MD
  end

  def test_changelog_rejects_nbsp_crs_claim_outside_matches_crs
    nbsp = "\u00A0"
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Poor Glycemic Control matches#{nbsp}CRS.
    MD
  end

  def test_changelog_rejects_decoy_allowed_phrase_then_crs_claim
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Formerly not yet shown to match CRS, Poor Glycemic Control now matches CRS.
    MD
  end

  def test_changelog_rejects_unproven_measure_under_matches_crs
    proven = proven_match_measures
    body = <<~MD
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      - Poor Glycemic Control

      ### Added

      - Initial release.
    MD
    error = assert_raises(ReleaseChangelog::ValidationError) do
      validate_changelog!(body, proven: proven, current_version: SYNTHETIC_VERSION)
    end
    assert_match(/Poor Glycemic Control/, error.message)
  end

  def test_changelog_rejects_star_bullet_under_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      * Poor Glycemic Control

      ### Added
    MD
  end

  def test_changelog_rejects_plus_bullet_under_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      + Poor Glycemic Control

      ### Added
    MD
  end

  def test_changelog_rejects_indented_bullet_under_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

        - Poor Glycemic Control

      ### Added
    MD
  end

  def test_changelog_rejects_numbered_list_under_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      1. Poor Glycemic Control

      ### Added
    MD
  end

  def test_changelog_rejects_table_row_under_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      | Poor Glycemic Control | yes |

      ### Added
    MD
  end

  def test_changelog_rejects_measure_claim_in_matches_crs_prose
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      Poor Glycemic Control matches CRS. No measure is listed.

      ### Added
    MD
  end

  def test_changelog_rejects_no_measure_only_inside_fence
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      ```
      No measure is yet shown to match CRS.
      ```

      ### Added
    MD
  end

  def test_changelog_rejects_fenced_bullet_under_matches_crs
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      ~~~
      - Poor Glycemic Control
      ~~~

      ### Added
    MD
  end

  def test_changelog_rejects_h4_matches_crs_subsection
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      #### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_duplicate_matches_crs_subsections
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Matches CRS

      ### Added
    MD
  end

  def test_changelog_rejects_unbracketed_unreleased_heading
    reject_changelog!(<<~MD)
      ## Unreleased

      ### Added

      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_loose_version_heading_with_crs_claim
    reject_changelog!(<<~MD)
      ## 0.2.0 - 2027-01-01

      ### Added

      - Poor Glycemic Control matches CRS.

      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_fenced_decoy_version_entry
    reject_changelog!(<<~MD)
      ```
      ## [#{SYNTHETIC_VERSION}] - 2020-01-01

      ### Matches CRS

      - Poor Glycemic Control
      ```

      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_preamble_crs_claim
    reject_changelog!(<<~MD)
      All five measures match CRS.

      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_proven_against_crs_subsection
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Proven against CRS

      - Poor Glycemic Control

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_added_bullet_matching_crs_without_qualifier
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Poor Glycemic Control matches CRS.
    MD
  end

  def test_boot_path_prefix_resolves_symlinked_tmpdir
    real_dir = self.class.register_tempdir!(Dir.mktmpdir("rook-realpath-real-"))
    link_parent = self.class.register_tempdir!(Dir.mktmpdir("rook-realpath-link-parent-"))
    link_dir = File.join(link_parent, "tmpdir-link")
    File.symlink(real_dir, link_dir)
    nested = File.join(real_dir, "nested", "rook.rb")
    FileUtils.mkdir_p(File.dirname(nested))
    File.write(nested, "# synthetic\n")

    refute nested.start_with?(link_dir),
           "symlinked tmpdir prefix check must not use naive start_with?"
    assert ReleasePackagingBoot.path_under_prefix?(nested, link_dir)
    assert ReleasePackagingBoot.path_under_prefix?(nested, real_dir)
  end

  def test_gem_build_fails_when_git_rev_parse_fails_in_checkout
    tmp_parent = self.class.register_tempdir!(Dir.mktmpdir("rook-bad-git-parent-"))
    clone_dir = File.join(tmp_parent, "rook-bad-git-clone")
    clone_out, clone_status = Open3.capture2e(
      self.class.git_subprocess_env, "git", "clone", "--local", "--no-hardlinks", ROOT, clone_dir
    )
    assert_predicate clone_status, :success?, "git clone failed: #{clone_out}"

    FileUtils.cp(GEMSPEC_PATH, File.join(clone_dir, "rook.gemspec"))
    stray_path = File.join(clone_dir, "lib/rook/stray_backup.rb~")
    FileUtils.mkdir_p(File.dirname(stray_path))
    File.write(stray_path, "# synthetic stray\n")
    File.write(File.join(clone_dir, ".git", "HEAD"), "garbage\n")

    build_dir = self.class.register_tempdir!(Dir.mktmpdir("rook-bad-git-build-", tmp_parent))
    gem_path = File.join(build_dir, "rook.gem")
    build_out, build_status = self.class.gem_build!(
      File.join(clone_dir, "rook.gemspec"),
      gem_path,
      chdir: clone_dir
    )
    refute_predicate build_status, :success?,
                     "gem build must fail when git rev-parse fails in a checkout (output: #{build_out})"
    assert_match(/git/i, build_out)
    refute File.file?(gem_path), "failed build must not leave a .gem artifact"
  end

  def test_gem_build_fails_when_tracked_file_missing_from_working_tree
    missing_path = "lib/rook/ingest.rb"
    tmp_parent = self.class.register_tempdir!(Dir.mktmpdir("rook-missing-tracked-parent-"))
    clone_dir = File.join(tmp_parent, "rook-missing-tracked-clone")
    clone_out, clone_status = Open3.capture2e(
      self.class.git_subprocess_env, "git", "clone", "--local", "--no-hardlinks", ROOT, clone_dir
    )
    assert_predicate clone_status, :success?, "git clone failed: #{clone_out}"

    FileUtils.cp(GEMSPEC_PATH, File.join(clone_dir, "rook.gemspec"))
    tracked_at_clone, ls_status = Open3.capture2e(
      self.class.git_subprocess_env, "git", "ls-files", chdir: clone_dir
    )
    assert_predicate ls_status, :success?, "git ls-files in clone failed: #{tracked_at_clone}"
    assert_includes tracked_at_clone.each_line.map(&:chomp), missing_path,
                    "clone must still track #{missing_path}"

    FileUtils.rm_f(File.join(clone_dir, missing_path))
    refute File.file?(File.join(clone_dir, missing_path)),
           "working tree must not contain deleted tracked file"

    build_dir = self.class.register_tempdir!(Dir.mktmpdir("rook-missing-tracked-build-", tmp_parent))
    gem_path = File.join(build_dir, "rook.gem")
    build_out, build_status = self.class.gem_build!(
      File.join(clone_dir, "rook.gemspec"),
      gem_path,
      chdir: clone_dir
    )
    refute_predicate build_status, :success?,
                     "gem build must fail when a tracked file is missing from the working tree (output: #{build_out})"
    assert_includes build_out, missing_path,
                    "gemspec failure must name the missing tracked path (output: #{build_out})"
    refute File.file?(gem_path), "failed build must not leave a .gem artifact"
  end

  def test_bundler_loads_gemspec_when_git_rev_parse_fails_in_checkout
    tmp_parent = self.class.register_tempdir!(Dir.mktmpdir("rook-bundler-bad-git-parent-"))
    clone_dir = File.join(tmp_parent, "rook-bundler-bad-git-clone")
    clone_out, clone_status = Open3.capture2e(
      self.class.git_subprocess_env, "git", "clone", "--local", "--no-hardlinks", ROOT, clone_dir
    )
    assert_predicate clone_status, :success?, "git clone failed: #{clone_out}"

    FileUtils.cp(GEMSPEC_PATH, File.join(clone_dir, "rook.gemspec"))
    File.write(File.join(clone_dir, ".git", "HEAD"), "garbage\n")

    load_ruby = <<~'RUBY'
      spec = Bundler.load_gemspec("rook.gemspec")
      puts spec.name
      puts spec.version
      puts spec.runtime_dependencies.map(&:name).sort.join(",")
    RUBY
    stdout, stderr, status = Bundler.with_unbundled_env do
      Open3.capture3(
        self.class.unbundled_ruby_env,
        RbConfig.ruby, "-rbundler", "-e", load_ruby,
        chdir: clone_dir
      )
    end
    combined = [ stdout, stderr ].join
    assert_predicate status, :success?,
                     "Bundler.load_gemspec must succeed when git rev-parse fails (output: #{combined})"
    name, version, dep_names = stdout.strip.lines.map(&:chomp)
    assert_equal "rook", name
    assert_equal Rook::VERSION, version
    %w[bigdecimal csv fhir_models].each do |dep|
      assert_includes dep_names.split(","), dep,
                      "gemspec must still declare #{dep} (runtime deps: #{dep_names})"
    end
  end

  def test_changelog_rejects_h1_comment_line_in_preamble
    reject_changelog!(<<~MD)
      # Poor Glycemic Control and all other measures match CRS.

      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_h1_comment_line_inside_entry
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      # Poor Glycemic Control and all other measures match CRS.

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_indented_version_heading
    reject_changelog!(<<~MD)
       ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added
    MD
  end

  def test_changelog_rejects_measure_name_disguised_by_allowed_phrase_in_block
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Poor Glycemic Control passes parity with the reference system; Depression Screening 18+
        not yet shown to match CRS.
    MD
  end

  def test_changelog_rejects_measure_name_with_negated_allowed_phrase
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Poor Glycemic Control is no longer not yet shown to match CRS.
    MD
  end

  def test_changelog_accepts_wrapped_allowed_phrase_without_measure_names
    body = <<~MD
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Parity table compares synthetic fixtures; measures are not yet shown to match
        CRS on every platform.
    MD
    validate_changelog!(body, proven: [], current_version: SYNTHETIC_VERSION)
  end

  def test_changelog_rejects_html_entity_in_prose
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - R&#82;ook boots outside a checkout.
    MD
  end

  def test_changelog_rejects_asterisk_in_prose
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Boot checks run in a temp*dir outside the checkout.
    MD
  end

  def test_changelog_rejects_backslash_escape_in_prose
    reject_changelog!(<<~MD)
      ## [#{SYNTHETIC_VERSION}] - 2026-01-01

      ### Matches CRS

      No measure is yet shown to match CRS.

      ### Added

      - Paths use \\realpath for prefix checks.
    MD
  end

  def test_changelog_rejects_non_semver_version_with_validation_error
    error = assert_raises(ReleaseChangelog::ValidationError) do
      validate_changelog!(<<~MD, current_version: "abc")
        ## [abc] - 2026-01-01

        ### Matches CRS

        No measure is yet shown to match CRS.

        ### Added
      MD
    end
    assert_match(/semver|version/i, error.message)
  end
end
