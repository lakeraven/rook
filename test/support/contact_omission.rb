# frozen_string_literal: true

require "date"
require "open3"
require "set"

# Omits owner and contact lines from CRS source text (rook#245). The repository
# holds no real people's names, even when the source document is public. Each
# omitted line keeps its leading whitespace and line ending and is followed by
# MARKER, so line and page structure stay readable.
#
# Every rule works on the "core" text of a line: BOM, form feeds and Unicode
# format characters removed, NFKC-normalised, surrounding whitespace stripped.
#
# - An Owner and Contact heading or a Contact Information heading opens a
#   region. A region ends at a section heading; with an owner number (the
#   heading's own, or for an unnumbered Owner and Contact heading a bare number
#   line up to three lines above it) only at a heading of no greater depth whose
#   number is greater. Without one, at the first section heading.
# - An unnumbered heading must be the whole line, or be followed by a colon or
#   two spaces; prose that merely starts like a heading opens no region.
# - Omit replaces every region line that is not blank, not page furniture and not
#   already the marker. Text after the words of a heading is replaced as well.
# - Page furniture is matched on the whole line, never on a prefix.
#
# `offenses` is the fail-closed lint: every region line that is not the marker,
# headings carrying text, owner or contact labels it does not recognise, e-mail
# addresses and phone numbers anywhere, and every entry it cannot read as text
# (empty, not UTF-8, a symlink, a FIFO, an empty directory).
#
# Known, accepted limit: a name placed after a section heading that directly
# follows an owner heading cannot be told from that subsection's title.
module ContactOmission
  MARKER = "[owner and contact omitted]"
  NUMBER = /\d+(?:\.\d+)*/
  SECTION_NUMBER = /\d{1,2}(?:\.\d{1,2})+/
  SECTION_HEADING = /\A(?<number>#{SECTION_NUMBER})(?:[[:space:]]+\S.*)?\z/
  BARE_SECTION_NUMBER = /\A#{SECTION_NUMBER}\z/
  HEADING = %r{\A(?:(?<number>#{NUMBER})[[:space:]]*)?
    (?:(?<owner>owners?[[:space:]]*(?:and|&|/)[[:space:]]*contacts?)|contact[[:space:]]+information)
    (?<rest>.*)\z}xi
  UNNUMBERED_HEADING_REST = /\A(?::| {2,}\S)/
  TABLE_OF_CONTENTS = /\.{4,}[[:space:]]*\d+\z/
  OWNER_LINE = /\A(?:#{NUMBER}[[:space:]]*)?
    (?:owners?\b|owned[[:space:]]+by\b|measure[[:space:]]+(?:owner|steward)|point[[:space:]]+of[[:space:]]+contact)/xi
  LABEL_WORD = /\A(?:owners?|contacts?|stewards?|poc)\z/i
  LABEL_WORDS = 4
  PAGE_TITLES = [ "Performance Measure Topics and Definitions", "CRS 2026 National GPRA/GPRAMA Report",
                  "Contact Information", "Table of Contents", "Acronyms" ].freeze
  FURNITURE = %r{\A(?:
    National\ GPRA/GPRAMA\ Report
    | Performance\ Measure\ List\ and\ Definitions(?:\ {2,}(?:#{PAGE_TITLES.map { |title| Regexp.escape(title) }.join('|')}))?
    | Performance\ Measure\ Topics\ and\ Definitions
    | IHS\ Clinical\ Reporting\ System(?:\ \(BGP\)|\ {2,}Version\ \d+\.\d+)?
    | Version\ \d+\.\d+
    | (?:#{Date::MONTHNAMES.compact.join('|')})\ \d{4}
    | \d{1,3}
  )\z}x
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

  module_function

  def omit(text)
    lines = split(text)
    headings, region = analyze(lines.map { |line| core(line) })
    lines.each_with_index.map do |line, index|
      if headings.key?(index) then heading_line(line, headings[index])
      elsif region.include?(index) then marker_line(line)
      else line
      end
    end.join
  end

  # What pdftotext prints for the PDF, before any omission.
  def pdf_text(pdf_path)
    out, err, status = Open3.capture3("pdftotext", "-layout", pdf_path.to_s, "-")
    raise "pdftotext failed for #{pdf_path}: #{err.strip}" unless status.success?

    out.force_encoding(Encoding::UTF_8)
  end

  def render(pdf_path) = omit(pdf_text(pdf_path))

  # The 1-based numbers of the lines `omit` changed; `omit` keeps the line count.
  def changed_lines(before, after)
    split(before).zip(split(after)).each_with_index.filter_map { |(old, new), index| index + 1 if old != new }
  end

  def offenses(root)
    entries = Dir.glob("**/*", File::FNM_DOTMATCH, base: root).reject { |entry| %w[. ..].include?(File.basename(entry)) }
    return [ "#{root}: no files to lint" ] if entries.empty?

    entries.sort.flat_map { |relative| entry_offenses(root, relative) }
  end

  # -- line classes ------------------------------------------------------

  def split(text) = text.scan(LINE)

  def core(line)
    line.gsub(/[\f\p{Cf}]/, "").unicode_normalize(:nfkc).gsub(/\A[[:space:]]+|[[:space:]]+\z/, "")
  end

  def furniture?(core) = core.match?(FURNITURE)

  def region_line?(core) = !core.empty? && core != MARKER && !furniture?(core)

  def marker_line(line) = "#{line[LEADING_SPACE]}#{MARKER}#{line[LINE_ENDING]}"

  # The MatchData of an owner or contact heading on a core line, or nil. A
  # numbered heading may carry text; an unnumbered one is a heading only when
  # nothing, the marker, a colon or two spaces follow the heading words.
  def heading(core)
    found = HEADING.match(core)
    return if found.nil? || found[:rest].match?(TABLE_OF_CONTENTS)

    found if found[:number] || heading_text_ok?(found[:rest]) || found[:rest].match?(UNNUMBERED_HEADING_REST)
  end

  def heading_text_ok?(rest)
    rest = rest.strip
    rest.empty? || rest.sub(/\A:?[[:space:]]*/, "") == MARKER
  end

  # The heading words stay; text after them is replaced by the marker.
  def heading_line(line, found)
    return line if heading_text_ok?(found[:rest])

    words = found[0][0...found.begin(:rest)]
    length = (1..line.size).find { |size| core(line[0, size]) == words }
    "#{line[0, length]} #{MARKER}#{line[LINE_ENDING]}"
  end

  def section_number(core) = core[SECTION_HEADING, :number]&.split(".")&.map(&:to_i)

  # -- regions -----------------------------------------------------------

  # [headings: {index => MatchData}, region: Set of line indexes to omit]
  def analyze(cores)
    headings = {}
    region = Set.new
    open = false
    owner = nil
    cores.each_with_index do |core, index|
      if (found = heading(core))
        headings[index] = found
        open = true
        owner = owner_number(cores, index, found)
      elsif open && ends_region?(core, owner)
        open = false
      elsif open && region_line?(core)
        region << index
      end
    end
    [ headings, region ]
  end

  # The heading's own number, or for an unnumbered owner heading the nearest
  # bare section number within the three lines above it.
  def owner_number(cores, index, found)
    return found[:number].split(".").map(&:to_i) if found[:number]
    return unless found[:owner]

    above = cores[[ index - 3, 0 ].max...index].reverse.find { |core| core.match?(BARE_SECTION_NUMBER) }
    above && section_number(above)
  end

  # Without an owner number any section heading ends the region; with one only
  # a heading of no greater depth and a greater number does.
  def ends_region?(core, owner)
    number = section_number(core)
    number && (owner.nil? || (number.size <= owner.size && (number <=> owner) == 1))
  end

  # -- lint --------------------------------------------------------------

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
    return [ "#{relative}:1: no text" ] if core(text).empty?

    cores = split(text).map { |line| core(line) }
    headings, region = analyze(cores)
    cores.each_index.filter_map do |index|
      reason = reason(cores[index], headings[index], region.include?(index))
      "#{relative}:#{index + 1}: #{reason}" if reason
    end
  end

  def reason(core, heading, in_region)
    return if core == MARKER
    return "Owner or Contact line is not the omission marker" if in_region
    return ("Owner or Contact heading carries text" unless heading_text_ok?(heading[:rest])) if heading

    ("unrecognised owner or contact line" if unrecognised?(core)) || pattern_reason(core)
  end

  def unrecognised?(core)
    return false if furniture?(core) || core.match?(TABLE_OF_CONTENTS)

    core.match?(OWNER_LINE) || short_label?(core)
  end

  # At most four words before the first colon (or in the whole line) and one of
  # them names an owner, contact, steward or point of contact.
  def short_label?(core)
    words = core.split(":", 2).first.to_s.split
    words.size <= LABEL_WORDS && words.any? { |word| word.gsub(/\A\W+|\W+\z/, "").match?(LABEL_WORD) }
  end

  def pattern_reason(core)
    return "line contains an e-mail address" if core.match?(EMAIL)

    "line contains a phone number" if core.match?(PHONE) || core.match?(E164)
  end
end
