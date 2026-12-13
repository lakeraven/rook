# frozen_string_literal: true

require "test_helper"
require "date"
require "digest"
require "fileutils"
require "open3"
require "rbconfig"
require "timeout"
require "tmpdir"
require_relative "../support/contact_omission"

# rook#245: committed CRS source renderings and extracts carry no staff names
# or contacts. Every name, e-mail and phone number in this file is invented.
#
# The rules under test (amendment 3):
# - core text of a line: a leading BOM, form feeds and Unicode format characters
#   (U+200B, U+00AD, ...) removed, then Unicode whitespace stripped;
# - page furniture is matched on the whole core text, never on a prefix;
# - an owner region is every line after an Owner and Contact heading up to the
#   next section heading or the end of the text. The omission replaces every
#   line of it that is not blank and not furniture; the lint flags every such
#   line that is not the marker. There is no "run" or "continuation" logic;
# - the lint may also flag a bare heading line whose region is not clean; these
#   tests pin the region lines and leave that to the implementation (`flagged`).
#
# Amendment 4 on top of that:
# - core text is also NFKC-normalised (fullwidth letters, NBSP);
# - the page-title column after `Performance Measure List and Definitions` is
#   furniture only when it holds exactly one of the known page titles;
# - a section number is dotted with components of one or two digits, and a
#   section heading may be indented or carry format characters before it;
# - a region with an owner number (the heading's own, or a bare number line up to
#   three lines above an unnumbered heading) ends only at a section heading of
#   the same or a lesser depth whose number is greater. Without an owner number
#   it ends at the first section heading;
# - an unnumbered heading is a heading only when the heading words are the whole
#   line or are followed by `:` or two or more spaces. Prose opens no region;
# - the catch-all also knows steward, point of contact, owned by and short labels
#   holding owner, contact, steward or poc, and it leaves table-of-contents lines;
# - spaced phone separators, E.164 numbers and Unicode e-mail parts are flagged;
# - an empty directory under the root is an offense;
# - `rake evidence:render_v26` lints what it rendered before writing anything.
#
# Round 5 on top of that (fail closed: when the lint cannot tell, it reports):
# - only a dotted section number makes a heading "numbered". A heading behind a
#   bare integer is treated like an unnumbered one: a heading only when
#   heading-shaped, and its region ends at the first section heading;
# - there is no general table-of-contents exemption. Only an owner or contact
#   heading (optionally section-numbered) followed by dot leaders and a page
#   number is exempt, and it is a heading: it opens a region like any other;
# - spec decision: outside a region, any line whose core text holds one of
#   OWNER_OR_CONTACT_WORDS as a whole word is an offense, unless it is the
#   marker, an accepted heading, page furniture or one of the reviewed fixed
#   phrases of the committed tree (ALLOW_LISTED_LINES).
class ContactOmissionTest < Minitest::Test
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  EVIDENCE_DIR = File.join(REPO_ROOT, "docs/measures/evidence").freeze
  SOURCE_DIR = File.join(EVIDENCE_DIR, "crs-v26/source").freeze
  RENDERING = File.join(SOURCE_DIR, "GPRAMeasuresV260.txt").freeze
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md").freeze
  PDF_HEADING = "## The published PDF (not committed)"
  TEXT_HEADING = "## The committed text rendering"
  SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  PDFTOTEXT_ROW = /^\|\s*pdftotext\s*\|\s*(.+?)\s*\|\s*$/
  OWNER_HEADING =
    %r{\A(?<number>\d+(?:\.\d+)*)?[[:space:]]*owners?[[:space:]]*(?:and|&|/)[[:space:]]*contacts?(?<rest>.*)\z}i
  SECTION_HEADING = /\A(?<number>\d{1,2}(?:\.\d{1,2})+)(?:[[:space:]]+\S.*)?\z/
  DOT_LEADERS = /\A[[:space:]]*\.{4,}[[:space:]]*\d+\z/
  SECTION_NUMBER_ONLY = /\A\d{1,2}(?:\.\d{1,2})+\z/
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
  MARKER = "[owner and contact omitted]"
  FOOTER = "National GPRA/GPRAMA Report"
  INDENT = " " * 10
  HEADER = "\fIHS Clinical Reporting System#{' ' * 20}Version 26.0".freeze
  PAGE_TITLE_LINE = "Performance Measure List and Definitions#{' ' * 20}Performance Measure Topics and Definitions".freeze
  PAGE_BREAK = [ FOOTER, PAGE_TITLE_LINE, "March 2026",
                 "#{' ' * 46}12", HEADER, "" ].freeze
  # The page break of the superseded plain (non-layout) extracts: each column of
  # the footer and header on a line of its own, with a running header.
  PLAIN_PAGE_BREAK = [ FOOTER, "Performance Measure List and Definitions", "December 2024", "",
                       "Performance Measure Topics and Definitions", "", "76", "", "\fIHS Clinical Reporting System",
                       "", "Version 25.0", "" ].freeze
  NBSP = "\u00A0"
  BOM = "\uFEFF"
  ZWSP = "\u200B"
  SOFT_HYPHEN = "\u00AD"
  FULLWIDTH_OWNER = "\uFF2F\uFF57\uFF4E\uFF45\uFF52"
  NO_PDF = "the CRS v26 PDF is not available (set ROOK_CRS_V26_PDF to its path): a skip is not a pass"

  def text(*lines) = lines.map { |line| "#{line}\n" }.join

  def with_tree(files)
    root = Dir.mktmpdir("contact-omission-")
    files.each do |relative, body|
      path = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, body)
    end
    yield root
  ensure
    FileUtils.rm_rf(root)
  end

  def offenses_for(files)
    with_tree(files) { |root| ContactOmission.offenses(root) }
  end

  def provenance_section(heading)
    lines = File.read(PROVENANCE, encoding: "UTF-8").lines
    start = lines.index { |line| line.strip == heading }
    refute_nil start, "PROVENANCE.md must have the heading #{heading.inspect}"
    body = lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }
    body.join
  end

  def provenance_sha256(heading)
    match = provenance_section(heading).match(SHA256_ROW)
    refute_nil match, "PROVENANCE.md #{heading.inspect} must have a sha256 row"
    match[1]
  end

  def filler(count) = Array.new(count) { |i| "Filler line #{i + 1} of measure logic." }

  # "<file>:<line>" of each offense, in order, without repeats (nil when an offense names no line).
  def locations(offenses) = offenses.map { |msg| msg[/\A(.+?:\d+): /, 1] }.uniq

  def marker_indexes(output) = output.lines.each_index.select { |i| output.lines[i].strip == MARKER }

  # Spec-side line classes, independent of ContactOmission.
  def spec_core(line)
    line.delete("\f").gsub(/\p{Cf}/, "").unicode_normalize(:nfkc).gsub(/\A[[:space:]]+|[[:space:]]+\z/, "")
  end

  def furniture?(line) = spec_core(line).match?(FURNITURE)

  # The components of the section number a section heading line starts with, or nil.
  def section_number(line) = spec_core(line).match(SECTION_HEADING)&.[](:number)&.split(".")&.map(&:to_i)

  # The text after the heading words (nil when the line is not an owner heading:
  # a line that runs on as prose and is not numbered with a section number).
  # Round 5: dot leaders and a page number after the heading words are no text,
  # and only a dotted section number makes a heading numbered.
  def owner_heading_rest(line)
    found = spec_core(line).match(OWNER_HEADING)
    return unless found
    return "" if found[:rest].match?(DOT_LEADERS)
    return unless found[:number].to_s.match?(SECTION_NUMBER_ONLY) || found[:rest].empty? ||
                  found[:rest].match?(/\A(?::| {2,}\S)/)

    found[:rest].strip
  end

  # The heading's own section number, or the nearest bare section number up to three lines above it.
  def owner_number(lines, index)
    own = spec_core(lines[index])[/\A\d{1,2}(?:\.\d{1,2})+(?![\d.])/]
    return own.split(".").map(&:to_i) if own

    above = lines[[ index - 3, 0 ].max...index].reverse.find { |line| spec_core(line).match?(/\A\d{1,2}(?:\.\d{1,2})+\z/) }
    above && section_number(above)
  end

  # A section heading ends a region with no owner number; with one, only a
  # heading of the same or a lesser depth whose number is greater does.
  def ends_region?(line, owner)
    number = section_number(line)
    return false unless number

    owner.nil? || (number.size <= owner.size && (number <=> owner) == 1)
  end

  def spec_lines(body) = body.dup.force_encoding(Encoding::UTF_8).scrub.split(/\r\n|\r|\n/)

  # The offense locations of a tree, without those on a bare Owner and Contact
  # heading line: whether the lint also flags the heading of a region that is
  # not clean is left to the implementation.
  def flagged(files)
    locations(offenses_for(files)).reject do |location|
      path, number = location.to_s.match(/\A(.+):(\d+)\z/)&.captures
      path && owner_heading_rest(spec_lines(files.fetch(path))[number.to_i - 1].to_s)&.empty?
    end
  end

  # The omission replaces exactly the lines `marked` (1-based) and keeps every
  # other line byte for byte; the lint flags exactly those lines of the input,
  # and the omitted text lints clean.
  def assert_region(input, marked, note = nil)
    output = ContactOmission.omit(input)
    kept = input.lines.each_index.to_a - marked.map { |number| number - 1 }

    assert_equal marked, marker_indexes(output).map { |index| index + 1 }, "lines omitted: #{note || input.inspect}"
    assert_equal input.lines.values_at(*kept), output.lines.values_at(*kept), "lines kept: #{note || input.inspect}"
    assert_equal marked.map { |number| "spec/r.txt:#{number}" }, flagged("spec/r.txt" => input),
                 "lines flagged: #{note || input.inspect}"
    assert_empty offenses_for("spec/r.txt" => output), "omitted text lints clean: #{note || input.inspect}"
  end

  # Spec-side check, independent of ContactOmission: the lines (1-based) of
  # Owner and Contact headings that carry text other than the marker, and of
  # every line in an owner region (up to the section heading that ends it) that
  # is not blank, not page furniture and not the marker.
  def unmarked_owner_region_lines(body)
    lines = spec_lines(body)
    open = false
    owner = nil
    lines.each_with_index.filter_map do |line, index|
      if (rest = owner_heading_rest(line))
        open = true
        owner = owner_number(lines, index)
        next (index + 1 unless rest.empty? || rest.sub(/\A:[[:space:]]*/, "") == MARKER)
      end
      open &&= !ends_region?(line, owner)
      index + 1 if open && !spec_core(line).empty? && !furniture?(line) && spec_core(line) != MARKER
    end
  end

  def evidence_files
    Dir.glob("**/*", File::FNM_DOTMATCH, base: EVIDENCE_DIR).select { |f| File.file?(File.join(EVIDENCE_DIR, f)) }.sort
  end

  def read_utf8(path) = File.binread(path).force_encoding(Encoding::UTF_8)

  # --- the marker ---------------------------------------------------------

  def test_marker_is_the_fixed_string
    assert_equal MARKER, ContactOmission::MARKER
  end

  # --- omit: owner regions ------------------------------------------------

  def test_layout_owner_block_becomes_marker_with_indentation_kept
    input = text(
      "2.1.2     Diabetes: Synthetic Measure",
      "",
      "2.1.2.1   Owner and Contact",
      "#{INDENT}Program X: Jordan Sample, MPH",
      "",
      "2.1.2.2   National Reporting",
      "#{INDENT}NATIONAL (included in the synthetic report)"
    )
    expected = text(
      "2.1.2     Diabetes: Synthetic Measure",
      "",
      "2.1.2.1   Owner and Contact",
      "#{INDENT}#{MARKER}",
      "",
      "2.1.2.2   National Reporting",
      "#{INDENT}NATIONAL (included in the synthetic report)"
    )

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_unnumbered_v25_style_heading
    input = text(
      "[EVIDENCE EXTRACT — do not edit by hand]",
      "",
      "2.1.2.1",
      "",
      "Owner and Contact",
      "Dr. Avery Testperson; Jordan Sample, PharmD",
      "",
      "2.1.2.2",
      "",
      "National Reporting"
    )
    expected = text(
      "[EVIDENCE EXTRACT — do not edit by hand]",
      "",
      "2.1.2.1",
      "",
      "Owner and Contact",
      MARKER,
      "",
      "2.1.2.2",
      "",
      "National Reporting"
    )

    assert_equal expected, ContactOmission.omit(input)
  end

  # Fail closed: with no section heading after it, the region runs to the end of
  # the text, so every later content line is omitted and flagged.
  def test_owner_region_without_a_later_section_heading_runs_to_the_end_of_the_text
    assert_region text("Owner and Contact", "Avery Testperson, MD", "", "National Reporting", "", "NATIONAL (synthetic)"),
                  [ 2, 4, 6 ]
  end

  def test_two_line_owner_block_gets_one_marker_per_line
    input = text(
      "2.3.1.1   Owner and Contact",
      "#{INDENT}Program X: Jordan Sample, MPH, and",
      "#{INDENT}Avery Testperson, RN",
      "",
      "2.3.1.2   National Reporting"
    )
    output = ContactOmission.omit(input)

    assert_equal input.lines.size, output.lines.size
    assert_equal [ "#{INDENT}#{MARKER}\n", "#{INDENT}#{MARKER}\n" ], output.lines[1, 2]
    assert_equal input.lines.values_at(0, 3, 4), output.lines.values_at(0, 3, 4)
  end

  def test_three_line_owner_block_gets_one_marker_per_line
    input = text(
      "Owner and Contact",
      "Avery Testperson, MD",
      "  Jordan Sample, MPH",
      "\towner@example.org, (555) 010-0199",
      "",
      "2.1.2.2   National Reporting"
    )
    expected = text(
      "Owner and Contact",
      MARKER,
      "  #{MARKER}",
      "\t#{MARKER}",
      "",
      "2.1.2.2   National Reporting"
    )
    output = ContactOmission.omit(input)

    assert_equal expected, output
    assert_equal input.lines.size, output.lines.size
  end

  def test_owner_region_before_a_page_footer_keeps_footer_and_form_feed_line
    input = text(
      "2.4.1.1   Owner and Contact",
      "#{INDENT}Program X: Jordan Sample, MPH",
      FOOTER,
      PAGE_TITLE_LINE,
      "March 2026",
      "#{' ' * 46}12",
      HEADER,
      "",
      "2.4.1.2   National Reporting"
    )
    output = ContactOmission.omit(input)

    assert_equal "#{INDENT}#{MARKER}\n", output.lines[1]
    assert_equal input.lines[2..], output.lines[2..]
    assert_equal input.lines[0], output.lines[0]
  end

  def test_owner_region_runs_across_a_page_break
    input = text(
      "2.4.1.1   Owner and Contact",
      "#{INDENT}Program X: Jordan Sample, MPH, and",
      *PAGE_BREAK,
      "#{INDENT}Avery Testperson, RN",
      "",
      "2.4.1.2   National Reporting"
    )

    assert_region input, [ 2, 9 ]
    assert_equal [ "#{INDENT}#{MARKER}\n" ], ContactOmission.omit(input).lines.values_at(1, 8).uniq
  end

  def test_owner_region_runs_across_a_footer_that_follows_a_form_feed
    input = text("Owner and Contact", "Avery Testperson, MD", "\f#{FOOTER}", "Jordan Sample, MPH", "", "2.1.2.2")
    expected = text("Owner and Contact", MARKER, "\f#{FOOTER}", MARKER, "", "2.1.2.2")

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_owner_region_ends_at_a_section_heading_after_a_page_break
    input = text("2.4.1.1   Owner and Contact", "#{INDENT}Jordan Sample, MPH", *PAGE_BREAK,
                 "2.4.1.2   National Reporting", "#{INDENT}NATIONAL (synthetic)")

    assert_region input, [ 2 ]
  end

  # Round 2, reproduction 1: a second name after a blank line.
  def test_a_second_name_after_a_blank_line_is_in_the_region
    assert_region text("Owner and Contact", "Program: Avery Testperson", "", "Jordan Sample, MPH", "2.1.2.2",
                       "", "National Reporting"), [ 2, 4 ]
  end

  # Round 2, reproduction 2: a name after the marker and a blank line.
  def test_a_name_after_the_marker_and_a_blank_line_is_in_the_region
    input = text("2.1.1.1   Owner and Contact", "#{INDENT}#{MARKER}", "", "#{INDENT}Avery Testperson, RN", "",
                 "2.1.1.2 National Reporting")
    expected = text("2.1.1.1   Owner and Contact", "#{INDENT}#{MARKER}", "", "#{INDENT}#{MARKER}", "",
                    "2.1.1.2 National Reporting")

    assert_equal expected, ContactOmission.omit(input)
    assert_equal [ "spec/m.txt:4" ], flagged("spec/m.txt" => input)
    assert_empty offenses_for("spec/m.txt" => expected)
  end

  # Round 2, reproduction 3: the name sits after a whole plain page break whose
  # running header must be furniture, so the omission marks the name and nothing else.
  def test_a_name_after_a_plain_page_break_with_a_running_header_is_the_only_line_omitted
    input = text("2.1.2.1", "", "Owner and Contact", "", *PLAIN_PAGE_BREAK, "Program: Avery Testperson", "2.1.2.2",
                 "", "National Reporting")

    assert_region input, [ 17 ]
  end

  def test_a_region_that_paused_at_a_blank_line_still_covers_the_next_page
    input = text("Owner and Contact", "Avery Testperson, MD", "", *PAGE_BREAK, "Jordan Sample of the next page.",
                 "2.1.2.2")

    assert_region input, [ 2, 10 ]
  end

  # The superseded plain (non-layout) extract shape: the name sits after a blank
  # line, a page-furniture remnant and another blank line.
  def v25_remnant_shape(owner_line)
    text("2.1.2.1", "", "Owner and Contact", "", "Version 25.0", "", owner_line, "2.1.2.2", "",
         "National Reporting", "NATIONAL (included in the synthetic report)")
  end

  def test_name_after_a_page_remnant_is_omitted
    input = v25_remnant_shape("Program X: Jordan Sample, MPH")

    assert_equal v25_remnant_shape(MARKER), ContactOmission.omit(input)
  end

  def test_name_after_a_page_remnant_is_flagged_and_its_omission_is_clean
    input = v25_remnant_shape("Program X: Jordan Sample, MPH")

    assert_equal %w[spec/g.txt:7], flagged("spec/g.txt" => input)
    assert_empty offenses_for("spec/g.txt" => ContactOmission.omit(input))
    assert_empty offenses_for("spec/g.txt" => v25_remnant_shape(MARKER))
  end

  def test_name_after_a_blank_line_is_omitted
    input = text("2.1.2.1   Owner and Contact", "", "#{INDENT}Program X: Jordan Sample, MPH", "", "2.1.2.2   Next")
    expected = text("2.1.2.1   Owner and Contact", "", "#{INDENT}#{MARKER}", "", "2.1.2.2   Next")

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_name_line_starting_with_a_digit_is_inside_the_region
    assert_region text("Owner and Contact", "Jordan Sample, MPH", "2 Avery Testperson, RN", "2026 Example Office", "",
                       "2.1.2.2   Next"), [ 2, 3, 4 ]
  end

  def test_bare_dotted_section_number_ends_the_region
    assert_region text("Owner and Contact", "Jordan Sample, MPH", "2.1.2.2", "National Reporting"), [ 2 ]
  end

  # Known, accepted limit: a name placed after a section heading that directly
  # follows the Owner and Contact heading cannot be told from that subsection's
  # title, so neither the omission nor the lint sees it.
  def test_known_limit_a_line_after_the_next_section_heading_is_outside_the_region
    input = text("2.1.2.1   Owner and Contact", "2.1.2.2", "Avery Testperson", "", "NATIONAL (synthetic)")

    assert_equal input, ContactOmission.omit(input)
    assert_empty offenses_for("spec/k.txt" => input)
  end

  # --- amendment 4: where a region ends --------------------------------------

  # Round 3, reproduction 1: a name in the page-title column is not furniture.
  def test_a_name_in_the_page_title_column_is_omitted_and_flagged
    assert_region text("2.1.1.1   Owner and Contact", "Performance Measure List and Definitions   Avery Testperson",
                       "2.1.1.2 X"), [ 2 ]
  end

  # Round 3, reproduction 2: a line that looks like an earlier section heading.
  def test_a_lesser_section_number_does_not_end_a_numbered_region
    assert_region text("2.1.1.1   Owner and Contact", "2.1 Avery Testperson", "Jordan Sample", "2.1.1.2 X"), [ 2, 3 ]
  end

  def test_a_name_behind_an_earlier_section_number_after_the_marker_is_in_the_region
    [ [ "2.1.1.1   Owner and Contact" ], [ "2.1.1.1", "", "Owner and Contact" ] ].each do |head|
      input = text(*head, MARKER, "1.0 Jordan Sample", "2.1.1.2 X")
      expected = text(*head, MARKER, MARKER, "2.1.1.2 X")

      assert_equal expected, ContactOmission.omit(input), head.inspect
      assert_equal [ "spec/m.txt:#{head.size + 2}" ], flagged("spec/m.txt" => input), head.inspect
      assert_empty offenses_for("spec/m.txt" => expected), head.inspect
    end
  end

  def test_a_phone_number_is_not_a_section_number_and_ends_no_region
    assert_region text("Owner and Contact", "555.010.0199", "Jordan Sample", "", "2.1.2.2", "Body text"), [ 2, 3 ]
    assert_region text("2.1.1.1   Owner and Contact", "555.010.0199", "Jordan Sample", "100.2 Avery Testperson",
                       "2.1.1.2   Next"), [ 2, 3, 4 ]
  end

  # With the owner number 2.1.1.1, a section heading ends the region only when
  # its number is no deeper and is greater, compared component by component as
  # numbers. Leading whitespace and format characters do not hide a heading.
  ENDS_THE_2_1_1_1_REGION = [
    "2.1.1.2 Next", "2.1.1.2", "2.1.1.10   Next", "2.1.2 Next", "2.1.2", "2.2 Next", "2.10 Next", "3.0   Next",
    "10.1 Next", "   2.1.1.2   Next", "\t2.1.2 Next", "#{ZWSP}2.1.1.2 Next", "\f2.2   Next",
    "#{NBSP}2.1.1.2#{NBSP}Next", "#{BOM}2.1.1.2 Next", " #{ZWSP} 2.1.1.2"
  ].freeze

  KEEPS_THE_2_1_1_1_REGION_OPEN = [
    "2.1 Avery Testperson", "2.1", "1.0 Jordan Sample", "2.1.1 Avery Testperson", "2.1.1.1 Avery Testperson",
    "2.1.1.0 Avery Testperson", "2.1.0.9 Avery Testperson", "2.0 Avery Testperson", "1.9.9.9 Avery Testperson",
    "2.1.1.1.1 Avery Testperson", "555.010.0199", "2.1.1.200 Avery Testperson", "2.100 Avery Testperson",
    "2 Avery Testperson", "2.1.1.2Avery Testperson", "   2.1 Avery Testperson", "#{ZWSP}1.0 Jordan Sample"
  ].freeze

  def test_a_numbered_region_ends_at_a_greater_section_number_of_no_greater_depth
    ENDS_THE_2_1_1_1_REGION.each do |line|
      assert_region text("2.1.1.1   Owner and Contact", "#{INDENT}Avery Testperson", line, "Body text that stays."), [ 2 ],
                    line.inspect
    end
  end

  def test_a_numbered_region_stays_open_at_any_other_numbered_line
    KEEPS_THE_2_1_1_1_REGION_OPEN.each do |line|
      assert_region text("2.1.1.1   Owner and Contact", "#{INDENT}Avery Testperson", line, "Jordan Sample, MPH"),
                    [ 2, 3, 4 ], line.inspect
    end
  end

  # The plain extract shape: the section number sits on a line of its own, up
  # to three lines above the unnumbered heading.
  def test_an_unnumbered_heading_takes_the_bare_section_number_above_it
    [ [ "2.1.2.1", "", "Owner and Contact" ], [ "2.1.2.1", "Owner and Contact" ],
      [ "2.1.2.1", "", "", "Owner and Contact" ] ].each do |head|
      input = text(*head, "Avery Testperson", "2.1 Jordan Sample", "1.0 Jordan Sample", "2.1.2.2", "", "National Reporting")

      assert_region input, [ 1, 2, 3 ].map { |offset| head.size + offset }, head.inspect
    end
  end

  def test_without_an_owner_number_the_region_ends_at_the_first_section_heading
    [ [ "Owner and Contact" ], [ "2.1.2.1", "", "", "", "Owner and Contact" ],
      [ "2.1.2.1   Synthetic Measure", "", "Owner and Contact" ] ].each do |head|
      input = text(*head, "Avery Testperson", "2.1 National Reporting", "Body text that stays.")

      assert_region input, [ head.size + 1 ], head.inspect
    end
  end

  # Round 3, reproduction 3: an indented or zero-width-prefixed section heading
  # ends the region, so the omission wipes no body text after it.
  def test_an_indented_or_format_prefixed_section_heading_ends_an_unnumbered_region
    [ "   2.1.2.2   National Reporting", "#{ZWSP}2.1.2.2 National Reporting", "\t2.1.2.2" ].each do |line|
      assert_region text("Owner and Contact", "Avery Testperson", line, "   Body text that stays.", "More body text."), [ 2 ],
                    line.inspect
    end
  end

  def test_a_contact_information_region_ends_like_an_owner_region
    assert_region text("3.1   Contact Information", "  Ask Avery Testperson.", "2.5 Jordan Sample", "3.0 Jordan Sample",
                       "3.2   Next", "Body text that stays."), [ 2, 3, 4 ]
    assert_region text("Contact Information", "  Ask Avery Testperson.", "   3.2   Next", "Body text that stays."), [ 2 ]
  end

  # --- amendment 4: prose opens no region -------------------------------------

  def denominators_with(line)
    text("2.1.1.3 Denominators", "Patients with a synthetic visit in the period. See the note below.", line,
         "Denominator line one.", "Denominator line two.", "", "2.1.1.4 Numerators", "Numerator line.")
  end

  # Round 3, reproduction 3: a wrapped line of prose is not a heading, so the
  # denominator lines after it stay as they are.
  # Round 5, finding 3: the lint flags the prose line itself, and only that line.
  def test_prose_about_contact_information_opens_no_region_and_is_flagged
    [ "Contact information for the site is kept locally.", "contact information changes are not tracked here.",
      "Contact information is kept by each site, as the note says: see the local list." ].each do |line|
      input = denominators_with(line)

      assert_equal input, ContactOmission.omit(input), line
      assert_equal [ "spec/p.txt:3" ], locations(offenses_for("spec/p.txt" => input)), line
    end
  end

  # --- round 5, finding 1: a bare integer is not a heading number -------------

  # Round 5, finding 1 (test A): prose behind a bare integer opens no region, so
  # nothing after it is wiped; the lint flags the prose line and no later line.
  def test_prose_behind_a_bare_integer_opens_no_region_and_only_that_line_is_flagged
    [ "2 contact information sessions per year are offered.", "2 Owner and Contact Avery Testperson",
      "12 Contact Information (continued)" ].each do |line|
      input = denominators_with(line)

      assert_equal input, ContactOmission.omit(input), line
      assert_equal [ "spec/p.txt:3" ], locations(offenses_for("spec/p.txt" => input)), line
    end
  end

  # Round 5, finding 1 (test B): a heading behind a bare integer has no number to
  # compare, so its region ends at the first section heading.
  def test_a_heading_behind_a_bare_integer_ends_its_region_at_the_first_section_heading
    input = text("2 Owner and Contact", "#{INDENT}Avery Testperson", "2.1.2.2   National Reporting",
                 "#{INDENT}NATIONAL (included in the synthetic report)", "More body text that stays.")
    expected = text("2 Owner and Contact", "#{INDENT}#{MARKER}", "2.1.2.2   National Reporting",
                    "#{INDENT}NATIONAL (included in the synthetic report)", "More body text that stays.")

    assert_equal expected, ContactOmission.omit(input)
    assert_region input, [ 2 ]
    assert_region text("3 Contact Information", "  Ask Avery Testperson.", "1.1   Synthetic Section", "Body text that stays."),
                  [ 2 ]
  end

  # Round 5, finding 1: the bare section number above an unnumbered owner heading
  # still supplies the number when the heading sits behind a bare integer.
  def test_a_heading_behind_a_bare_integer_takes_the_bare_section_number_above_it
    input = text("2.1.2.1", "2 Owner and Contact", "Avery Testperson", "2.1 Jordan Sample", "2.1.2.2", "",
                 "National Reporting")

    assert_region input, [ 3, 4 ]
  end

  # Round 5, finding 1 (test C): a number that is no section number (a part of
  # three digits) cannot be compared, so the heading is not a clean heading: the
  # lint flags it, and no region runs past the next section heading because of it.
  def test_a_heading_behind_a_number_that_is_no_section_number_is_flagged_and_wipes_nothing_later
    [ "2.100.1 Owner and Contact", "2.1.1.200   Owner and Contact", "100.2 Contact Information" ].each do |heading|
      input = text(heading, "Avery Testperson", "2.1.2.2   National Reporting", "Body text that stays.",
                   "More body text.")
      found = locations(offenses_for("spec/n.txt" => input))

      assert_includes found, "spec/n.txt:1", heading
      assert_empty found - %w[spec/n.txt:1 spec/n.txt:2], heading
      assert_equal input.lines[2..], ContactOmission.omit(input).lines[2..], heading
    end
  end

  # These start like a heading but run on as prose: they open no region and
  # nothing is wiped. The lint may flag the line itself, never the lines after.
  def test_unnumbered_prose_that_starts_like_a_heading_opens_no_region
    [ "Owners and contacts are listed on the site.", "Owner and Contact (see Avery Testperson)",
      "Owner/Contact - Avery Testperson, RN", "Contact Information (continued)",
      "Owner and contact names are omitted from this synthetic extract." ].each do |line|
      input = denominators_with(line)

      assert_equal input, ContactOmission.omit(input), line
      assert_empty locations(offenses_for("spec/p.txt" => input)) - [ "spec/p.txt:3" ], line
    end
  end

  # --- page furniture (whole line, never a prefix) --------------------------

  FURNITURE_LINES = [
    "National GPRA/GPRAMA Report",
    "Performance Measure List and Definitions",
    *PAGE_TITLES.map { |title| "Performance Measure List and Definitions#{' ' * 20}#{title}" },
    "Performance Measure List and Definitions  Table of Contents",
    "Performance Measure Topics and Definitions",
    "IHS Clinical Reporting System",
    "IHS Clinical Reporting System (BGP)",
    "IHS Clinical Reporting System      Version 26.0",
    "\fIHS Clinical Reporting System",
    "\f  National GPRA/GPRAMA Report  ",
    "Version 25.0",
    "March 2026",
    "December 2024",
    "#{' ' * 46}76",
    "7"
  ].freeze

  NOT_FURNITURE_LINES = [
    "National GPRA/GPRAMA Reporting is led by Avery Testperson",
    "National GPRA/GPRAMA Report Avery Testperson",
    "IHS Clinical Reporting System Avery Testperson",
    "IHS Clinical Reporting System   Avery Testperson",
    "IHS Clinical Reporting System (BGP) Avery Testperson",
    "Performance Measure List and Definitions Avery Testperson",
    "Performance Measure List and Definitions   Avery Testperson",
    "Performance Measure List and Definitions#{' ' * 20}Synthetic Group",
    "Performance Measure List and Definitions   Acronyms Avery Testperson",
    "Performance Measure List and Definitions   Contact Information   Avery Testperson",
    "Performance Measure List and Definitions   Avery Testperson   Table of Contents",
    "Performance Measure List and Definitions   Table of Content",
    "Performance Measure List and Definitions Acronyms",
    "Performance Measure Topics and Definitions Avery Testperson",
    "Version 25.0 Avery Testperson",
    "Version 25",
    "March 2026 Avery Testperson",
    "Avery 2026",
    "12 Avery Testperson",
    "1234"
  ].freeze

  def test_page_furniture_in_a_region_is_kept_and_is_not_an_offense
    FURNITURE_LINES.each do |line|
      input = text("Owner and Contact", MARKER, "", line, "", "2.1.2.2   Next")

      assert_equal input, ContactOmission.omit(input), line.inspect
      assert_empty offenses_for("spec/f.txt" => input), line.inspect
    end
  end

  def test_a_line_that_only_starts_like_page_furniture_is_omitted_and_flagged
    NOT_FURNITURE_LINES.each do |line|
      assert_region text("Owner and Contact", "", line, "", "2.1.2.2   Next"), [ 3 ], line.inspect
    end
  end

  def test_body_prose_that_starts_like_a_footer_ends_nothing_and_is_kept_outside_a_region
    input = text("2.1.1.2   National Reporting", "National GPRA/GPRAMA Reporting covers this synthetic measure.",
                 "IHS Clinical Reporting System documents are public.")

    assert_equal input, ContactOmission.omit(input)
    assert_empty offenses_for("spec/p.txt" => input)
  end

  # --- owner headings -------------------------------------------------------

  HEADING_VARIANTS = [
    "Owner and Contact",
    "OWNER AND CONTACT",
    "Owners and Contacts",
    "Owner & Contact",
    "Owner/Contact",
    "Owner / Contact",
    "Owners/Contacts",
    "2.1.2.1   Owner/Contact",
    "owner  and\tcontact",
    "2.1.2.1#{NBSP}#{NBSP}Owner and Contact",
    "#{NBSP}Owner#{NBSP}and#{NBSP}Contact",
    "\f  2.1.2.1   Owner and Contact",
    "#{BOM}Owner and Contact",
    "Ow#{ZWSP}ner and Contact",
    "Owner#{ZWSP} and#{ZWSP} Contact",
    "Owner and Con#{SOFT_HYPHEN}tact",
    "#{ZWSP}2.1.2.1   Owner and Contact#{ZWSP}",
    "#{FULLWIDTH_OWNER} and Contact",
    "2.1.2.1   #{FULLWIDTH_OWNER} and Contact",
    "Owner\u3000and\u3000Contact"
  ].freeze

  def test_heading_variants_open_an_owner_region_and_stay_unchanged
    HEADING_VARIANTS.each do |heading|
      assert_region text(heading, "  Avery Testperson, MD", "", "2.1.2.2   Next"), [ 2 ], heading.inspect
    end
  end

  def test_heading_variants_followed_by_the_marker_pass
    HEADING_VARIANTS.each do |heading|
      input = text(heading, "  #{MARKER}", "", "2.1.2.2   Next")

      assert_empty offenses_for("spec/v.txt" => input), heading.inspect
      assert_equal input, ContactOmission.omit(input), heading.inspect
    end
  end

  # Anything after the heading words is trailing text, a lone colon included:
  # only the marker (after an optional colon) is accepted there. A numbered
  # heading may carry any trailing text; an unnumbered one is a heading only
  # when a colon or two or more spaces follow the heading words.
  TRAILING_TEXT_HEADINGS = {
    "Owner and Contact:" => "Owner and Contact #{MARKER}",
    "2.1.2.1   Owner/Contact :" => "2.1.2.1   Owner/Contact #{MARKER}",
    "Owner and Contact: Avery Testperson" => "Owner and Contact #{MARKER}",
    "Owner and Contact:Avery Testperson" => "Owner and Contact #{MARKER}",
    "2.1.2.1   Owner and Contact   Jordan Sample" => "2.1.2.1   Owner and Contact #{MARKER}",
    "  Owner/Contact  - Avery Testperson, RN" => "  Owner/Contact #{MARKER}",
    "OWNERS & CONTACTS   Jordan Sample" => "OWNERS & CONTACTS #{MARKER}",
    "2.1.2.1 Owner and Contact (see Avery Testperson)" => "2.1.2.1 Owner and Contact #{MARKER}",
    "2.1.2.1 Owner and Contact Avery Testperson" => "2.1.2.1 Owner and Contact #{MARKER}"
  }.freeze

  def test_text_on_the_heading_line_is_an_offense_and_the_omission_rewrites_the_line
    TRAILING_TEXT_HEADINGS.each do |heading, rewritten|
      input = text("Body text", heading, "", "2.1.2.2   National Reporting")
      expected = text("Body text", rewritten, "", "2.1.2.2   National Reporting")

      assert_equal [ "spec/h.txt:2" ], locations(offenses_for("spec/h.txt" => input)), heading
      assert_equal expected, ContactOmission.omit(input), heading
      assert_equal expected, ContactOmission.omit(expected), heading
      assert_empty offenses_for("spec/h.txt" => expected), heading
    end
  end

  def test_the_marker_on_the_heading_line_passes_with_or_without_a_colon
    [ "Owner and Contact #{MARKER}", "Owner and Contact: #{MARKER}", "2.1.2.1   Owner/Contact:#{MARKER}" ].each do |heading|
      assert_empty offenses_for("spec/h.txt" => text("Body text", heading, "", "2.1.2.2   Next")), heading
    end
  end

  def test_a_heading_with_trailing_text_still_opens_its_region
    input = text("Owner and Contact: Avery Testperson", "Jordan Sample, MPH", "", "2.1.2.2")
    expected = text("Owner and Contact #{MARKER}", MARKER, "", "2.1.2.2")

    assert_equal expected, ContactOmission.omit(input)
    assert_equal %w[spec/h.txt:1 spec/h.txt:2], locations(offenses_for("spec/h.txt" => input))
  end

  def test_owner_region_ended_by_next_numbered_section_heading
    input = text(
      "2.5.1.1   Owner and Contact",
      "#{INDENT}Program X: Jordan Sample, MPH",
      "#{INDENT}Avery Testperson, RN",
      "2.5.1.2   National Reporting",
      "#{INDENT}NATIONAL (included in the synthetic report)"
    )
    expected = text(
      "2.5.1.1   Owner and Contact",
      "#{INDENT}#{MARKER}",
      "#{INDENT}#{MARKER}",
      "2.5.1.2   National Reporting",
      "#{INDENT}NATIONAL (included in the synthetic report)"
    )

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_owner_region_does_not_stop_at_a_blank_line
    assert_region text("Owner and Contact", "Avery Testperson, MD", "   ",
                       "Jordan Sample appears in a later paragraph of the same region", "", "2.1.2.2",
                       "National Reporting"), [ 2, 4 ]
  end

  def test_owner_line_leading_form_feed_and_tabs_are_kept
    input = text("3.1.1   Owner and Contact", "\f \tAvery Testperson, MD", "")
    expected = text("3.1.1   Owner and Contact", "\f \t#{MARKER}", "")

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_several_owner_regions_in_one_text_are_all_omitted
    input = text(
      "2.1.1.1   Owner and Contact",
      "#{INDENT}Program X: Jordan Sample, MPH",
      "",
      "2.1.1.2   National Reporting",
      "",
      "2.1.2.1   Owner and Contact",
      "#{INDENT}Program Y: Avery Testperson, MD",
      "",
      "2.1.2.2   National Reporting"
    )
    output = ContactOmission.omit(input)

    assert_equal [ 1, 6 ], output.lines.each_index.select { |i| output.lines[i].strip == MARKER }
    refute_match(/Jordan Sample|Avery Testperson/, output)
  end

  def test_owner_heading_followed_by_a_section_heading_or_nothing_is_unchanged
    [ text("2.1.2.1   Owner and Contact", "", "2.1.2.2   National Reporting"),
      text("2.1.2.1   Owner and Contact", "2.1.2.2   National Reporting"),
      text("Owner and Contact", "", "Version 25.0", "", "2.1.2.2"),
      text("Body", "Owner and Contact"),
      text("Owner and Contact", "", *PAGE_BREAK),
      text("Owner and Contact", "", *PLAIN_PAGE_BREAK, "2.1.2.2", "", "National Reporting") ].each do |input|
      assert_equal input, ContactOmission.omit(input)
    end
  end

  def test_prose_that_mentions_owner_and_contact_is_not_a_heading
    input = text(
      "The Owner and Contact entry of each measure names a program.",
      "Avery Testperson wrote this synthetic sentence.",
      ""
    )

    assert_equal input, ContactOmission.omit(input)
  end

  # --- omit: Contact Information section ----------------------------------

  def contact_information_page
    text(
      "Acronym List ............................................................. 95",
      "Contact Information ...................................................... 97",
      "",
      HEADER,
      "",
      "",
      "Contact Information",
      "#{INDENT}If you have any questions, please contact the Synthetic Help Desk",
      "#{INDENT}(Avery Testperson).",
      "",
      "#{INDENT}Phone: (555) 010-0199 (toll free)",
      "#{INDENT}Web:     https://example.org/helpdesk/",
      "#{INDENT}Email: owner@example.org",
      "",
      "",
      FOOTER,
      "Performance Measure List and Definitions                    Contact Information",
      "March 2026",
      "#{' ' * 46}97",
      "\f"
    )
  end

  def test_contact_information_body_lines_become_markers
    input = contact_information_page
    output = ContactOmission.omit(input)
    marker_line = "#{INDENT}#{MARKER}\n"

    assert_equal input.lines.size, output.lines.size
    assert_equal [ marker_line, marker_line, "\n", marker_line, marker_line, marker_line, "\n", "\n" ],
                 output.lines[7, 8]
    assert_equal input.lines[0, 7], output.lines[0, 7]
    assert_equal input.lines[15..], output.lines[15..]
  end

  def test_contact_information_table_of_contents_line_is_untouched
    input = contact_information_page
    output = ContactOmission.omit(input)

    assert_equal "Contact Information ...................................................... 97\n",
                 output.lines[1]
    assert_equal "\n", output.lines[2]
    assert_equal input.lines[3], output.lines[3]
  end

  # Round 5, finding 2: a Contact Information table-of-contents line is a
  # heading. Unnumbered, its region runs to the first section heading; the
  # section-numbered table-of-contents entry that ends it is kept.
  def test_a_contact_information_table_of_contents_heading_opens_a_region
    assert_region text("Acronym List ..................... 95", "Contact Information ............... 97",
                       "Appendix A: Synthetic Codes ....... 99", "4.1   Synthetic Section .... 101",
                       "Body text that stays."), [ 3 ]
    assert_region text("4.1   Contact Information .... 97", "Appendix A: Synthetic Codes ....... 99",
                       "3.9   Avery Testperson", "4.2   Synthetic Section .... 101", "Body text that stays."), [ 2, 3 ]
  end

  # Round 5, finding 2: the shape of the committed rendering. Only blank lines
  # and page furniture stand between the table-of-contents heading and the
  # section heading that ends its region, so nothing changes and the lint is clean.
  def test_a_contact_information_table_of_contents_heading_before_page_furniture_is_clean
    input = text("Acronyms................................ 94", "Contact Information ........ 97", "", "", FOOTER,
                 "Performance Measure List and Definitions#{' ' * 20}Table of Contents", "March 2026", "#{' ' * 46}3",
                 "IHS Clinical Reporting System#{' ' * 20}Version 26.0", "", "", "1.0       Synthetic Report", "",
                 "1.1       Synthetic Measures", "#{INDENT}Body text that stays.")

    assert_equal input, ContactOmission.omit(input)
    assert_empty offenses_for("source/toc.txt" => input)
  end

  def test_contact_information_section_runs_to_end_of_text
    input = text("Contact Information", "", "  Phone: (555) 010-0199", "  Email: owner@example.org")
    expected = text("Contact Information", "", "  #{MARKER}", "  #{MARKER}")

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_contact_information_section_ends_at_a_section_heading
    input = text(
      "Contact Information",
      "  Phone: (555) 010-0199",
      "4.0    Synthetic Appendix",
      "  Body text that stays."
    )
    expected = text(
      "Contact Information",
      "  #{MARKER}",
      "4.0    Synthetic Appendix",
      "  Body text that stays."
    )

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_contact_information_heading_variants
    [ "Contact Information", "3.1   Contact Information", "CONTACT INFORMATION", "3.1 contact information",
      "Con#{ZWSP}tact Infor#{SOFT_HYPHEN}mation", "#{NBSP}Contact Information#{NBSP}" ].each do |heading|
      input = text("Body text", heading, "  Ask Avery Testperson at the Synthetic Help Desk.", "")

      assert_equal text("Body text", heading, "  #{MARKER}", ""), ContactOmission.omit(input), heading
      assert_equal [ "source/c.txt:3" ], locations(offenses_for("source/c.txt" => input)), heading
    end
  end

  CONTACT_TRAILING_TEXT_HEADINGS = {
    "Contact Information:" => "Contact Information #{MARKER}",
    "3.1 contact information:" => "3.1 contact information #{MARKER}",
    "Contact Information   Avery Testperson" => "Contact Information #{MARKER}",
    "3.1 Contact Information (continued)" => "3.1 Contact Information #{MARKER}",
    "Contact Information:  (continued)" => "Contact Information #{MARKER}",
    "3.1   Contact Information: Avery Testperson" => "3.1   Contact Information #{MARKER}"
  }.freeze

  def test_text_on_a_contact_information_heading_line_is_an_offense_and_is_rewritten
    CONTACT_TRAILING_TEXT_HEADINGS.each do |heading, rewritten|
      input = text("Body text", heading, "  Avery Testperson", "4.0    Synthetic Appendix")
      expected = text("Body text", rewritten, "  #{MARKER}", "4.0    Synthetic Appendix")

      assert_equal %w[source/c.txt:2 source/c.txt:3], locations(offenses_for("source/c.txt" => input)), heading
      assert_equal expected, ContactOmission.omit(input), heading
      assert_equal expected, ContactOmission.omit(expected), heading
      assert_empty offenses_for("source/c.txt" => expected), heading
    end
  end

  def test_contact_information_body_continues_after_a_page_footer
    input = text("Contact Information", "  Ask the Synthetic Help Desk", *PAGE_BREAK, "  (Avery Testperson).", "",
                 "  Web: https://example.org/helpdesk/", "4.0    Synthetic Appendix", "  Body text that stays.")
    output = ContactOmission.omit(input)

    assert_equal [ 1, 8, 10 ], marker_indexes(output)
    assert_equal input.lines.values_at(0, 2, 3, 4, 5, 6, 7, 9, 11, 12), output.lines.values_at(0, 2, 3, 4, 5, 6, 7, 9, 11, 12)
    assert_equal %w[source/c.txt:2 source/c.txt:9 source/c.txt:11], locations(offenses_for("source/c.txt" => input))
    assert_empty offenses_for("source/c.txt" => output)
  end

  def test_crlf_line_endings_are_preserved
    input = "Owner and Contact\r\nAvery Testperson, MD\r\n  Jordan Sample, MPH\r\n\r\n2.1.2.2\r\nBody text\r\n"
    expected = "Owner and Contact\r\n#{MARKER}\r\n  #{MARKER}\r\n\r\n2.1.2.2\r\nBody text\r\n"

    assert_equal expected, ContactOmission.omit(input)
    assert_equal "Contact Information\r\n  #{MARKER}", ContactOmission.omit("Contact Information\r\n  Ask Avery.")
    assert_equal "Owner and Contact #{MARKER}\r\n2.1.2.2\r\n",
                 ContactOmission.omit("Owner and Contact: Avery Testperson\r\n2.1.2.2\r\n")
  end

  # --- omit: purity -------------------------------------------------------

  def test_omit_is_idempotent
    [ contact_information_page,
      text("Owner and Contact", "Avery Testperson, MD", "  Jordan Sample, MPH", "", "Body"),
      text("2.1.2.1   Owner and Contact", "#{INDENT}Program X: Jordan Sample, MPH", FOOTER),
      text("Owner and Contact: Avery Testperson", "", *PLAIN_PAGE_BREAK, "Jordan Sample", "2.1.2.2"),
      text("3.1 Contact Information (continued)", "Avery Testperson", "IHS Clinical Reporting System Jordan Sample"),
      text("2.1.1.1   Owner and Contact", "2.1 Avery Testperson", "#{PAGE_TITLE_LINE} Jordan Sample", "2.1.1.2 Next") ]
      .each do |input|
      once = ContactOmission.omit(input)

      assert_equal once, ContactOmission.omit(once)
      assert_empty offenses_for("spec/i.txt" => once)
    end
  end

  def test_omit_is_deterministic_and_does_not_mutate_its_argument
    input = contact_information_page.freeze
    copy = input.dup

    assert_equal ContactOmission.omit(input), ContactOmission.omit(input)
    assert_equal copy, input
  end

  def test_text_without_owner_lines_is_returned_unchanged
    input = text(
      "2.1.2     Diabetes: Synthetic Measure",
      "",
      "#{INDENT}Denominator: synthetic patients, see Contact Information ..... 97",
      "\f2.1.3     Another Synthetic Measure",
      FOOTER
    )

    assert_equal input, ContactOmission.omit(input)
  end

  def test_trailing_newline_is_kept_and_not_added
    with_newline = "Owner and Contact\nAvery Testperson, MD\n"
    without_newline = "Owner and Contact\nAvery Testperson, MD"

    assert_equal "Owner and Contact\n#{MARKER}\n", ContactOmission.omit(with_newline)
    assert_equal "Owner and Contact\n#{MARKER}", ContactOmission.omit(without_newline)
    assert_equal "", ContactOmission.omit("")
  end

  # --- offenses (fail closed) ---------------------------------------------

  def extract_with_owner_line(owner_line)
    text(*filler(10), "Owner and Contact", owner_line, "", "2.1.2.2", "", "National Reporting")
  end

  def test_an_owner_name_line_fails_naming_file_and_line
    files = { "spec/x.txt" => extract_with_owner_line("Dr. Avery Testperson; Jordan Sample, PharmD") }
    offenses = offenses_for(files)

    assert(offenses.any? { |msg| msg.start_with?("spec/x.txt:12: ") }, offenses.join("\n"))
    assert_equal %w[spec/x.txt:12], flagged(files)
  end

  def test_an_offense_does_not_repeat_the_offending_name
    offenses = offenses_for(
      "spec/x.txt" => extract_with_owner_line("Dr. Avery Testperson"),
      "spec/y.txt" => text("Owner and Contact: Avery Testperson", "Owner: Avery Testperson", "Call Avery Testperson, 555-010-0199")
    )

    refute_empty offenses
    refute(offenses.any? { |msg| msg.include?("Testperson") }, "offense text must not echo the name")
  end

  def test_marker_lines_pass
    files = {
      "spec/x.txt" => extract_with_owner_line(MARKER),
      "source/layout.txt" => ContactOmission.omit(contact_information_page),
      "source/owner.txt" => text("2.1.2.1   Owner and Contact", "#{INDENT}#{MARKER}", "", "2.1.2.2   Next")
    }

    assert_empty offenses_for(files)
  end

  def test_each_unmarked_line_of_an_owner_region_is_an_offense
    body = text("2.1.2.1   Owner and Contact", "#{INDENT}#{MARKER}", "#{INDENT}Avery Testperson, RN", "", "2.1.2.2")

    assert_equal [ "source/layout.txt:3" ], flagged("source/layout.txt" => body)
  end

  def test_a_contact_information_body_line_fails
    body = text("Contact Information", "  Please ask the Synthetic Help Desk.", "", FOOTER)
    offenses = offenses_for("source/layout.txt" => body)

    assert_equal 1, offenses.size, offenses.join("\n")
    assert offenses.first.start_with?("source/layout.txt:2: "), offenses.first
  end

  def test_a_stray_email_line_elsewhere_fails
    body = text("Measure logic.", "", "Questions go to owner@example.org today.", "More logic.")
    offenses = offenses_for("spec/notes.txt" => body)

    assert_equal 1, offenses.size, offenses.join("\n")
    assert offenses.first.start_with?("spec/notes.txt:3: "), offenses.first
  end

  def test_a_stray_phone_line_elsewhere_fails
    body = text("Measure logic.", "Call (555) 010-0199 for help.", "Or 555-010-0198.", "Or 555.010-0197.", "Done.")
    offenses = offenses_for("spec/notes.txt" => body)

    assert_equal 3, offenses.size, offenses.join("\n")
    assert_equal %w[spec/notes.txt:2: spec/notes.txt:3: spec/notes.txt:4:],
                 offenses.map { |msg| msg[/\A\S+:\d+:/] }
  end

  def test_measure_numbers_and_dates_are_not_phone_numbers
    body = text("Performance period 2025-2026, codes 250.00-250.93, value 140-90.", "LOINC 4548-4 and 17856-6.")

    assert_empty offenses_for("spec/logic.txt" => body)
  end

  def test_owner_heading_followed_by_marker_section_heading_or_end_passes
    files = {
      "spec/dropped.txt" => text("Omitted lines: 4", "", "2.1.2.1   Owner and Contact", "", "2.1.2.2   Next"),
      "spec/at-end.txt" => text("Body", "Owner and Contact"),
      "spec/before-section.txt" => text("2.1.2.1   Owner and Contact", "2.1.2.2   National Reporting"),
      "spec/bare-number.txt" => text("Owner and Contact", "", "Version 25.0", "", "2.1.2.2", "", "National Reporting"),
      "spec/page-end.txt" => text("Owner and Contact", "", *PAGE_BREAK),
      "spec/plain-page.txt" => text("Owner and Contact", MARKER, "", *PLAIN_PAGE_BREAK, "2.1.2.2", "", "Next"),
      "spec/marked.txt" => text("Owner and Contact", "", "Version 25.0", "", MARKER, "2.1.2.2")
    }

    assert_empty offenses_for(files)
  end

  def test_every_unmarked_line_of_an_owner_region_fails_on_its_own_line
    files = {
      "spec/blank-then-name.txt" => text("Body", "Owner and Contact", "", "Avery Testperson, MD", "", "Body"),
      "spec/furniture-then-name.txt" => text("Owner and Contact", *PAGE_BREAK, "Jordan Sample, MPH"),
      "spec/unnumbered-title.txt" => text("Owner and Contact", "", "National Reporting")
    }

    assert_equal %w[spec/blank-then-name.txt:4 spec/blank-then-name.txt:6 spec/furniture-then-name.txt:8
                    spec/unnumbered-title.txt:3], flagged(files)
  end

  # Round 5, finding 3
  def test_prose_that_mentions_owner_and_contact_is_flagged
    input = text("The Owner and Contact entry of each measure names a program.", "")

    assert_equal [ "notes.md:1" ], locations(offenses_for("notes.md" => input))
    assert_equal input, ContactOmission.omit(input)
  end

  # --- offenses: the catch-all for unrecognised owner and contact lines ------

  # Round 5, finding 3: prose that mentions an owner or contact word. It opens no
  # region, and the lint flags the line (moved here from NOT_CATCH_ALL_LINES).
  PROSE_LINES = [
    "The Owner and Contact entry of each measure names a program.",
    "The measure owner is named in the published document.",
    "Contact the Synthetic Help Desk with questions.",
    "Contacts are recorded in the published document.",
    "Numerator: patients whose owner of record changed in the period.",
    "Each site keeps its own contacts: see the local list.",
    "Patients in contact with the clinic twice in the period.",
    "The steward of the synthetic data set is the site.",
    "Stewardship and ownership are not CRS fields."
  ].freeze

  CATCH_ALL_LINES = [
    "Measure Owner and Contact",
    "MEASURE OWNER",
    "measure owner: Avery Testperson",
    "Owner:",
    "Owner: Avery Testperson",
    "Owners:",
    "OWNER",
    "Owner",
    "Owner Avery Testperson",
    "  Owner – Avery Testperson",
    "2.1.2.1   Owner",
    "2.1.2.1 Owner: Avery Testperson",
    "Ow#{ZWSP}ner: Avery Testperson",
    "#{NBSP}Owner:#{NBSP}Avery Testperson",
    "Contact:",
    "Contact: Avery Testperson",
    "Contacts:",
    "Contact",
    "contacts",
    "2.1.2.1   Contact:",
    "Con#{SOFT_HYPHEN}tact: Avery Testperson",
    "Measure Contacts",
    "Contact Info",
    "Contact Person: Avery Testperson",
    "Point of Contact: Avery Testperson",
    "Point of contact Avery Testperson, RN, of the Synthetic Program",
    "Program Owner: Avery Testperson",
    "2.1.2.1   Program Owner: Avery Testperson",
    "Program Ow#{ZWSP}ner: Avery Testperson",
    "Measure Steward: Avery Testperson",
    "Measure Steward",
    "MEASURE STEWARD Avery Testperson, RN, of the Synthetic Program",
    "Stewards: Avery Testperson",
    "POC: Avery Testperson",
    "Program POC",
    "Site contact: Avery Testperson",
    "Primary Contact Avery Testperson",
    "Owned by Avery Testperson, RN, of the Synthetic Program",
    "owned by: Avery Testperson",
    "#{FULLWIDTH_OWNER}: Avery Testperson",
    "Owner and Contact (see Avery Testperson)",
    "Owner/Contact - Avery Testperson, RN",
    "Contact Information (continued)",
    # Round 5, finding 2: dot leaders and a page number exempt nothing but an exact heading.
    "Measure Owner ............ 12",
    "Owner: Avery Testperson ..... 9",
    "Owner and Contact Avery Testperson ..... 9",
    "Contact Information for Avery Testperson ..... 97",
    # Round 5, finding 3: names introduced by prose or longer labels.
    "Contact Information Avery Testperson",
    "Contact information for this measure:",
    "Point-of-Contact: Avery Testperson",
    "Contact-Info: Avery Testperson",
    "Measure Lead: Avery Testperson",
    "Responsible Party: Avery Testperson",
    "Prepared by Avery Testperson",
    "Data steward is Avery Testperson",
    "Authored by Avery Testperson",
    "Owner and Contact - Avery Testperson",
    *PROSE_LINES
  ].freeze

  # Round 5, finding 2: exactly an owner or contact heading, dot leaders and a page number.
  TABLE_OF_CONTENTS_HEADINGS = [
    "Owner and Contact ......................................... 9",
    "2.1.1.1 Owner and Contact ............ 9",
    "2.1.1.1   Owner and Contact ....9",
    "Contact Information ............................ 97"
  ].freeze

  # Round 5, findings 2 and 3: the prose lines moved to PROSE_LINES, `Measure
  # Owner ............ 12` moved to CATCH_ALL_LINES.
  NOT_CATCH_ALL_LINES = [
    "Omitted lines: 3413 (owner and contact names are not carried into extracts)",
    "Contactless visits count toward the synthetic denominator.",
    "Homeowner status is not a CRS field.",
    "provenance: pdftotext | rake evidence:omit_contacts FILE=<path>",
    "| Omission step | `rake evidence:render_v26 PDF=<path>` |",
    *TABLE_OF_CONTENTS_HEADINGS
  ].freeze

  # Round 5, finding 3: the words that make a line outside a region an offense,
  # as whole words in any letter case.
  OWNER_OR_CONTACT_WORDS = %w[owner owners owned ownership contact contacts contacted steward stewards stewardship
                              POC lead leads responsible prepared author authors authored].freeze

  # Round 5, finding 3: the reviewed fixed phrases of the committed evidence tree.
  OMITTED_LINES_HEADERS = [
    "Omitted lines: 3413 (owner and contact names are not carried into extracts)",
    "Omitted lines: 3177, 3178 (owner and contact names are not carried into extracts)"
  ].freeze
  PROVENANCE_SENTENCES = [ /\A\| Omission step \|/, /\ANames, e-mail addresses and phone numbers of measure owners and contacts/ ].freeze
  EXTRA_OWNER_OR_CONTACT_TEXT = [ " Contact Avery Testperson", " (owner: Avery Testperson)", " Prepared by Avery Testperson" ].freeze

  def test_unrecognised_owner_or_contact_lines_are_offenses
    CATCH_ALL_LINES.each do |line|
      found = locations(offenses_for("spec/f.txt" => text("Body text", line, "", "2.1.2.2   National Reporting")))

      assert_equal [ "spec/f.txt:2" ], found, line.inspect
    end
  end

  def test_an_unrecognised_owner_heading_is_flagged_even_when_a_name_follows_on_the_next_line
    [ "Measure Owner and Contact", "Owner:", "Contact:" ].each do |line|
      found = locations(offenses_for("spec/f.txt" => text("Body text", line, "Avery Testperson", "2.1.2.2   Next")))

      assert_includes found, "spec/f.txt:2", line
    end
  end

  # Round 5, finding 3: prose opens no region and wipes nothing, but the lint
  # flags exactly the prose line.
  def test_prose_that_mentions_owners_and_contacts_is_flagged_and_opens_no_region
    PROSE_LINES.each do |line|
      input = denominators_with(line)

      assert_equal input, ContactOmission.omit(input), line
      assert_equal [ "spec/p.txt:3" ], locations(offenses_for("spec/p.txt" => input)), line
    end
  end

  # Round 5, findings 2 and 3: what the catch-all leaves alone. Each line is
  # linted on its own, because a table-of-contents heading opens a region.
  def test_lines_that_are_not_owner_or_contact_lines_are_not_caught
    NOT_CATCH_ALL_LINES.each do |line|
      input = text("Body text", line, "", "2.1.2.2   National Reporting")

      assert_empty offenses_for("spec/prose.txt" => input), line
      assert_equal input, ContactOmission.omit(input), line
    end
  end

  # Round 5, finding 3: a name on the line after a label the lint does not know.
  def test_a_name_introduced_by_prose_is_flagged_naming_file_and_line
    input = text("Body text", "Contact information for this measure:", "Avery Testperson", "2.1.2.2   Next")
    offenses = offenses_for("spec/f.txt" => input)

    assert(offenses.any? { |msg| msg.start_with?("spec/f.txt:2: ") }, offenses.join("\n"))
    assert_equal input, ContactOmission.omit(input)
  end

  # Round 5, finding 3: every word of the list, in any letter case, and with
  # hyphens, slashes and punctuation separating words.
  def test_every_owner_or_contact_word_outside_a_region_is_an_offense
    OWNER_OR_CONTACT_WORDS.each do |word|
      [ "The synthetic entry was #{word} Avery Testperson.", "#{word.upcase} Avery Testperson of the synthetic program",
        "Synthetic co-#{word}: Avery Testperson", "Avery Testperson (#{word.capitalize}/reviewer) signed the synthetic entry.",
        "Signed by Avery Testperson, #{word}." ].each do |line|
        input = text("Body text", line, "More body text.", "2.1.2.2   National Reporting")

        assert_equal [ "spec/w.txt:2" ], locations(offenses_for("spec/w.txt" => input)), line
        assert_equal input, ContactOmission.omit(input), line
      end
    end
  end

  # Round 5, finding 3: a word that merely contains one of the words is none.
  def test_words_that_only_contain_an_owner_or_contact_word_are_not_caught
    input = text("Homeowner status and contactless visits are not CRS fields.",
                 "Misleading values, authorization dates and preparedness scores are synthetic.")

    assert_empty offenses_for("spec/w.txt" => input)
  end

  # Round 5, finding 3: the reviewed allow-list covers what the committed tree uses.
  def test_the_reviewed_fixed_phrases_of_the_committed_tree_are_not_caught
    sentences = File.read(PROVENANCE, encoding: "UTF-8").lines.map(&:chomp).grep(Regexp.union(PROVENANCE_SENTENCES))

    assert_equal PROVENANCE_SENTENCES.size, sentences.size, "PROVENANCE.md must hold both reviewed sentences"
    [ *OMITTED_LINES_HEADERS, *sentences, "provenance: pdftotext | rake evidence:omit_contacts FILE=<path>",
      "See test/support/contact_omission.rb for the rules." ].each do |line|
      assert_empty offenses_for("spec/a.txt" => text("Body text", line, "More body text.")), line[0, 40]
    end
  end

  # Round 5, finding 3: a reviewed phrase with extra text that holds another
  # owner or contact word is not accepted.
  def test_a_reviewed_fixed_phrase_with_extra_owner_or_contact_text_is_an_offense
    sentences = File.read(PROVENANCE, encoding: "UTF-8").lines.map(&:chomp).grep(Regexp.union(PROVENANCE_SENTENCES))
    phrases = [ *OMITTED_LINES_HEADERS, *sentences, "provenance: pdftotext | rake evidence:omit_contacts FILE=<path>",
                "See test/support/contact_omission.rb for the rules." ]

    refute_empty sentences
    phrases.product(EXTRA_OWNER_OR_CONTACT_TEXT).each do |phrase, extra|
      found = locations(offenses_for("spec/a.txt" => text("Body text", "#{phrase}#{extra}", "More body text.")))

      assert_equal [ "spec/a.txt:2" ], found, "#{phrase[0, 40]}...#{extra}"
    end
  end

  def test_an_unrecognised_label_is_flagged_even_when_a_name_follows_on_the_next_line
    [ "Measure Contacts", "Contact Info", "Measure Steward", "Point of Contact" ].each do |line|
      found = locations(offenses_for("spec/f.txt" => text("Body text", line, "Avery Testperson", "2.1.2.2   Next")))

      assert_includes found, "spec/f.txt:2", line
    end
  end

  # Round 5, finding 2 (was round 3, reproduction 6): an owner table-of-contents
  # line is a heading and is no offense. The numbered one ends at the next
  # table-of-contents entry, which is kept; the lines after the unnumbered one
  # are region lines up to the first section heading.
  def test_an_owner_table_of_contents_heading_opens_a_region_and_is_not_an_offense
    input = text("2.1.1 Synthetic Measure ................. 9", "2.1.1.1 Owner and Contact ............ 9",
                 "2.1.1.2 National Reporting ........... 9", "Owner and Contact ..................... 9",
                 "Appendix A: Synthetic Codes ........... 99", "Avery Testperson", "2.2 Synthetic Group ........... 10",
                 "Body text that stays.")

    assert_region input, [ 5, 6 ]
  end

  # Round 5, finding 2: each table-of-contents heading stays as it is and opens a region.
  def test_table_of_contents_headings_open_a_region_and_stay_unchanged
    TABLE_OF_CONTENTS_HEADINGS.each do |heading|
      assert_region text(heading, "  Avery Testperson", "", "9.1   Synthetic Section", "Body text that stays."), [ 2 ], heading
    end
  end

  # Round 5, finding 2: Unicode ellipsis leaders are dot leaders.
  def test_an_owner_heading_with_unicode_ellipsis_leaders_opens_a_region
    input = text("2.1.1.1 Owner and Contact \u2026\u2026 9", "Avery Testperson", "2.1.1.2 National Reporting ........ 9")
    expected = text("2.1.1.1 Owner and Contact \u2026\u2026 9", MARKER, "2.1.1.2 National Reporting ........ 9")

    assert_equal expected, ContactOmission.omit(input)
    assert_region input, [ 2 ]
    assert_empty offenses_for("source/toc.txt" => expected)
  end

  # --- offenses: which files ------------------------------------------------

  def test_files_are_linted_recursively_in_sorted_order
    files = {
      "b/deep/c.txt" => text("Owner and Contact", "Jordan Sample, MPH"),
      "a.txt" => text("Body", "Owner and Contact", "Avery Testperson, MD"),
      "b/clean.txt" => text("Owner and Contact", MARKER)
    }

    assert_equal %w[a.txt:3 b/deep/c.txt:2], flagged(files)
  end

  def test_a_missing_root_is_an_offense
    missing = File.join(Dir.tmpdir, "contact-omission-missing-#{Process.pid}-#{rand(1_000_000)}")

    refute_path_exists missing
    refute_empty ContactOmission.offenses(missing)
  end

  def test_an_empty_root_is_an_offense
    Dir.mktmpdir("contact-omission-empty-") do |root|
      refute_empty ContactOmission.offenses(root)
    end
  end

  # Round 3, reproduction 7.
  def test_an_empty_directory_is_an_offense_naming_it
    with_tree("ok.txt" => text("Body"), "sub/real.txt" => text("Body")) do |root|
      FileUtils.mkdir_p(File.join(root, "sub/empty"))
      FileUtils.mkdir_p(File.join(root, ".hidden-empty"))
      FileUtils.mkdir_p(File.join(root, "outer/inner"))
      offenses = ContactOmission.offenses(root)

      assert_equal %w[.hidden-empty outer/inner sub/empty], offenses.map { |msg| msg[/\A[^:]+/].chomp("/") }.sort,
                   offenses.join("\n")
    end
  end

  def test_a_root_holding_only_an_empty_directory_is_not_clean
    Dir.mktmpdir("contact-omission-hollow-") do |root|
      FileUtils.mkdir_p(File.join(root, "spec"))

      refute_empty ContactOmission.offenses(root)
    end
  end

  def test_committed_evidence_has_no_empty_directory
    empty = Dir.glob("**/*/", File::FNM_DOTMATCH, base: EVIDENCE_DIR).select { |dir| Dir.empty?(File.join(EVIDENCE_DIR, dir)) }

    assert_empty empty
  end

  def test_every_file_is_linted_whatever_its_name
    names = %w[notes.md data.json UPPER.TXT extensionless .dotfile .hidden/deep/x.txt sub/.env sub/table.csv]
    files = names.to_h { |name| [ name, text("Body", "Owner and Contact", "Avery Testperson, MD") ] }

    assert_equal names.sort.map { |name| "#{name}:3" }, flagged(files)
  end

  def test_a_clean_tree_of_mixed_file_names_passes
    names = %w[notes.md data.json UPPER.TXT extensionless .hidden/deep/x.txt]

    assert_empty offenses_for(names.to_h { |name| [ name, text("Body", "Owner and Contact", MARKER) ] })
  end

  def test_a_zero_byte_file_is_an_offense
    offenses = offenses_for("ok.txt" => text("Body"), "sub/empty.txt" => "")

    assert_equal 1, offenses.size, offenses.join("\n")
    assert offenses.first.start_with?("sub/empty.txt:"), offenses.first
  end

  def test_a_file_with_no_text_is_an_offense
    { "blank.txt" => " \n\t\n\f\n", "newlines.txt" => "\n\r\n", "bom.txt" => BOM, "bom-blank.txt" => "#{BOM}\n \n",
      "invisible.txt" => "#{NBSP}\n#{ZWSP}\n#{SOFT_HYPHEN}" }.each do |name, body|
      offenses = offenses_for("ok.txt" => text("Body"), "sub/#{name}" => body)

      assert_equal 1, offenses.size, "#{name}: #{offenses.join("\n")}"
      assert offenses.first.start_with?("sub/#{name}:"), offenses.first
    end
  end

  def test_symlinks_are_offenses_and_are_not_followed
    Dir.mktmpdir("contact-omission-outside-") do |outside|
      File.write(File.join(outside, "names.txt"), text("Owner and Contact", "Avery Testperson, MD"))
      with_tree("ok.txt" => text("Body"), "sub/real.txt" => text("Body")) do |root|
        File.symlink(File.join(root, "ok.txt"), File.join(root, "link.txt"))
        File.symlink(outside, File.join(root, "linked-dir"))
        File.symlink(File.join(outside, "names.txt"), File.join(root, "sub/linked-names.txt"))
        File.symlink(File.join(root, "absent.txt"), File.join(root, "sub/dangling.txt"))
        offenses = ContactOmission.offenses(root)

        assert_equal %w[link.txt linked-dir sub/dangling.txt sub/linked-names.txt], offenses.map { |msg| msg[/\A[^:]+/] }.sort,
                     offenses.join("\n")
        assert_equal 4, offenses.size, "one offense per symlink, nothing read through one"
      end
    end
  end

  def test_a_root_holding_only_a_symlink_is_not_clean
    Dir.mktmpdir("contact-omission-outside-") do |outside|
      File.write(File.join(outside, "clean.txt"), text("Body"))
      Dir.mktmpdir("contact-omission-links-") do |root|
        File.symlink(outside, File.join(root, "evidence"))

        refute_empty ContactOmission.offenses(root)
      end
    end
  end

  def test_a_fifo_is_an_offense_and_is_never_opened
    with_tree("ok.txt" => text("Body")) do |root|
      File.mkfifo(File.join(root, "pipe.txt"))
      offenses = Timeout.timeout(20) { ContactOmission.offenses(root) }

      assert_equal 1, offenses.size, offenses.join("\n")
      assert offenses.first.start_with?("pipe.txt:"), offenses.first
    end
  end

  def not_utf8_bodies
    {
      "utf16.txt" => "\xFF\xFE".b + "Owner and Contact\nAvery Testperson, MD\n".encode("UTF-16LE").b,
      "invalid.txt" => "Body \xC3\x28 and \xFF line\n".b,
      "nul.txt" => "Body\0line\n".b,
      "latin1.txt" => "Avery Testperson \xE9\n".b
    }
  end

  def test_files_that_are_not_utf8_text_are_offenses_not_crashes
    not_utf8_bodies.each do |name, body|
      offenses = offenses_for("ok.txt" => text("Body — with a dash"), name => body)

      assert_equal 1, offenses.size, "#{name}: #{offenses.join("\n")}"
      assert offenses.first.start_with?("#{name}:"), offenses.first
      assert_includes offenses.first, "not UTF-8 text"
      refute_includes offenses.first, "Testperson"
    end
  end

  def test_lint_does_not_depend_on_the_locale_encoding
    external = Encoding.default_external
    verbose = $VERBOSE
    $VERBOSE = nil
    Encoding.default_external = Encoding::US_ASCII
    dash = { "dash.txt" => text("Body — with a dash", "Owner and Contact", "Ávery Testperson") }

    offenses = offenses_for(not_utf8_bodies.merge(dash))

    assert_equal %w[dash.txt:3], flagged(dash)
    assert_includes locations(offenses), "dash.txt:3"
    assert_equal not_utf8_bodies.size, offenses.count { |msg| msg.include?("not UTF-8 text") }
    assert_equal text("Bódy", "Owner and Contact", MARKER), ContactOmission.omit(text("Bódy", "Owner and Contact", "Ávery"))
  ensure
    Encoding.default_external = external
    $VERBOSE = verbose
  end

  def test_a_utf8_bom_before_the_heading_is_ignored
    found = locations(offenses_for("bom.txt" => "#{BOM}Owner and Contact\nAvery Testperson, MD\n"))

    assert_includes found, "bom.txt:2"
    assert_empty offenses_for("bom.txt" => "#{BOM}Owner and Contact\n#{MARKER}\n")
  end

  def test_cr_only_and_crlf_line_endings_are_linted_line_by_line
    cr = "Body\rOwner and Contact\rAvery Testperson, MD\r\r2.1.2.2\rBody\r"
    crlf = "Body\r\nOwner and Contact\r\nAvery Testperson, MD\r\n\r\n2.1.2.2\r\nCall 555-010-0199.\r\n"

    assert_equal %w[cr.txt:3], flagged("cr.txt" => cr)
    assert_equal %w[crlf.txt:3 crlf.txt:6], flagged("crlf.txt" => crlf)
    assert_empty offenses_for("cr.txt" => "Body\rOwner and Contact\r#{MARKER}\r\r2.1.2.2\rBody\r")
  end

  # --- offenses: phone numbers ----------------------------------------------

  def test_phone_number_forms_are_flagged
    body = text("Measure logic.", "Call 555.010.0199 today.", "Call 555 010 0199 today.", "Call +1 555 010 0199.",
                "Call (555) 010-0199.", "Fax 5550100199", "Dial 5550100199.", "Phone:5550100199", "Done.")

    assert_equal (2..8).map { |line| "spec/phones.txt:#{line}" }, locations(offenses_for("spec/phones.txt" => body))
  end

  PHONE_FORMS = [
    "555\u2013010\u20130199",
    "555\u2010010\u20100199",
    "555\u2011010\u20110199",
    "555\u2012010\u20140199",
    "(555) 010\u20150199",
    "1-555-010-0199",
    "1 555 010 0199",
    "1.555.010.0199",
    "+1-555-010-0199",
    "+1 (555) 010-0199",
    "555-010-0199x12",
    "555-010-0199 x12",
    "555-010-0199 ext 12",
    "555/010-0199",
    "555/010/0199"
  ].freeze

  def test_phone_numbers_with_other_separators_prefixes_and_extensions_are_flagged
    PHONE_FORMS.each do |phone|
      [ "Call #{phone} today.", phone, "Phone:#{phone}" ].each do |line|
        found = locations(offenses_for("spec/phones.txt" => text("Measure logic.", line, "Done.")))

        assert_equal [ "spec/phones.txt:2" ], found, line.inspect
      end
    end
  end

  # Round 3, reproduction 5.
  SPACED_AND_E164_PHONES = [
    "555 - 010 - 0199",
    "555 – 010 – 0199",
    "(555) 010 - 0199",
    "+15550100199",
    "Tel +15550100199",
    "Tel:+15550100199",
    "+445550100199",
    "+123456789012345"
  ].freeze

  def test_spaced_and_e164_phone_numbers_are_flagged
    SPACED_AND_E164_PHONES.each do |phone|
      [ "Call #{phone} today.", phone ].each do |line|
        found = locations(offenses_for("spec/phones.txt" => text("Measure logic.", line, "Done.")))

        assert_equal [ "spec/phones.txt:2" ], found, line.inspect
      end
    end
  end

  def test_spaced_ranges_and_signed_values_are_not_phone_numbers
    body = text("Ages 5 - 17 and 18 - 64, doses 100 - 200 - 300 mg, change +12 or +1500 from baseline.",
                "Codes 250.00 - 250.93, CPT 59000 - 59076, pages 79 - 83, period 2025 - 2026.")

    assert_empty offenses_for("spec/codes.txt" => body)
  end

  UNICODE_EMAILS = [ "josé@example.org", "ávery.testperson@example.org", "owner@exämple.org",
                     "owner@example.örg", "josé+crs@mail.example.org" ].freeze

  def test_an_email_address_with_unicode_letters_is_flagged
    UNICODE_EMAILS.each do |address|
      [ "Questions go to #{address} today.", address, "Email:#{address}" ].each do |line|
        offenses = offenses_for("spec/notes.txt" => text("Measure logic.", line, "Done."))

        assert_equal [ "spec/notes.txt:2" ], locations(offenses), line.inspect
        refute(offenses.any? { |msg| msg.include?("example") }, "offense text must not echo the address")
      end
    end
  end

  def test_hashes_code_ranges_and_code_lists_are_not_phone_numbers
    digest = "9f5550100199ab#{'0123456789abcdef' * 3}c4"
    body = text("| sha256 | `#{digest}` |", "sha256 5550100199ab#{'c' * 52}", "\"sha256\": \"#{'d' * 54}5550100199\"",
                "CPT 59000-59076, 59100-59160, 99201-99215", "POV 194, 197, 200-202, 250.00-250.93",
                "Bytes 709433, pages 100, retrieved 2026-12-11", "Version 26.0, March 2026",
                "Dates 2026-12-11, 2025-10-01 through 2026-09-30, 12/11/2026 and 10/01/2025-09/30/2026",
                "CPT 59000\u201359076, ICD 250.00\u2013250.93, lines 3410-3566, pages 79-83",
                "1 of 100 pages, 3 or 4 codes, 1-2 visits, 194/197/200")

    assert_equal 64, digest.size
    assert_empty offenses_for("spec/codes.txt" => body)
  end

  # --- the committed tree -------------------------------------------------

  def test_committed_evidence_has_no_owner_or_contact_lines
    offenses = ContactOmission.offenses(EVIDENCE_DIR)

    assert_empty offenses, "name lint over docs/measures/evidence:\n#{offenses.join("\n")}"
  end

  def test_committed_rendering_is_a_fixed_point_of_omit
    committed = read_utf8(RENDERING)

    assert_equal Digest::SHA256.hexdigest(committed), Digest::SHA256.hexdigest(ContactOmission.omit(committed)),
                 "GPRAMeasuresV260.txt must already be the output of the omission step"
  end

  def test_committed_rendering_keeps_its_owner_headings_and_carries_the_marker
    lines = read_utf8(RENDERING).lines

    refute_empty(lines.select { |line| line.strip.match?(OWNER_HEADING) })
    assert_includes lines.map(&:strip), MARKER
  end

  def test_every_committed_evidence_file_is_a_fixed_point_of_omit
    changed = evidence_files.reject do |relative|
      body = read_utf8(File.join(EVIDENCE_DIR, relative))
      body.valid_encoding? && ContactOmission.omit(body) == body
    end

    refute_empty evidence_files
    assert_empty changed, "files under docs/measures/evidence that the omission step would still change"
  end

  # Fails closed without ContactOmission: names only file and line, never the text.
  def test_every_committed_owner_region_holds_only_markers
    unmarked = evidence_files.flat_map do |relative|
      unmarked_owner_region_lines(read_utf8(File.join(EVIDENCE_DIR, relative))).map { |line| "#{relative}:#{line}" }
    end

    assert_empty unmarked, "lines of an Owner and Contact region that are not the omission marker (or headings carrying text)"
  end

  def test_committed_evidence_holds_only_regular_files_with_text
    entries = Dir.glob("**/*", File::FNM_DOTMATCH, base: EVIDENCE_DIR).reject { |entry| File.basename(entry) == "." }
    odd = entries.reject do |entry|
      stat = File.lstat(File.join(EVIDENCE_DIR, entry))
      stat.directory? || (stat.file? && !spec_core(read_utf8(File.join(EVIDENCE_DIR, entry)).scrub).empty?)
    end

    assert_empty odd, "entries under docs/measures/evidence that are not directories or regular files with text"
  end

  # --- provenance and reproducibility -------------------------------------

  def test_provenance_records_the_pdftotext_version
    assert_match(/^\|\s*pdftotext\s*\|\s*[^|\s][^|]*\|\s*$/, provenance_section(TEXT_HEADING))
  end

  def test_provenance_records_the_omission_step
    assert_match(/^\|\s*Omission step\s*\|[^|]*rake evidence:render_v26[^|]*\|\s*$/,
                 provenance_section(TEXT_HEADING))
  end

  def test_evidence_rake_tasks_are_defined
    out, status = Open3.capture2e("bundle", "exec", "rake", "-P", chdir: REPO_ROOT)

    assert_predicate status, :success?, out
    %w[evidence:render_v26 evidence:omit_contacts evidence:contact_lint].each do |task|
      assert_match(/^rake #{Regexp.escape(task)}$/, out)
    end
  end

  # --- rake tasks, run on a scratch copy of the repo tree --------------------

  SCRATCH_RENDERING = "docs/measures/evidence/crs-v26/source/GPRAMeasuresV260.txt"
  SCRATCH_BODY = "synthetic committed rendering\n"
  SYNTHETIC_PAGE = [ "2.1.2.1   Owner and Contact", "          Program X: Avery Testperson, MD", "",
                     "2.1.2.2   National Reporting", "          NATIONAL — synthetic" ].freeze
  # Owner lines on lines 12 and 13.
  LONG_PAGE = [ *Array.new(10) { |i| "Synthetic body line #{i + 1}." }, "2.1.2.1   Owner and Contact",
                "          Program X: Avery Testperson, MD", "          Jordan Sample, MPH", "",
                "2.1.2.2   National Reporting" ].freeze
  LONG_PAGE_OMITTED = LONG_PAGE.dup.tap { |lines| lines[11] = lines[12] = "          #{MARKER}" }.map { |line| "#{line}\n" }.join.freeze
  # What the omission leaves behind here does not lint clean: an e-mail address
  # on line 5 and an owner label on line 6, both outside any region.
  OFFENDING_PAGE = [ "2.1.2.1   Owner and Contact", "          Program X: Avery Testperson, MD", "",
                     "2.1.2.2   National Reporting", "          Questions go to owner@example.org today.",
                     "          Program Owner: Jordan Sample" ].freeze

  # A scratch tree with its own Rakefile, a synthetic rendering, a synthetic
  # "PDF" and a PROVENANCE.md that records that PDF's sha256, so the tasks never
  # touch the committed rendering. Everything else is linked from the repo.
  def with_scratch_repo(rendering_sha: nil)
    Dir.mktmpdir("contact-omission-repo-") do |repo|
      (Dir.children(REPO_ROOT) - %w[.git docs tmp Rakefile]).each do |entry|
        File.symlink(File.join(REPO_ROOT, entry), File.join(repo, entry))
      end
      FileUtils.cp(File.join(REPO_ROOT, "Rakefile"), repo)
      pdf = File.join(repo, "synthetic.pdf")
      File.binwrite(pdf, "%PDF-1.4 synthetic, not a real document\n")
      FileUtils.mkdir_p(File.dirname(File.join(repo, SCRATCH_RENDERING)))
      File.write(File.join(repo, SCRATCH_RENDERING), SCRATCH_BODY)
      head, tail = File.read(PROVENANCE, encoding: "UTF-8").split(PDF_HEADING, 2)
      tail, text_section = tail.split(TEXT_HEADING, 2)
      text_section = text_section.sub(/`[0-9a-f]{64}`/, "`#{rendering_sha}`") if rendering_sha
      File.write(File.join(File.dirname(File.join(repo, SCRATCH_RENDERING)), "PROVENANCE.md"),
                 "#{head}#{PDF_HEADING}#{tail.sub(/`[0-9a-f]{64}`/, "`#{Digest::SHA256.file(pdf).hexdigest}`")}" \
                 "#{TEXT_HEADING}#{text_section}")
      yield repo, pdf
    end
  end

  # A stand-in pdftotext: reports `version` and prints a synthetic page. With
  # `version` nil the directory is empty, so pdftotext is not on PATH at all.
  def with_pdftotext(version, page = SYNTHETIC_PAGE)
    Dir.mktmpdir("contact-omission-bin-") do |bin|
      if version
        File.write(File.join(bin, "pdftotext"), <<~SH)
          #!/bin/sh
          if [ "$1" = "-v" ]; then echo "pdftotext version #{version}" >&2; exit 0; fi
          printf '%s\\n' #{page.map { |line| "'#{line}'" }.join(' ')}
        SH
        File.chmod(0o755, File.join(bin, "pdftotext"))
      end
      yield({ "PATH" => bin })
    end
  end

  # Runs a rake task of the tree at `repo` without relying on PATH for ruby or rake.
  def rake_in(repo, env, *args)
    Open3.capture2e(env, RbConfig.ruby, "-rbundler/setup", "-rrake", "-e", "Rake.application.run", *args, chdir: repo)
  end

  def recorded_pdftotext
    row = provenance_section(TEXT_HEADING).match(PDFTOTEXT_ROW)
    refute_nil row, "PROVENANCE.md must have a pdftotext row"
    row[1]
  end

  def render_v26_in_scratch(version, page: SYNTHETIC_PAGE, rendering_sha: nil)
    committed = Digest::SHA256.file(RENDERING).hexdigest
    with_scratch_repo(rendering_sha: rendering_sha) do |repo, pdf|
      out, status = with_pdftotext(version, page) { |env| rake_in(repo, env, "evidence:render_v26", "PDF=#{pdf}") }
      yield out, status, File.binread(File.join(repo, SCRATCH_RENDERING))
    end

    assert_equal committed, Digest::SHA256.file(RENDERING).hexdigest, "the committed rendering is never rewritten"
  end

  def test_render_v26_writes_the_omitted_rendering_of_the_recorded_pdf
    render_v26_in_scratch(recorded_pdftotext[/\S+\z/]) do |out, status, rendering|
      expected = SYNTHETIC_PAGE.dup.tap { |lines| lines[1] = "          #{MARKER}" }

      assert_predicate status, :success?, out
      assert_equal text(*expected).b, rendering
    end
  end

  # Round 3, reproduction 8: the task reports what it replaced, by line number only.
  def test_render_v26_prints_the_replaced_line_numbers_and_the_new_sha256
    render_v26_in_scratch(recorded_pdftotext[/\S+\z/], page: LONG_PAGE) do |out, status, rendering|
      sha256 = Digest::SHA256.hexdigest(LONG_PAGE_OMITTED)

      assert_predicate status, :success?, out
      assert_equal LONG_PAGE_OMITTED.b, rendering
      assert_includes out, sha256, "the new sha256 is printed"
      assert_empty %w[12 13] - out.scan(%r{(?<![\w./-])\d+(?![\w./-])}), "each replaced line number is printed as a number of its own"
      refute_match(/Testperson|Jordan Sample|Program X/, out, "numbers only, never the replaced text")
    end
  end

  def test_render_v26_says_whether_the_new_sha256_equals_the_recorded_one
    differs = /does not (?:equal|match)|not equal|differs|mismatch/i
    sha256 = Digest::SHA256.hexdigest(LONG_PAGE_OMITTED)
    render_v26_in_scratch(recorded_pdftotext[/\S+\z/], page: LONG_PAGE, rendering_sha: sha256) do |out, status, _|
      assert_predicate status, :success?, out
      assert_match(/PROVENANCE/, out)
      assert_match(/\b(?:equals|matches|same as)\b/i, out, "says the new sha256 equals the recorded one")
      refute_match(differs, out)
    end
    render_v26_in_scratch(recorded_pdftotext[/\S+\z/], page: LONG_PAGE, rendering_sha: "0" * 64) do |out, status, _|
      assert_predicate status, :success?, out
      assert_match(/PROVENANCE/, out)
      assert_match(differs, out, "says the new sha256 does not equal the recorded one")
    end
  end

  # Round 3, reproduction 8: the rendered text is linted as if it were the
  # committed file, and nothing is written when it is not clean.
  def test_render_v26_writes_nothing_when_the_rendered_text_does_not_lint_clean
    render_v26_in_scratch(recorded_pdftotext[/\S+\z/], page: OFFENDING_PAGE) do |out, status, rendering|
      refute_predicate status, :success?, "render_v26 must abort when the rendered text has an offense"
      assert_equal SCRATCH_BODY.b, rendering, "nothing written"
      assert_match(/GPRAMeasuresV260\.txt:5: /, out)
      assert_match(/GPRAMeasuresV260\.txt:6: /, out)
      refute_match(/Testperson|Jordan Sample|example\.org/, out, "offenses name file and line, never the text")
      refute_match(/rake aborted!|Errno::|\.rb:\d+:in /, out, "a clear message, not a crash with a backtrace")
    end
  end

  def test_render_v26_refuses_a_pdftotext_version_other_than_the_recorded_one
    render_v26_in_scratch("0.0.1") do |out, status, rendering|
      refute_predicate status, :success?, "render_v26 must abort on a pdftotext version mismatch"
      assert_match(/pdftotext is poppler 0\.0\.1\b.*#{Regexp.escape(recorded_pdftotext)}/, out,
                   "the message names the installed and the recorded version")
      refute_match(/rake aborted!|Errno::/, out)
      assert_equal SCRATCH_BODY.b, rendering, "nothing written"
    end
  end

  def test_render_v26_aborts_cleanly_when_pdftotext_is_not_on_the_path
    render_v26_in_scratch(nil) do |out, status, rendering|
      refute_predicate status, :success?, "render_v26 must abort without pdftotext"
      assert_match(/pdftotext/i, out)
      refute_match(/rake aborted!|Errno::|\.rb:\d+:in /, out, "a clear message, not a crash with a backtrace")
      assert_equal SCRATCH_BODY.b, rendering, "nothing written"
    end
  end

  def test_render_v26_refuses_a_pdf_other_than_the_recorded_one
    with_scratch_repo do |repo, pdf|
      File.binwrite(pdf, "%PDF-1.4 another synthetic document\n")
      out, status = with_pdftotext(recorded_pdftotext[/\S+\z/]) { |env| rake_in(repo, env, "evidence:render_v26", "PDF=#{pdf}") }

      refute_predicate status, :success?, out
      assert_match(/sha256/i, out)
      assert_equal SCRATCH_BODY.b, File.binread(File.join(repo, SCRATCH_RENDERING)), "nothing written"
    end
  end

  # The task reads and writes UTF-8 whatever the locale says.
  def test_omit_contacts_task_reads_and_writes_utf8_under_the_c_locale
    input = text("[EVIDENCE EXTRACT — do not edit by hand]", "", "Owner and Contact", "Ávery Testperson, MD", "",
                 "2.1.2.2", "", "NATIONAL — synthetic")
    expected = text("[EVIDENCE EXTRACT — do not edit by hand]", "", "Owner and Contact", MARKER, "", "2.1.2.2", "",
                    "NATIONAL — synthetic")
    Dir.mktmpdir("contact-omission-locale-") do |dir|
      file = File.join(dir, "extract.txt")
      File.binwrite(file, input)
      out, status = Open3.capture2e({ "LANG" => "C", "LC_ALL" => "C" }, "bundle", "exec", "rake",
                                    "evidence:omit_contacts", "FILE=#{file}", chdir: REPO_ROOT)

      assert_predicate status, :success?, out.scrub
      assert_equal expected.b, File.binread(file)
    end
  end

  def test_render_raises_when_pdftotext_fails
    Dir.mktmpdir("contact-omission-render-") do |dir|
      assert_raises(StandardError) { ContactOmission.render(File.join(dir, "absent.pdf")) }
    end
  end

  def test_re_rendering_the_published_pdf_reproduces_the_committed_sha256
    pdf = ENV["ROOK_CRS_V26_PDF"].to_s
    skip NO_PDF if pdf.empty?
    flunk "ROOK_CRS_V26_PDF is set but does not name a readable file" unless File.file?(pdf) && File.readable?(pdf)

    assert_equal provenance_sha256(PDF_HEADING), Digest::SHA256.file(pdf).hexdigest,
                 "the PDF is not the one recorded in PROVENANCE.md"
    rendered = ContactOmission.render(pdf)

    assert_equal provenance_sha256(TEXT_HEADING), Digest::SHA256.hexdigest(rendered)
    assert_equal Digest::SHA256.file(RENDERING).hexdigest, Digest::SHA256.hexdigest(rendered)
  end
end
