# frozen_string_literal: true

require "open3"
require "rook/version"

module Rook
  # Frozen note of where a rendered report came from. Built once so text and
  # HTML share the same clock reading and commit.
  class Provenance
    SHA_PATTERN = /\A[0-9a-f]{4,40}\z/i
    UNKNOWN = "unknown"

    # Stdout of `git rev-parse --short HEAD` at the gem root, or nil when git
    # fails. A missing git binary raises Errno::ENOENT for the resolver.
    READ_GIT_SHA = lambda do
      root = File.expand_path("../..", __dir__)
      stdout, _stderr, status = Open3.capture3(
        "git", "rev-parse", "--short", "HEAD", chdir: root
      )
      status.success? ? stdout : nil
    end
    private_constant :SHA_PATTERN, :UNKNOWN, :READ_GIT_SHA

    attr_reader :generated_at, :version, :git_sha

    def initialize(source_ids:, data_set:, clock: -> { Time.now }, env: ENV, git: READ_GIT_SHA)
      @generated_at = clock.call.utc.iso8601.freeze
      @version = Rook::VERSION
      @git_sha = resolve_git_sha(env, git)
      @line = format_line(source_ids, data_set).freeze
      freeze
    end

    def to_s
      @line
    end

    private

    def resolve_git_sha(env, git)
      raw = env["ROOK_GIT_SHA"]
      return runner_sha(git) if raw.nil? || raw == ""
      return raw.dup.freeze if raw.is_a?(String) && raw.match?(SHA_PATTERN)

      UNKNOWN
    end

    def runner_sha(git)
      result = git.call
      return UNKNOWN unless result.is_a?(String)

      stripped = result.strip
      return UNKNOWN unless stripped.match?(SHA_PATTERN)

      stripped.dup.freeze
    rescue StandardError
      UNKNOWN
    end

    def format_line(source_ids, data_set)
      "Provenance: source #{source_text(source_ids)}; data set #{field_text(data_set)}; " \
        "Rook #{field_text(@version)}; commit #{field_text(@git_sha)}; " \
        "generated #{field_text(@generated_at)}"
    end

    def source_text(source_ids)
      joined = Array(source_ids).map { |id| scrub(id) }.join(", ")
      joined.strip.empty? ? UNKNOWN : joined
    end

    def field_text(value)
      return UNKNOWN if value.nil?

      text = scrub(value)
      text.strip.empty? ? UNKNOWN : text
    end

    def scrub(value)
      value.to_s.gsub(/[[:cntrl:]]+/, " ")
    end
  end
end
