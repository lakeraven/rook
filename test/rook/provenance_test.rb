# frozen_string_literal: true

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
end
