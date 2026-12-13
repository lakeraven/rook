# frozen_string_literal: true

# Shared repo scan for CRS 26.0 naming (rook#213). Test/harness code only.
module CrsReleaseNamesScan
  NEEDLES = %w[crs-v25 @crs-v25 v25.1].freeze
  EVIDENCE_PREFIX = "docs/measures/evidence/crs-v25/"
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  DEFAULT_EXCLUDE_RELATIVE = %w[
    test/crs_release_names_test.rb
    test/support/crs_release_names_scan.rb
    features/harness/crs_release_names.feature
    features/harness/step_definitions/crs_release_names_steps.rb
  ].freeze

  module_function

  def tracked_files(exclude_relative: DEFAULT_EXCLUDE_RELATIVE)
    paths = IO.popen([ "git", "-C", REPO_ROOT, "ls-files", "-z" ], &:read).split("\0")
    paths.reject do |path|
      path.start_with?(EVIDENCE_PREFIX) || exclude_relative.include?(path)
    end
  end

  def evidence_dir_exists?
    Dir.exist?(File.join(REPO_ROOT, EVIDENCE_PREFIX))
  end

  def offenses(exclude_relative: DEFAULT_EXCLUDE_RELATIVE)
    tracked_files(exclude_relative: exclude_relative).flat_map do |relative|
      path = File.join(REPO_ROOT, relative)
      next [] if binary_file?(path)

      scan_file(relative, path)
    end
  end

  def forbidden_v25_reference?(stripped)
    return true if stripped.include?("@crs-v25")
    return true if stripped.match?(/crs-v25-[a-z]/i)

    false
  end

  def line_allowed?(line)
    # A path into the v25 evidence directory (`evidence/crs-v25/...`, or
    # `crs-v25/spec/...` relative to it, as in contact_omissions.json) cites history.
    stripped = line.gsub(%r{evidence/crs-v25/|(?<![\w@./-])crs-v25/spec/}, "")
    return true unless NEEDLES.any? { |needle| stripped.include?(needle) }

    return false if forbidden_v25_reference?(stripped)

    stripped.include?("superseded")
  end

  def scan_file(relative, absolute = File.join(REPO_ROOT, relative))
    offenses = []
    lines = File.read(absolute, mode: "rb").force_encoding(Encoding::UTF_8)
    lines = lines.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    lines.each_line(chomp: true).with_index(1) do |line, lineno|
      next unless NEEDLES.any? { |needle| line.include?(needle) }
      next if line_allowed?(line)

      offenses << "#{relative}:#{lineno}: #{line}"
    end
    offenses
  end

  def binary_file?(path)
    return true unless File.file?(path)

    sample = File.binread(path, 8192)
    sample.include?("\x00")
  rescue StandardError
    true
  end
end
