# frozen_string_literal: true

require "date"
require "open3"

# Omits owner and contact lines from CRS source text (rook#245). The repository
# holds no real people's names, even when the source document is public. Each
# omitted line keeps its leading whitespace and line ending and is followed by
# MARKER, so line and page structure stay readable.
#
# `offenses` is the fail-closed lint. It recognises the same headings, but it
# also demands that every Owner and Contact heading is followed by the marker,
# so a shape the omission rules miss still fails. Absence of data (no root, no
# files, an empty or non-UTF-8 file) is an offense, never a pass.
module ContactOmission
  MARKER = "[owner and contact omitted]"
  NUMBER = /\d+(?:\.\d+)*/
  OWNER_HEADING = /\A(?:#{NUMBER}[[:space:]]*)?owners?[[:space:]]+(?:and|&)[[:space:]]+contacts?(?<rest>.*)\z/i
  CONTACT_HEADING = /\A(?:#{NUMBER}[[:space:]]*)?contact[[:space:]]+information:?\z/i
  SECTION_HEADING = /\A\d+(?:\.\d+)+(?:[ \t]+\S.*)?\z/
  FURNITURE_PREFIXES = [ "National GPRA/GPRAMA Report", "Performance Measure List and Definitions",
                         "IHS Clinical Reporting System" ].freeze
  FURNITURE_LINE = /\A(?:Version \d+\.\d+|(?:#{Date::MONTHNAMES.compact.join('|')}) \d{4}|\d{1,3})\z/
  LINE = /[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+/
  LEADING_SPACE = /\A[ \t\f]*/
  EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/
  PHONE = /(?<![\w-])(?:\+\d[ .-]?)?\(?\d{3}\)?[ .-]?\d{3}[ .-]?\d{4}(?![\w-])/
  BOM = "﻿"

  module_function

  def omit(text)
    lines = split(text)
    omitted = analyze(lines)[:omitted]
    lines.each_with_index.map { |line, index| omitted.include?(index) ? marker_line(line) : line }.join
  end

  def render(pdf_path)
    out, err, status = Open3.capture3("pdftotext", "-layout", pdf_path.to_s, "-")
    raise "pdftotext failed for #{pdf_path}: #{err.strip}" unless status.success?

    omit(out.force_encoding(Encoding::UTF_8))
  end

  def offenses(root)
    files = Dir.glob("**/*", File::FNM_DOTMATCH, base: root).select { |f| File.file?(File.join(root, f)) }.sort
    return [ "#{root}: no files to lint" ] if files.empty?

    files.flat_map { |relative| file_offenses(relative, File.binread(File.join(root, relative))) }
  end

  # -- line classes ------------------------------------------------------

  def split(text) = text.scan(LINE)

  def core(line) = line.delete_prefix(BOM).delete("\f").gsub(/\A[[:space:]]+|[[:space:]]+\z/, "")

  def blank?(line) = core(line).empty?

  def marker?(line) = core(line) == MARKER

  def furniture?(line)
    text = core(line)
    FURNITURE_PREFIXES.any? { |prefix| text.start_with?(prefix) } || text.match?(FURNITURE_LINE)
  end

  def section_heading?(line) = line.chomp.delete_prefix(BOM).delete_prefix("\f").match?(SECTION_HEADING)

  def owner_heading(line) = core(line).match(OWNER_HEADING)

  def contact_heading?(line) = core(line).match?(CONTACT_HEADING)

  def content?(line) = !blank?(line) && !furniture?(line) && !section_heading?(line)

  def marker_line(line)
    "#{line[LEADING_SPACE]}#{MARKER}#{line[/(?:\r\n|\r|\n)\z/]}"
  end

  # -- blocks ------------------------------------------------------------

  # { omitted: Set of line indexes the omission replaces, owner_headings: [indexes] }
  def analyze(lines)
    result = { omitted: Set.new, owner_headings: [] }
    lines.each_index do |index|
      if owner_heading(lines[index])
        result[:owner_headings] << index
        result[:omitted].merge(owner_block(lines, index + 1))
      elsif contact_heading?(lines[index])
        result[:omitted].merge(contact_block(lines, index + 1))
      end
    end
    result
  end

  def skip(lines, index)
    index += 1 while index < lines.size && (blank?(lines[index]) || furniture?(lines[index]))
    index
  end

  # The run of content lines after the heading. A run cut off by page furniture
  # continues on the next page; a run that ended at a blank line is over.
  def owner_block(lines, start)
    indexes = []
    index = skip(lines, start)
    while index < lines.size && content?(lines[index])
      index = run_end(lines, index, indexes)
      break unless furniture?(lines[index].to_s)

      index = skip(lines, index)
    end
    indexes
  end

  def run_end(lines, index, indexes)
    while index < lines.size && content?(lines[index])
      indexes << index
      index += 1
    end
    index
  end

  def contact_block(lines, start)
    stop = (start...lines.size).find { |index| section_heading?(lines[index]) } || lines.size
    (start...stop).select { |index| content?(lines[index]) }
  end

  # -- lint --------------------------------------------------------------

  def file_offenses(relative, bytes)
    text = bytes.force_encoding(Encoding::UTF_8)
    return [ "#{relative}:1: empty file" ] if text.empty?
    return [ "#{relative}:1: not UTF-8 text" ] unless text.valid_encoding? && !text.include?("\0")

    lines = split(text.delete_prefix(BOM))
    reasons = line_reasons(lines)
    lines.each_index.filter_map { |index| "#{relative}:#{index + 1}: #{reasons[index]}" if reasons[index] }
  end

  def line_reasons(lines)
    analysis = analyze(lines)
    lines.each_index.to_h { |index| [ index, reason(lines, index, analysis) ] }
  end

  def reason(lines, index, analysis)
    line = lines[index]
    return if marker?(line)
    return "Owner or Contact line is not the omission marker" if analysis[:omitted].include?(index)

    (analysis[:owner_headings].include?(index) && heading_reason(lines, index)) || pattern_reason(line)
  end

  def heading_reason(lines, index)
    return "Owner and Contact heading carries text" unless owner_heading(lines[index])[:rest].strip.empty?

    following = skip(lines, index + 1)
    return if following >= lines.size || marker?(lines[following]) || section_heading?(lines[following])

    "Owner and Contact heading not followed by the omission marker"
  end

  def pattern_reason(line)
    return "line contains an e-mail address" if line.match?(EMAIL)

    "line contains a phone number" if line.match?(PHONE)
  end
end
