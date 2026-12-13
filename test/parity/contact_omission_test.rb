# frozen_string_literal: true

require "test_helper"
require "date"
require "digest"
require "fileutils"
require "open3"
require "tmpdir"
require_relative "../support/contact_omission"

# rook#245: committed CRS source renderings and extracts carry no staff names
# or contacts. Every name, e-mail and phone number in this file is invented.
class ContactOmissionTest < Minitest::Test
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  EVIDENCE_DIR = File.join(REPO_ROOT, "docs/measures/evidence").freeze
  SOURCE_DIR = File.join(EVIDENCE_DIR, "crs-v26/source").freeze
  RENDERING = File.join(SOURCE_DIR, "GPRAMeasuresV260.txt").freeze
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md").freeze
  PDF_HEADING = "## The published PDF (not committed)"
  TEXT_HEADING = "## The committed text rendering"
  SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  OWNER_HEADING = /\A(?:\d+(?:\.\d+)*[[:space:]]*)?owners?[[:space:]]+(?:and|&)[[:space:]]+contacts?(?<rest>.*)\z/i
  SECTION_HEADING = /\A\d+(?:\.\d+)+(?:[ \t]+\S.*)?\z/
  FURNITURE_PREFIXES = [ "National GPRA/GPRAMA Report", "Performance Measure List and Definitions",
                         "IHS Clinical Reporting System" ].freeze
  FURNITURE_LINE = /\A(?:Version \d+\.\d+|(?:#{Date::MONTHNAMES.compact.join('|')}) \d{4}|\d{1,3})\z/
  MARKER = "[owner and contact omitted]"
  FOOTER = "National GPRA/GPRAMA Report"
  INDENT = " " * 10
  HEADER = "\fIHS Clinical Reporting System (BGP)#{' ' * 20}Version 26.0".freeze
  PAGE_BREAK = [ FOOTER, "Performance Measure List and Definitions#{' ' * 20}Synthetic Group", "March 2026",
                 "#{' ' * 46}12", HEADER, "" ].freeze
  NBSP = " "
  BOM = "﻿"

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
    lines = File.read(PROVENANCE).lines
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

  def furniture?(line)
    core = line.delete("\f").strip
    FURNITURE_PREFIXES.any? { |prefix| core.start_with?(prefix) } || core.match?(FURNITURE_LINE)
  end

  # Spec-side check, independent of ContactOmission: the lines (1-based) of Owner
  # and Contact headings that carry text of their own or whose first line after
  # blank lines and page furniture is neither the marker nor a section heading.
  def unmarked_owner_headings(body)
    lines = body.delete_prefix(BOM).split(/\r\n|\r|\n/)
    lines.each_index.filter_map do |index|
      heading = lines[index].delete("\f").gsub(/\A[[:space:]]+|[[:space:]]+\z/, "").match(OWNER_HEADING)
      next unless heading

      after = lines[(index + 1)..].find { |line| !line.delete("\f").strip.empty? && !furniture?(line) }
      closed = after.nil? || after.strip == MARKER || after.match?(SECTION_HEADING)
      index + 1 unless heading[:rest].strip.empty? && closed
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

  # --- omit: owner blocks -------------------------------------------------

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
      "Owner and Contact",
      "Dr. Avery Testperson; Jordan Sample, PharmD",
      "",
      "National Reporting"
    )
    expected = text(
      "[EVIDENCE EXTRACT — do not edit by hand]",
      "",
      "Owner and Contact",
      MARKER,
      "",
      "National Reporting"
    )

    assert_equal expected, ContactOmission.omit(input)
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
      "National Reporting"
    )
    expected = text(
      "Owner and Contact",
      MARKER,
      "  #{MARKER}",
      "\t#{MARKER}",
      "",
      "National Reporting"
    )
    output = ContactOmission.omit(input)

    assert_equal expected, output
    assert_equal input.lines.size, output.lines.size
  end

  def test_owner_block_ended_by_page_footer_keeps_footer_and_form_feed_line
    input = text(
      "2.4.1.1   Owner and Contact",
      "#{INDENT}Program X: Jordan Sample, MPH",
      FOOTER,
      "Performance Measure List and Definitions                    Synthetic Group",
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

  def test_owner_block_continues_after_a_page_break
    input = text(
      "2.4.1.1   Owner and Contact",
      "#{INDENT}Program X: Jordan Sample, MPH, and",
      *PAGE_BREAK,
      "#{INDENT}Avery Testperson, RN",
      "",
      "2.4.1.2   National Reporting"
    )
    output = ContactOmission.omit(input)

    assert_equal [ 1, 8 ], marker_indexes(output)
    assert_equal [ "#{INDENT}#{MARKER}\n" ], output.lines.values_at(1, 8).uniq
    assert_equal input.lines.values_at(0, 2, 3, 4, 5, 6, 7, 9, 10), output.lines.values_at(0, 2, 3, 4, 5, 6, 7, 9, 10)
    assert_equal %w[source/p.txt:1 source/p.txt:2 source/p.txt:9], locations(offenses_for("source/p.txt" => input))
    assert_empty offenses_for("source/p.txt" => output)
  end

  def test_owner_block_continues_after_a_footer_that_follows_a_form_feed
    input = text("Owner and Contact", "Avery Testperson, MD", "\f#{FOOTER}", "Jordan Sample, MPH", "", "Body text")
    expected = text("Owner and Contact", MARKER, "\f#{FOOTER}", MARKER, "", "Body text")

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_owner_block_does_not_continue_past_a_page_break_into_a_section_heading
    input = text("2.4.1.1   Owner and Contact", "#{INDENT}Jordan Sample, MPH", *PAGE_BREAK,
                 "2.4.1.2   National Reporting", "#{INDENT}NATIONAL (synthetic)")
    output = ContactOmission.omit(input)

    assert_equal [ 1 ], marker_indexes(output)
    assert_equal input.lines[2..], output.lines[2..]
  end

  def test_owner_block_that_stopped_at_a_blank_line_does_not_resume_after_furniture
    input = text("Owner and Contact", "Avery Testperson, MD", "", *PAGE_BREAK, "Body text of the next page.")
    output = ContactOmission.omit(input)

    assert_equal [ 1 ], marker_indexes(output)
    assert_empty offenses_for("spec/x.txt" => output)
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

    assert_equal %w[spec/g.txt:3 spec/g.txt:7], locations(offenses_for("spec/g.txt" => input))
    assert_empty offenses_for("spec/g.txt" => ContactOmission.omit(input))
    assert_empty offenses_for("spec/g.txt" => v25_remnant_shape(MARKER))
  end

  def test_name_after_a_blank_line_is_omitted
    input = text("2.1.2.1   Owner and Contact", "", "#{INDENT}Program X: Jordan Sample, MPH", "", "2.1.2.2   Next")
    expected = text("2.1.2.1   Owner and Contact", "", "#{INDENT}#{MARKER}", "", "2.1.2.2   Next")

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_name_line_starting_with_a_digit_is_inside_the_block
    input = text("Owner and Contact", "Jordan Sample, MPH", "2 Avery Testperson, RN", "2026 Example Office", "",
                 "2.1.2.2   Next")
    expected = text("Owner and Contact", MARKER, MARKER, MARKER, "", "2.1.2.2   Next")

    assert_equal expected, ContactOmission.omit(input)
    assert_equal %w[spec/d.txt:1 spec/d.txt:2 spec/d.txt:3 spec/d.txt:4], locations(offenses_for("spec/d.txt" => input))
  end

  def test_bare_dotted_section_number_ends_the_block
    input = text("Owner and Contact", "Jordan Sample, MPH", "2.1.2.2", "National Reporting")
    expected = text("Owner and Contact", MARKER, "2.1.2.2", "National Reporting")

    assert_equal expected, ContactOmission.omit(input)
  end

  HEADING_VARIANTS = [
    "Owner and Contact:",
    "OWNER AND CONTACT",
    "Owners and Contacts",
    "Owner & Contact",
    "owner  and\tcontact",
    "2.1.2.1#{NBSP}#{NBSP}Owner and Contact",
    "#{NBSP}Owner#{NBSP}and#{NBSP}Contact",
    "\f  2.1.2.1   Owner and Contact",
    "#{BOM}Owner and Contact",
    "Owner and Contact   Jordan Sample",
    "Owner and Contact: Jordan Sample"
  ].freeze

  def test_heading_variants_open_an_owner_block
    HEADING_VARIANTS.each do |heading|
      input = text(heading, "  Avery Testperson, MD", "", "Body text")

      assert_equal text(heading, "  #{MARKER}", "", "Body text"), ContactOmission.omit(input), heading.inspect
    end
  end

  def test_heading_variants_are_flagged_when_a_name_follows
    HEADING_VARIANTS.each do |heading|
      found = locations(offenses_for("spec/v.txt" => text(heading, "  Avery Testperson, MD", "", "Body text")))

      assert_includes found, "spec/v.txt:2", heading.inspect
    end
  end

  def test_text_on_the_heading_line_is_an_offense_on_that_line
    [ "Owner and Contact: Avery Testperson", "2.1.2.1   Owner and Contact   Jordan Sample" ].each do |heading|
      input = text("Body text", heading, "", "2.1.2.2   National Reporting")

      assert_equal [ "spec/h.txt:2" ], locations(offenses_for("spec/h.txt" => input)), heading
      assert_equal input, ContactOmission.omit(input), "omit leaves heading lines unchanged"
    end
  end

  def test_owner_block_ended_by_next_numbered_section_heading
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

  def test_owner_block_stops_at_the_first_blank_line
    input = text(
      "Owner and Contact",
      "Avery Testperson, MD",
      "   ",
      "Jordan Sample appears in a later paragraph and is not an owner line",
      "",
      "National Reporting"
    )
    output = ContactOmission.omit(input)

    assert_equal "#{MARKER}\n", output.lines[1]
    assert_equal input.lines[2..], output.lines[2..]
  end

  def test_owner_line_leading_form_feed_and_tabs_are_kept
    input = text("3.1.1   Owner and Contact", "\f \tAvery Testperson, MD", "")
    expected = text("3.1.1   Owner and Contact", "\f \t#{MARKER}", "")

    assert_equal expected, ContactOmission.omit(input)
  end

  def test_several_owner_blocks_in_one_text_are_all_omitted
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
      text("Owner and Contact", "", *PAGE_BREAK) ].each do |input|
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
    [ "Contact Information:", "3.1   Contact Information", "CONTACT INFORMATION", "3.1 contact information:" ]
      .each do |heading|
      input = text("Body text", heading, "  Ask Avery Testperson at the Synthetic Help Desk.", "")

      assert_equal text("Body text", heading, "  #{MARKER}", ""), ContactOmission.omit(input), heading
      assert_equal [ "source/c.txt:3" ], locations(offenses_for("source/c.txt" => input)), heading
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
    input = "Owner and Contact\r\nAvery Testperson, MD\r\n  Jordan Sample, MPH\r\n\r\nBody text\r\n"
    expected = "Owner and Contact\r\n#{MARKER}\r\n  #{MARKER}\r\n\r\nBody text\r\n"

    assert_equal expected, ContactOmission.omit(input)
    assert_equal "Contact Information\r\n  #{MARKER}", ContactOmission.omit("Contact Information\r\n  Ask Avery.")
  end

  # --- omit: purity -------------------------------------------------------

  def test_omit_is_idempotent
    [ contact_information_page,
      text("Owner and Contact", "Avery Testperson, MD", "  Jordan Sample, MPH", "", "Body"),
      text("2.1.2.1   Owner and Contact", "#{INDENT}Program X: Jordan Sample, MPH", FOOTER) ].each do |input|
      once = ContactOmission.omit(input)

      assert_equal once, ContactOmission.omit(once)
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
    text(*filler(10), "Owner and Contact", owner_line, "", "National Reporting")
  end

  def test_an_owner_name_line_fails_naming_file_and_line
    offenses = offenses_for("spec/x.txt" => extract_with_owner_line("Dr. Avery Testperson; Jordan Sample, PharmD"))

    assert(offenses.any? { |msg| msg.start_with?("spec/x.txt:12: ") }, offenses.join("\n"))
    assert_equal %w[spec/x.txt:11 spec/x.txt:12], locations(offenses)
  end

  def test_an_offense_does_not_repeat_the_offending_name
    offenses = offenses_for("spec/x.txt" => extract_with_owner_line("Dr. Avery Testperson"))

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

  def test_each_line_of_a_multi_line_owner_block_is_an_offense
    body = text("2.1.2.1   Owner and Contact", "#{INDENT}#{MARKER}", "#{INDENT}Avery Testperson, RN", "", "Body")
    offenses = offenses_for("source/layout.txt" => body)

    assert_equal 1, offenses.size, offenses.join("\n")
    assert offenses.first.start_with?("source/layout.txt:3: "), offenses.first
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
      "spec/marked.txt" => text("Owner and Contact", "", "Version 25.0", "", MARKER, "2.1.2.2")
    }

    assert_empty offenses_for(files)
  end

  def test_owner_heading_followed_by_anything_else_fails_on_the_heading_line
    files = {
      "spec/blank-then-name.txt" => text("Body", "Owner and Contact", "", "Avery Testperson, MD", "", "Body"),
      "spec/furniture-then-name.txt" => text("Owner and Contact", *PAGE_BREAK, "Jordan Sample, MPH"),
      "spec/unnumbered-title.txt" => text("Owner and Contact", "", "National Reporting")
    }

    assert_equal %w[spec/blank-then-name.txt:2 spec/blank-then-name.txt:4 spec/furniture-then-name.txt:1
                    spec/furniture-then-name.txt:8 spec/unnumbered-title.txt:1 spec/unnumbered-title.txt:3],
                 locations(offenses_for(files))
  end

  def test_prose_that_mentions_owner_and_contact_passes
    assert_empty offenses_for("notes.md" => text("The Owner and Contact entry of each measure names a program.", ""))
  end

  def test_files_are_linted_recursively_in_sorted_order
    files = {
      "b/deep/c.txt" => text("Owner and Contact", "Jordan Sample, MPH"),
      "a.txt" => text("Body", "Owner and Contact", "Avery Testperson, MD"),
      "b/clean.txt" => text("Owner and Contact", MARKER)
    }
    offenses = offenses_for(files)

    assert_equal %w[a.txt:2 a.txt:3 b/deep/c.txt:1 b/deep/c.txt:2], locations(offenses)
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

  def test_every_file_is_linted_whatever_its_name
    names = %w[notes.md data.json UPPER.TXT extensionless .dotfile .hidden/deep/x.txt sub/.env sub/table.csv]
    files = names.to_h { |name| [ name, text("Body", "Owner and Contact", "Avery Testperson, MD") ] }
    offenses = offenses_for(files)

    assert_equal names.sort.flat_map { |name| [ "#{name}:2", "#{name}:3" ] }, locations(offenses)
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
    files = not_utf8_bodies.merge("dash.txt" => text("Body — with a dash", "Owner and Contact", "Ávery Testperson"))

    offenses = offenses_for(files)

    assert_equal %w[dash.txt:2 dash.txt:3], locations(offenses.select { |msg| msg.start_with?("dash.txt:") })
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
    cr = "Body\rOwner and Contact\rAvery Testperson, MD\r\rBody\r"
    crlf = "Body\r\nOwner and Contact\r\nAvery Testperson, MD\r\n\r\nCall 555-010-0199.\r\n"

    assert_equal %w[cr.txt:2 cr.txt:3], locations(offenses_for("cr.txt" => cr))
    assert_equal %w[crlf.txt:2 crlf.txt:3 crlf.txt:5], locations(offenses_for("crlf.txt" => crlf))
    assert_empty offenses_for("cr.txt" => "Body\rOwner and Contact\r#{MARKER}\r\rBody\r")
  end

  def test_phone_number_forms_are_flagged
    body = text("Measure logic.", "Call 555.010.0199 today.", "Call 555 010 0199 today.", "Call +1 555 010 0199.",
                "Call (555) 010-0199.", "Fax 5550100199", "Dial 5550100199.", "Phone:5550100199", "Done.")

    assert_equal (2..8).map { |line| "spec/phones.txt:#{line}" }, locations(offenses_for("spec/phones.txt" => body))
  end

  def test_hashes_code_ranges_and_code_lists_are_not_phone_numbers
    digest = "9f5550100199ab#{'0123456789abcdef' * 3}c4"
    body = text("| sha256 | `#{digest}` |", "sha256 5550100199ab#{'c' * 52}", "\"sha256\": \"#{'d' * 54}5550100199\"",
                "CPT 59000-59076, 59100-59160, 99201-99215", "POV 194, 197, 200-202, 250.00-250.93",
                "Bytes 709433, pages 100, retrieved 2026-12-11", "Version 26.0, March 2026")

    assert_equal 64, digest.size
    assert_empty offenses_for("spec/codes.txt" => body)
  end

  # --- the committed tree -------------------------------------------------

  def test_committed_evidence_has_no_owner_or_contact_lines
    offenses = ContactOmission.offenses(EVIDENCE_DIR)

    assert_empty offenses, "name lint over docs/measures/evidence:\n#{offenses.join("\n")}"
  end

  def test_committed_rendering_is_a_fixed_point_of_omit
    committed = File.read(RENDERING)

    assert_equal Digest::SHA256.hexdigest(committed), Digest::SHA256.hexdigest(ContactOmission.omit(committed)),
                 "GPRAMeasuresV260.txt must already be the output of the omission step"
  end

  def test_committed_rendering_keeps_its_owner_headings_and_carries_the_marker
    lines = File.read(RENDERING).lines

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
  def test_every_committed_owner_heading_is_followed_by_the_marker
    unmarked = evidence_files.flat_map do |relative|
      unmarked_owner_headings(read_utf8(File.join(EVIDENCE_DIR, relative)).scrub).map { |line| "#{relative}:#{line}" }
    end

    assert_empty unmarked, "Owner and Contact headings not followed by the omission marker (or carrying text)"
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

  # A stand-in pdftotext that reports another version; it never sees real text.
  def with_other_pdftotext
    Dir.mktmpdir("contact-omission-bin-") do |bin|
      File.write(File.join(bin, "pdftotext"), <<~SH)
        #!/bin/sh
        if [ "$1" = "-v" ]; then echo "pdftotext version 0.0.1" >&2; exit 0; fi
        echo "synthetic rendering"
      SH
      File.chmod(0o755, File.join(bin, "pdftotext"))
      yield({ "PATH" => "#{bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH')}" })
    end
  end

  def test_render_v26_refuses_a_pdftotext_version_other_than_the_recorded_one
    pdf = ENV["ROOK_CRS_V26_PDF"].to_s
    skip "the CRS v26 PDF is not available (set ROOK_CRS_V26_PDF to its path): a skip is not a pass" if pdf.empty?
    committed = File.binread(RENDERING)
    begin
      out, status = with_other_pdftotext do |env|
        Open3.capture2e(env, "bundle", "exec", "rake", "evidence:render_v26", "PDF=#{pdf}", chdir: REPO_ROOT)
      end

      refute_predicate status, :success?, "render_v26 must abort on a pdftotext version mismatch"
      assert_match(/pdftotext/i, out)
      assert_equal Digest::SHA256.hexdigest(committed), Digest::SHA256.file(RENDERING).hexdigest, "nothing written"
    ensure
      File.binwrite(RENDERING, committed)
    end
  end

  def test_render_raises_when_pdftotext_fails
    Dir.mktmpdir("contact-omission-render-") do |dir|
      assert_raises(StandardError) { ContactOmission.render(File.join(dir, "absent.pdf")) }
    end
  end

  def test_re_rendering_the_published_pdf_reproduces_the_committed_sha256
    pdf = ENV["ROOK_CRS_V26_PDF"].to_s
    skip "the CRS v26 PDF is not available (set ROOK_CRS_V26_PDF to its path): a skip is not a pass" if pdf.empty?
    flunk "ROOK_CRS_V26_PDF is set but does not name a readable file" unless File.file?(pdf) && File.readable?(pdf)

    assert_equal provenance_sha256(PDF_HEADING), Digest::SHA256.file(pdf).hexdigest,
                 "the PDF is not the one recorded in PROVENANCE.md"
    rendered = ContactOmission.render(pdf)

    assert_equal provenance_sha256(TEXT_HEADING), Digest::SHA256.hexdigest(rendered)
    assert_equal Digest::SHA256.file(RENDERING).hexdigest, Digest::SHA256.hexdigest(rendered)
  end
end
