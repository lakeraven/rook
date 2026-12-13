# frozen_string_literal: true

require "digest"
require "json"
require "open3"

# Omits owner and contact lines from CRS source text (rook#245). The repository
# holds no real people's names, even when the source document is public.
#
# A reviewed allow-list (docs/measures/evidence/contact_omissions.json) names,
# per file, the sha256 of the raw text, the sha256 of the committed (omitted)
# file and each omitted line by its 1-based number and the sha256 of its text.
# `omit` replaces exactly the listed lines with MARKER and refuses when any hash
# or line number does not fit. Messages name files and line numbers, never the
# text of a line.
#
# `guard_offenses` is the simple guard: e-mail addresses and phone numbers, and
# every entry that cannot be read as text. `offenses` adds the list checks.
module ContactOmission
  MARKER = "[owner and contact omitted]"
  LIST = File.expand_path("../../docs/measures/evidence/contact_omissions.json", __dir__).freeze
  HEX64 = /\A[0-9a-f]{64}\z/
  # Files that must have an entry: every file, at any depth and of any name,
  # under a release's source directory or the v25 extracts, but PROVENANCE.md.
  # The v26 extracts drop owner lines when they are cut (#214).
  COVERED = %r{\Acrs-v[^/]*/source/|\Acrs-v25/spec/}i  # v25 extracts: superseded history
  NOT_COVERED = %r{\Acrs-v[^/]*/source/PROVENANCE\.md\z}
  LINE = /[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+/
  LINE_ENDING = /(?:\r\n|\r|\n)\z/
  LEADING_SPACE = /\A[ \t\f]*/
  ADDRESS_CHARS = "\\p{L}\\p{N}"
  EMAIL = /[#{ADDRESS_CHARS}._+-]+@[#{ADDRESS_CHARS}-]+(?:\.[#{ADDRESS_CHARS}-]+)+/
  DASHES = "‐-―"
  SEPARATOR = "(?:[ ]?[./\\-#{DASHES}][ ]?|[ ])"
  PHONE = /(?<![\w#{DASHES}-])(?:\+?1#{SEPARATOR})?\(?\d{3}\)?#{SEPARATOR}?\d{3}#{SEPARATOR}?\d{4}
           (?:(?![\w#{DASHES}-])|(?=(?:x|ext\.?)[[:space:]]*\d))/x
  E164 = /(?<![\w+])\+\d{10,15}(?!\d)/

  class Refused < StandardError; end

  module_function

  # -- the list ----------------------------------------------------------

  def load_list(path = LIST)
    list = JSON.parse(File.read(path, encoding: "UTF-8"))
    raise Refused, "#{File.basename(path)}: not a JSON object" unless list.is_a?(Hash)
    raise Refused, "#{File.basename(path)}: marker is not the omission marker" unless list["marker"] == MARKER
    raise Refused, "#{File.basename(path)}: files is not an object" unless list["files"].is_a?(Hash)

    list["files"].each { |relative, entry| check_entry(relative, entry) }
    list
  rescue JSON::ParserError, SystemCallError, EncodingError => error
    raise Refused, "#{File.basename(path)}: cannot be read as JSON (#{error.class})"
  end

  def entry(list, relative)
    found = list.fetch("files", {})[relative]
    raise Refused, "#{relative}: not listed in the omission list" unless found

    found
  end

  def check_entry(relative, entry)
    raise Refused, "#{relative}: entry is not an object" unless entry.is_a?(Hash)

    %w[rendering_sha256 omitted_sha256].each do |key|
      raise Refused, "#{relative}: #{key} is not a sha256" unless hex64?(entry[key])
    end
    raise Refused, "#{relative}: lines is not an array" unless entry["lines"].is_a?(Array)

    seen = []
    entry["lines"].each do |item|
      number = item.is_a?(Hash) ? item["line"] : nil
      raise Refused, "#{relative}: a line number is not a positive integer" unless number.is_a?(Integer) && number.positive?
      raise Refused, "#{relative}:#{number}: line listed twice" if seen.include?(number)
      raise Refused, "#{relative}:#{number}: line sha256 is not a sha256" unless hex64?(item["sha256"])

      seen << number
    end
  end

  def hex64?(value) = value.is_a?(String) && value.match?(HEX64)

  # -- omission ----------------------------------------------------------

  def split(text) = text.scan(LINE)

  def sha256(text) = Digest::SHA256.hexdigest(text)

  def line_text(line) = line.sub(LINE_ENDING, "")

  def marker_line(line) = "#{line[LEADING_SPACE]}#{MARKER}#{line[LINE_ENDING]}"

  # Replaces exactly the listed lines with the marker, or raises Refused.
  def omit(raw, entry)
    raise Refused, "the text is not valid UTF-8" unless raw.dup.force_encoding(Encoding::UTF_8).valid_encoding?
    raise Refused, "the text is not the reviewed rendering (sha256 differs)" unless sha256(raw) == entry["rendering_sha256"]

    lines = split(raw)
    listed = entry["lines"].to_h { |item| [ item["line"], item["sha256"] ] }
    check_listed(lines, listed)
    result = lines.each_with_index.map { |line, index| listed.key?(index + 1) ? marker_line(line) : line }.join
    check_result(lines, listed, result, entry)
    result
  end

  def check_listed(lines, listed)
    listed.each do |number, sha|
      raise Refused, "line #{number} is not a positive line number" unless number.is_a?(Integer) && number.positive?
      raise Refused, "line #{number} is past the end of the text (#{lines.size} lines)" if number > lines.size
      raise Refused, "line #{number} does not match its reviewed sha256" unless sha256(line_text(lines[number - 1])) == sha
    end
  end

  def check_result(lines, listed, result, entry)
    after = split(result)
    raise Refused, "the omission changed the line count" unless after.size == lines.size

    lines.each_index do |index|
      next if listed.key?(index + 1) || after[index] == lines[index]

      raise Refused, "the omission would change unlisted line #{index + 1}"
    end
    raise Refused, "the omitted text does not have the reviewed sha256" unless sha256(result) == entry["omitted_sha256"]
  end

  # What pdftotext prints for the PDF, before any omission.
  def pdf_text(pdf_path)
    out, err, status = Open3.capture3("pdftotext", "-layout", pdf_path.to_s, "-")
    raise "pdftotext failed for #{pdf_path}: #{err.strip}" unless status.success?

    out.force_encoding(Encoding::UTF_8)
  end

  def render(pdf_path, entry) = omit(pdf_text(pdf_path), entry)

  # The 1-based numbers of the lines that differ between two texts.
  def changed_lines(before, after)
    split(before).zip(split(after)).each_with_index.filter_map { |(old, new), index| index + 1 if old != new }
  end

  # -- lint --------------------------------------------------------------

  # Offenses of one committed file against its entry; with the raw rendering
  # at hand, line by line against it.
  def lint_file(relative, committed, entry, rendering: nil)
    return [ "#{relative}: not UTF-8 text" ] unless utf8?(committed) && (rendering.nil? || utf8?(rendering))

    lines = split(committed)
    offenses = marker_offenses(relative, lines, entry)
    offenses.concat(rendering_offenses(relative, lines, split(rendering), rendering, entry)) if rendering
    offenses.concat(whole_file_offenses(relative, committed, entry))
  end

  def utf8?(text) = text.dup.force_encoding(Encoding::UTF_8).valid_encoding?

  def marker_offenses(relative, lines, entry)
    entry["lines"].filter_map do |item|
      number = item["line"]
      if number > lines.size then "#{relative}:#{number}: listed line is past the end of the file"
      elsif line_text(lines[number - 1]).sub(LEADING_SPACE, "") != MARKER then "#{relative}:#{number}: listed line is not the omission marker"
      end
    end
  end

  def whole_file_offenses(relative, committed, entry)
    return [] if sha256(committed) == entry["omitted_sha256"]

    [ "#{relative}: sha256 is not the reviewed omitted sha256" ]
  end

  def rendering_offenses(relative, lines, raw_lines, rendering, entry)
    offenses = []
    offenses << "#{relative}: rendering sha256 is not the reviewed rendering sha256" unless sha256(rendering) == entry["rendering_sha256"]
    listed = entry["lines"].to_h { |item| [ item["line"], item["sha256"] ] }
    listed.each do |number, sha|
      next if number <= raw_lines.size && sha256(line_text(raw_lines[number - 1])) == sha

      offenses << "#{relative}:#{number}: rendering line does not match its reviewed sha256"
    end
    offenses << "#{relative}: line count differs from the rendering" unless lines.size == raw_lines.size
    lines.each_index do |index|
      next if listed.key?(index + 1) || index >= raw_lines.size || lines[index] == raw_lines[index]

      offenses << "#{relative}:#{index + 1}: unlisted line differs from the rendering"
    end
    offenses
  end

  # The simple guard over every file under root.
  def guard_offenses(root)
    entries = Dir.glob("**/*", File::FNM_DOTMATCH, base: root).reject { |entry| %w[. ..].include?(File.basename(entry)) }
    return [ "#{root}: no files to lint" ] if entries.empty?

    entries.sort.flat_map { |relative| entry_offenses(root, relative) }
  end

  def offenses(root, list_path: LIST)
    found = guard_offenses(root)
    list = begin
      load_list(list_path)
    rescue Refused => error
      return found << error.message
    end
    covered_files(root).each do |relative|
      found << "#{relative}: not in the omission list" unless list["files"].key?(relative)
    end
    list["files"].each do |relative, entry|
      path = File.join(root, relative)
      if File.file?(path) && !File.symlink?(path)
        text = File.binread(path).force_encoding(Encoding::UTF_8)
        found.concat(lint_file(relative, text, entry)) if text.valid_encoding?
      else
        found << "#{relative}: listed file is missing or not a regular file"
      end
    end
    found
  end

  def covered_files(root)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: root).sort.select do |relative|
      relative.match?(COVERED) && !relative.match?(NOT_COVERED) && !File.directory?(File.join(root, relative))
    end
  end

  def entry_offenses(root, relative)
    path = File.join(root, relative)
    stat = File.lstat(path)
    return [ "#{relative}:1: symlink (not followed)" ] if stat.symlink?
    return directory_offenses(relative, path) if stat.directory?
    return [ "#{relative}:1: not a regular file" ] unless stat.file?

    file_offenses(relative, File.binread(path))
  end

  def directory_offenses(relative, path) = Dir.empty?(path) ? [ "#{relative}: empty directory" ] : []

  def file_offenses(relative, bytes)
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    return [ "#{relative}:1: not UTF-8 text" ] unless text.valid_encoding? && !text.include?("\0")
    return [ "#{relative}:1: no text" ] if text.gsub(/[\f\p{Cf}]/, "").match?(/\A[[:space:]]*\z/)

    split(text).each_with_index.filter_map do |line, index|
      reason = pattern_reason(line)
      "#{relative}:#{index + 1}: #{reason}" if reason
    end
  end

  def pattern_reason(line)
    return "line contains an e-mail address" if line.match?(EMAIL)

    "line contains a phone number" if line.match?(PHONE) || line.match?(E164)
  end
end
