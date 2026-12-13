# frozen_string_literal: true

require "test_helper"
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
  OWNER_HEADING = /\A(?:\d+(?:\.\d+)+\s+)?Owner and Contact\z/
  MARKER = "[owner and contact omitted]"
  FOOTER = "National GPRA/GPRAMA Report"
  INDENT = " " * 10

  def text(*lines) = lines.map { |line| "#{line}\n" }.join

  def with_tree(files)
    root = Dir.mktmpdir("contact-omission-")
    files.each do |relative, body|
      path = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, body)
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
      "\fCRS Synthetic Reporting System                          Version 26.0",
      "",
      "2.4.1.2   National Reporting"
    )
    output = ContactOmission.omit(input)

    assert_equal "#{INDENT}#{MARKER}\n", output.lines[1]
    assert_equal input.lines[2..], output.lines[2..]
    assert_equal input.lines[0], output.lines[0]
  end

  def test_owner_block_ended_by_footer_that_follows_a_form_feed
    input = text(
      "Owner and Contact",
      "Avery Testperson, MD",
      "\f#{FOOTER}",
      "Jordan Sample is named here only as body text after the footer"
    )
    output = ContactOmission.omit(input)

    assert_equal "#{MARKER}\n", output.lines[1]
    assert_equal input.lines[2..], output.lines[2..]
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

  def test_owner_heading_with_nothing_after_it_is_unchanged
    input = text("2.1.2.1   Owner and Contact", "", "2.1.2.2   National Reporting")

    assert_equal input, ContactOmission.omit(input)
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
      "\fCRS Synthetic Reporting System                          Version 26.0",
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

    assert_equal 1, offenses.size, offenses.join("\n")
    assert offenses.first.start_with?("spec/x.txt:12: "), offenses.first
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

  def test_owner_heading_with_no_block_after_it_passes
    files = {
      "spec/dropped.txt" => text("Omitted lines: 4", "", "2.1.2.1   Owner and Contact", "", "2.1.2.2   Next"),
      "spec/at-end.txt" => text("Body", "Owner and Contact"),
      "spec/before-section.txt" => text("2.1.2.1   Owner and Contact", "2.1.2.2   National Reporting")
    }

    assert_empty offenses_for(files)
  end

  def test_files_are_linted_recursively_in_sorted_order
    files = {
      "b/deep/c.txt" => text("Owner and Contact", "Jordan Sample, MPH"),
      "a.txt" => text("Body", "Owner and Contact", "Avery Testperson, MD"),
      "b/clean.txt" => text("Owner and Contact", MARKER)
    }
    offenses = offenses_for(files)

    assert_equal 2, offenses.size, offenses.join("\n")
    assert offenses[0].start_with?("a.txt:3: "), offenses[0]
    assert offenses[1].start_with?("b/deep/c.txt:2: "), offenses[1]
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

  def test_a_root_without_any_txt_file_is_an_offense
    refute_empty offenses_for("README.md" => "Owner and Contact\n#{MARKER}\n")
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

  def test_committed_rendering_replaces_each_owner_line_with_the_marker
    lines = File.read(RENDERING).lines
    headings = lines.each_index.select { |i| lines[i].strip.match?(OWNER_HEADING) }

    refute_empty headings, "the rendering must keep its Owner and Contact headings"
    unmarked = headings.reject { |i| lines[i + 1].to_s.strip == MARKER }

    assert_empty unmarked.map { |i| "GPRAMeasuresV260.txt:#{i + 2}" },
                 "the line after each Owner and Contact heading must be the marker"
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
