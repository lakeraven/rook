# frozen_string_literal: true

require "date"
require "open3"
require "set"

# Omits owner and contact lines from CRS source text (rook#245). The repository
# holds no real people's names, even when the source document is public. Each
# omitted line keeps its leading whitespace and line ending and is followed by
# MARKER, so line and page structure stay readable.
#
# Rules, all on the "core" text of a line (BOM, form feeds and Unicode format
# characters removed, surrounding whitespace stripped):
# - an Owner and Contact heading or a Contact Information heading opens a
#   region that runs to the next section heading, or to the end of the text;
# - omit replaces every line of a region that is not blank, not page furniture
#   and not already the marker. There is no run or continuation logic;
# - text after the words of a heading is replaced by the marker as well;
# - page furniture is matched on the whole line, never on a prefix.
#
# `offenses` is the fail-closed lint. It flags every region line that is not the
# marker, any line that looks like an owner or contact heading but is not
# recognised, e-mail addresses and phone numbers anywhere, and every file it
# cannot read as text (empty, not UTF-8, a symlink, a FIFO). Absence of data is
# an offense, never a pass.
#
# Known, accepted limit: a name placed after a section heading that directly
# follows an owner heading cannot be told from that subsection's title.
module ContactOmission
  MARKER = "[owner and contact omitted]"
  NUMBER = /\d+(?:\.\d+)*/
  SECTION_NUMBER = /(?:#{NUMBER}[[:space:]]*)?/
  OWNER_HEADING = %r{\A#{SECTION_NUMBER}owners?[[:space:]]*(?:and|&|/)[[:space:]]*contacts?(?<rest>.*)\z}i
  CONTACT_HEADING = /\A#{SECTION_NUMBER}contact[[:space:]]+information(?<rest>.*)\z/i
  TABLE_OF_CONTENTS = /\.{4,}[[:space:]]*\d+\z/
  SECTION_HEADING = /\A\d+(?:\.\d+)+(?:[ \t]+\S.*)?\z/
  UNRECOGNISED = /\A#{SECTION_NUMBER}(?:owner|measure[[:space:]]+owner|contacts?[[:space:]]*(?::|\z))/i
  FURNITURE = %r{\A(?:
    National\ GPRA/GPRAMA\ Report
    | Performance\ Measure\ List\ and\ Definitions(?:\ {2,}.*)?
    | Performance\ Measure\ Topics\ and\ Definitions
    | IHS\ Clinical\ Reporting\ System(?:\ \(BGP\)|\ {2,}Version\ \d+\.\d+)?
    | Version\ \d+\.\d+
    | (?:#{Date::MONTHNAMES.compact.join('|')})\ \d{4}
    | \d{1,3}
  )\z}x
  LINE = /[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+/
  LINE_ENDING = /(?:\r\n|\r|\n)\z/
  LEADING_SPACE = /\A[ \t\f]*/
  EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/
  SEPARATOR = "[ ./\\-‐-―]"
  PHONE = /(?<![\w\-‐-―])(?:\+?1#{SEPARATOR})?\(?\d{3}\)?#{SEPARATOR}?\d{3}#{SEPARATOR}?\d{4}
           (?:(?![\w\-‐-―])|(?=(?:x|ext\.?)[[:space:]]*\d))/x
  BOM = "﻿"

  module_function

  def omit(text)
    lines = split(text)
    headings, region = analyze(lines)
    lines.each_with_index.map do |line, index|
      if headings.key?(index) then heading_line(line, headings[index])
      elsif region.include?(index) then marker_line(line)
      else line
      end
    end.join
  end

  def render(pdf_path)
    out, err, status = Open3.capture3("pdftotext", "-layout", pdf_path.to_s, "-")
    raise "pdftotext failed for #{pdf_path}: #{err.strip}" unless status.success?

    omit(out.force_encoding(Encoding::UTF_8))
  end

  def offenses(root)
    paths = Dir.glob("**/*", File::FNM_DOTMATCH, base: root).reject { |entry| %w[. ..].include?(File.basename(entry)) }
    paths = paths.sort.reject { |relative| File.lstat(File.join(root, relative)).directory? }
    return [ "#{root}: no files to lint" ] if paths.empty?

    paths.flat_map { |relative| entry_offenses(root, relative) }
  end

  # -- line classes ------------------------------------------------------

  def split(text) = text.scan(LINE)

  def core(line) = line.delete("\f").gsub(/\p{Cf}/, "").gsub(/\A[[:space:]]+|[[:space:]]+\z/, "")

  def blank?(line) = core(line).empty?

  def marker?(line) = core(line) == MARKER

  def furniture?(line) = core(line).match?(FURNITURE)

  def section_heading?(line) = line.chomp.delete_prefix(BOM).delete_prefix("\f").match?(SECTION_HEADING)

  # The core text matched as an owner or contact heading (with `rest`), or nil.
  def heading(line)
    text = core(line)
    found = text.match(OWNER_HEADING) || text.match(CONTACT_HEADING)
    found unless found && found[:rest].match?(TABLE_OF_CONTENTS)
  end

  def region_line?(line) = !blank?(line) && !furniture?(line) && !marker?(line)

  def marker_line(line) = "#{line[LEADING_SPACE]}#{MARKER}#{line[LINE_ENDING]}"

  # The heading words stay; text after them is replaced by the marker.
  def heading_line(line, match)
    return line if heading_text_ok?(match[:rest])

    words = match[0][0...match.begin(:rest)]
    length = (1..line.size).find { |size| core(line[0, size]) == words }
    "#{line[0, length]} #{MARKER}#{line[LINE_ENDING]}"
  end

  def heading_text_ok?(rest)
    rest = rest.strip
    rest.empty? || rest.sub(/\A:?[[:space:]]*/, "") == MARKER
  end

  # -- regions -----------------------------------------------------------

  # [headings: {index => MatchData}, region: Set of line indexes to omit]
  def analyze(lines)
    headings = {}
    region = Set.new
    open = false
    lines.each_with_index do |line, index|
      if (found = heading(line))
        headings[index] = found
        open = true
      elsif section_heading?(line)
        open = false
      else
        region << index if open && region_line?(line)
      end
    end
    [ headings, region ]
  end

  # -- lint --------------------------------------------------------------

  def entry_offenses(root, relative)
    path = File.join(root, relative)
    stat = File.lstat(path)
    return [ "#{relative}:1: symlink (not followed)" ] if stat.symlink?
    return [ "#{relative}:1: not a regular file" ] unless stat.file?

    file_offenses(relative, File.binread(path))
  end

  def file_offenses(relative, bytes)
    text = bytes.force_encoding(Encoding::UTF_8)
    return [ "#{relative}:1: not UTF-8 text" ] unless text.valid_encoding? && !text.include?("\0")
    return [ "#{relative}:1: no text" ] if core(text).empty?

    lines = split(text.delete_prefix(BOM))
    headings, region = analyze(lines)
    lines.each_index.filter_map do |index|
      reason = reason(lines[index], headings[index], region.include?(index))
      "#{relative}:#{index + 1}: #{reason}" if reason
    end
  end

  def reason(line, heading, in_region)
    return if marker?(line)
    return "Owner or Contact line is not the omission marker" if in_region
    return ("Owner or Contact heading carries text" unless heading_text_ok?(heading[:rest])) if heading

    unrecognised_reason(line) || pattern_reason(line)
  end

  def unrecognised_reason(line)
    "unrecognised owner or contact line" if core(line).match?(UNRECOGNISED)
  end

  def pattern_reason(line)
    return "line contains an e-mail address" if line.match?(EMAIL)

    "line contains a phone number" if line.match?(PHONE)
  end
end
