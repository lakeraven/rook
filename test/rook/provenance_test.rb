# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "timeout"
require "test_helper"
require "rook/provenance"

class Rook::ProvenanceTest < Minitest::Test
  FIXED_UTC = Time.utc(2025, 6, 30, 12, 0, 0)

  def build(**kwargs)
    defaults = {
      source_ids: [ "demo-rpms-fhir", "demo-rpms-supplemental" ],
      data_set: "rpms",
      clock: -> { FIXED_UTC },
      env: {},
      git: -> { "a1b2c3d" }
    }
    Rook::Provenance.new(**defaults.merge(kwargs))
  end

  def test_version_is_rook_version
    assert_equal Rook::VERSION, build.version
  end

  def test_generated_at_is_iso8601_utc_from_clock
    assert_equal "2025-06-30T12:00:00Z", build.generated_at
  end

  def test_generated_at_converts_non_utc_time_to_utc
    eastern = Time.new(2025, 6, 30, 8, 0, 0, "-04:00")
    provenance = build(clock: -> { eastern })

    assert_equal "2025-06-30T12:00:00Z", provenance.generated_at
  end

  def test_clock_is_read_once_at_construction
    calls = 0
    clock = lambda {
      calls += 1
      FIXED_UTC
    }
    provenance = build(clock: clock)

    provenance.generated_at
    provenance.to_s
    provenance.to_s

    assert_equal 1, calls
  end

  def test_rook_git_sha_used_when_valid_hex
    provenance = build(env: { "ROOK_GIT_SHA" => "abc1234" }, git: -> { flunk("git runner must not run") })

    assert_equal "abc1234", provenance.git_sha
    assert_includes provenance.to_s, "commit abc1234"
  end

  def test_invalid_rook_git_sha_yields_unknown_and_is_not_echoed
    bad = "not-a-valid-sha!"
    provenance = build(env: { "ROOK_GIT_SHA" => bad }, git: -> { "deadbeef" })

    assert_equal "unknown", provenance.git_sha
    refute_includes provenance.to_s, bad
    assert_includes provenance.to_s, "commit unknown"
  end

  def test_invalid_utf8_rook_git_sha_yields_unknown_without_calling_git
    bad = "\xFF".dup.force_encoding("UTF-8")
    provenance = build(env: { "ROOK_GIT_SHA" => bad }, git: -> { flunk("git runner must not run") })

    assert_equal "unknown", provenance.git_sha
    assert_predicate provenance.to_s, :valid_encoding?
    assert_includes provenance.to_s, "commit unknown"
  end

  def test_invalid_utf8_embedded_in_rook_git_sha_yields_unknown_without_calling_git
    bad = "abc\xFF1234".dup.force_encoding("UTF-8")
    provenance = build(env: { "ROOK_GIT_SHA" => bad }, git: -> { flunk("git runner must not run") })

    assert_equal "unknown", provenance.git_sha
    assert_predicate provenance.to_s, :valid_encoding?
    assert_includes provenance.to_s, "commit unknown"
  end

  def test_git_runner_used_when_env_unset
    provenance = build(env: {}, git: -> { "1a2b3c4" })

    assert_equal "1a2b3c4", provenance.git_sha
  end

  def test_git_runner_errno_enoent_yields_unknown
    provenance = build(env: {}, git: -> { raise Errno::ENOENT, "git" })

    assert_equal "unknown", provenance.git_sha
  end

  def test_git_runner_nil_yields_unknown
    provenance = build(env: {}, git: -> { })

    assert_equal "unknown", provenance.git_sha
  end

  def test_git_runner_non_hex_yields_unknown
    provenance = build(env: {}, git: -> { "not-hex-output" })

    assert_equal "unknown", provenance.git_sha
  end

  def test_empty_source_ids_render_as_unknown
    line = build(source_ids: []).to_s

    assert_match(/source unknown;/, line)
  end

  def test_blank_data_set_renders_as_unknown
    line = build(data_set: "   ").to_s

    assert_match(/data set unknown;/, line)
  end

  def test_to_s_format
    provenance = build(env: { "ROOK_GIT_SHA" => "abc1234" })

    expected = "Provenance: source demo-rpms-fhir, demo-rpms-supplemental; " \
               "data set rpms; Rook #{Rook::VERSION}; commit abc1234; generated 2025-06-30T12:00:00Z"

    assert_equal expected, provenance.to_s
  end

  def test_control_characters_replaced_with_space
    provenance = build(
      source_ids: [ "demo\rx" ],
      data_set: "set\u0001name",
      env: { "ROOK_GIT_SHA" => "abc1234" }
    )
    line = provenance.to_s

    refute_match(/[\x00-\x1f]/, line)
    assert_includes line, "source demo x;"
    assert_includes line, "data set set name;"
  end

  def test_value_and_string_fields_are_frozen
    provenance = build(env: { "ROOK_GIT_SHA" => "abc1234" })

    assert provenance.frozen?
    assert provenance.generated_at.frozen?
    assert provenance.git_sha.frozen?
    assert provenance.version.frozen?
    assert provenance.to_s.frozen?
  end

  def test_frozen_clock_time_is_not_mutated
    t = Time.new(2025, 6, 30, 8, 0, 0, "-04:00").freeze
    provenance = build(clock: -> { t })

    assert_equal "2025-06-30T12:00:00Z", provenance.generated_at
    assert_equal(-14_400, t.utc_offset)
  end

  def test_require_provenance_alone_is_self_contained
    lib = File.expand_path("../../lib", __dir__)
    script = "require \"rook/provenance\"; " \
             "puts Rook::Provenance.new(source_ids: [], data_set: nil, " \
             'env: {"ROOK_GIT_SHA" => "abcd"}).to_s'
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I#{lib}", "-e", script)

    assert_predicate status, :success?, -> { "stderr: #{stderr}" }
    assert_match(/\AProvenance:/, stdout.lines.first.chomp)
  end

  def test_semicolon_in_field_does_not_forge_extra_fields
    line = build(
      data_set: "x; Rook 9.9; commit feedface",
      env: { "ROOK_GIT_SHA" => "abc1234" }
    ).to_s

    refute_includes line, "; Rook 9.9;"
    refute_includes line, "; commit feedface"
    assert_equal 4, line.scan("; ").length
    assert_equal 5, line.split("; ").length
    assert_includes line, "data set x, Rook 9.9, commit feedface;"
  end

  def test_format_and_separator_characters_replaced_with_space
    exotic = "\u2028\u2029\u0085\u200E\u202Ea"
    line = build(source_ids: [ "demo#{exotic}tail" ], data_set: "rpms").to_s

    assert_predicate line, :valid_encoding?
    refute_match(/[\u2028\u2029\u0085\u200E\u202E]/, line)
    assert_includes line, "demo"
    assert_includes line, "tail"
  end

  def test_invalid_utf8_in_source_id_does_not_raise
    bad = "demo\xFFx".dup.force_encoding("UTF-8")
    line = build(source_ids: [ bad ]).to_s

    assert_predicate line, :valid_encoding?
    assert_includes line, "demo"
  end

  def test_git_sha_at_returns_short_head_at_repository_root
    Dir.mktmpdir do |dir|
      init_git_repo(dir)
      expected = git_short_head(dir)

      sha = Rook::Provenance.git_sha_at(dir)

      assert_equal expected, sha
    end
  end

  def test_git_sha_at_nil_for_subdirectory_of_another_repository
    Dir.mktmpdir do |outer|
      init_git_repo(outer)
      nested = File.join(outer, "vendor", "rook")
      FileUtils.mkdir_p(nested)

      sha = Rook::Provenance.git_sha_at(nested)

      assert_nil sha
    end
  end

  def test_git_sha_at_nil_when_not_in_repository
    Dir.mktmpdir do |dir|
      sha = Rook::Provenance.git_sha_at(dir)

      assert_nil sha
    end
  end

  def test_git_sha_at_ignores_process_git_environment
    Dir.mktmpdir do |repo_root|
      init_git_repo(repo_root)
      expected = git_short_head(repo_root)

      Dir.mktmpdir do |other_root|
        init_git_repo(other_root)
        other_git_dir = File.join(other_root, ".git")
        saved = {
          "GIT_DIR" => ENV["GIT_DIR"],
          "GIT_WORK_TREE" => ENV["GIT_WORK_TREE"],
          "GIT_INDEX_FILE" => ENV["GIT_INDEX_FILE"],
          "GIT_CEILING_DIRECTORIES" => ENV["GIT_CEILING_DIRECTORIES"]
        }
        begin
          ENV["GIT_DIR"] = other_git_dir
          ENV["GIT_WORK_TREE"] = other_root
          ENV["GIT_INDEX_FILE"] = File.join(other_git_dir, "index")
          ENV["GIT_CEILING_DIRECTORIES"] = File.dirname(other_root)

          sha = Rook::Provenance.git_sha_at(repo_root)

          assert_equal expected, sha
        ensure
          saved.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
        end
      end
    end
  end

  def test_git_sha_at_returns_nil_quickly_when_git_hangs
    Dir.mktmpdir do |bin_dir|
      fake_git = File.join(bin_dir, "git")
      File.write(fake_git, <<~SHELL)
        #!/bin/sh
        sleep 30
        exit 0
      SHELL
      File.chmod(0o755, fake_git)

      saved_path = ENV.fetch("PATH", nil)
      begin
        ENV["PATH"] = "#{bin_dir}:#{saved_path}"

        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        Timeout.timeout(10) do
          Dir.mktmpdir do |dir|
            assert_nil Rook::Provenance.git_sha_at(dir)
          end
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start

        assert_operator elapsed, :<, 10
      ensure
        ENV["PATH"] = saved_path
      end
    end
  end

  def test_default_git_runner_uses_git_sha_at_gem_root
    gem_root = File.realpath(File.expand_path("../..", __dir__))
    expected = Rook::Provenance.git_sha_at(gem_root)
    skip "gem root is not a git checkout" if expected.nil?

    provenance = Rook::Provenance.new(
      source_ids: [],
      data_set: nil,
      clock: -> { FIXED_UTC },
      env: {}
    )

    assert_equal expected, provenance.git_sha
  end

  private

  def init_git_repo(dir)
    unless system("git", "init", "-q", chdir: dir)
      flunk("git init failed (sandbox may block git)")
    end
    system(
      "git", "-c", "user.email=a@example.test", "-c", "user.name=a",
      "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false",
      "commit", "-q", "--allow-empty", "-m", "x",
      chdir: dir
    ) || flunk("git commit failed")
  end

  def git_short_head(dir)
    stdout, status = Open3.capture2("git", "rev-parse", "--short", "HEAD", chdir: dir)
    status.success? ? stdout.strip : nil
  end
end
