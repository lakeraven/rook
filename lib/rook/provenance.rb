# frozen_string_literal: true

require "open3"
require "time"
require "rook/version"

module Rook
  # Frozen note of where a rendered report came from. Built once so text and
  # HTML share the same clock reading and commit.
  class Provenance
    SHA_PATTERN = /\A[0-9a-f]{4,40}\z/i
    UNKNOWN = "unknown"
    REPLACEMENT = "\uFFFD"
    FIELD_NOISE = /[[:cntrl:]\p{Cf}\p{Zl}\p{Zp}]+/
    # Hard cap, in seconds, for one `git rev-parse`. Past this the child is killed.
    GIT_SHA_DEADLINE = 2
    GIT_SHA_KILL_GRACE = 0.2
    # nil unsets the variable in the child. Everything else in the environment stays.
    GIT_CHILD_ENV = {
      "GIT_DIR" => nil,
      "GIT_WORK_TREE" => nil,
      "GIT_INDEX_FILE" => nil,
      "GIT_CEILING_DIRECTORIES" => nil,
      "GIT_COMMON_DIR" => nil,
      "GIT_OBJECT_DIRECTORY" => nil,
      "GIT_ALTERNATE_OBJECT_DIRECTORIES" => nil
    }.freeze
    DEFAULT_GIT = -> { git_sha_at(File.expand_path("../..", __dir__)) }

    private_constant :SHA_PATTERN, :UNKNOWN, :REPLACEMENT, :FIELD_NOISE,
      :GIT_SHA_DEADLINE, :GIT_SHA_KILL_GRACE, :GIT_CHILD_ENV, :DEFAULT_GIT

    attr_reader :generated_at, :version, :git_sha

    def initialize(source_ids:, data_set:, clock: -> { Time.now }, env: ENV, git: DEFAULT_GIT)
      @generated_at = clock.call.getutc.iso8601.freeze
      @version = Rook::VERSION
      @git_sha = resolve_git_sha(env, git)
      @line = format_line(source_ids, data_set).freeze
      freeze
    end

    def to_s
      @line
    end

    # Short HEAD of the repository whose top level is +root+, otherwise nil.
    class << self
      def git_sha_at(root)
        read_short_sha(root)
      rescue StandardError
        nil
      end

      private

      def read_short_sha(root)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + GIT_SHA_DEADLINE
        stdin, stdout, stderr, wait_thr = Open3.popen3(
          GIT_CHILD_ENV.dup,
          "git", "rev-parse", "--show-toplevel", "--short", "HEAD",
          chdir: root, pgroup: true
        )
        output = nil
        status = nil
        begin
          stdin.close
          output = read_stdout(stdout, stderr, wait_thr, deadline)
          status = wait_thr.value if output && !wait_thr.alive?
        ensure
          finish_child(stdin, stdout, stderr, wait_thr)
        end
        sha_at_root(output, status, root)
      end

      def read_stdout(stdout, stderr, wait_thr, deadline)
        stdout.binmode
        stderr.binmode
        chunks = []
        pending = [ stdout, stderr ]
        until pending.empty?
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          return nil if remaining <= 0

          ready = select_io(pending, remaining)
          return nil if ready.nil?

          ready.each { |io| take_chunk(io, chunks, pending, stdout) }
        end
        return nil unless join_child(wait_thr, deadline)

        chunks.join
      end

      def select_io(pending, remaining)
        IO.select(pending, nil, nil, remaining)&.first
      rescue Errno::EINTR
        []
      end

      def take_chunk(io, chunks, pending, stdout)
        data = io.read_nonblock(65_536)
        chunks << data if io.equal?(stdout)
      rescue IO::WaitReadable, Errno::EINTR
        nil
      rescue EOFError
        pending.delete(io)
      end

      def join_child(wait_thr, deadline)
        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        remaining = 0 if remaining.negative?
        wait_thr.join(remaining)
      end

      def finish_child(stdin, stdout, stderr, wait_thr)
        terminate_group(wait_thr) if wait_thr.alive?
      ensure
        close_stdio(stdin, stdout, stderr)
      end

      def terminate_group(wait_thr)
        signal_group("TERM", wait_thr.pid)
        return if wait_thr.join(GIT_SHA_KILL_GRACE)

        signal_group("KILL", wait_thr.pid)
        wait_thr.join(GIT_SHA_KILL_GRACE)
      end

      def signal_group(signal, pid)
        # pgroup: true makes the child the leader, so -pid is that group.
        Process.kill(signal, -pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end

      def close_stdio(*ios)
        ios.each do |io|
          next if io.closed?

          io.close
        rescue IOError, SystemCallError
          nil
        end
      end

      def sha_at_root(output, status, root)
        return nil unless status&.success?

        lines = output.each_line(chomp: true).to_a
        return nil unless lines.length == 2

        top, sha = lines
        return nil unless File.realpath(top) == File.realpath(root)
        return nil unless sha.match?(SHA_PATTERN)

        sha
      end
    end

    private

    def resolve_git_sha(env, git)
      raw = env["ROOK_GIT_SHA"]
      return runner_sha(git) if raw.nil? || raw == ""
      return raw.dup.freeze if raw.is_a?(String) && raw.valid_encoding? && raw.match?(SHA_PATTERN)

      UNKNOWN
    rescue StandardError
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
      joined = Array(source_ids).map { |id| sanitize_field(id) }.join(", ")
      joined.strip.empty? ? UNKNOWN : joined
    end

    def field_text(value)
      return UNKNOWN if value.nil?

      text = sanitize_field(value)
      text.strip.empty? ? UNKNOWN : text
    end

    def sanitize_field(value)
      utf8 = value.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: REPLACEMENT)
      utf8.scrub(REPLACEMENT).gsub(FIELD_NOISE, " ").tr(";", ",")
    end
  end
end
