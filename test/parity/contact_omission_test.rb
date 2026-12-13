# frozen_string_literal: true

require "test_helper"
require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "timeout"
require "tmpdir"
require_relative "../support/contact_omission"

# rook#245: committed CRS source renderings and extracts carry no staff names
# or contacts. Every name, e-mail and phone number in this file is invented.
#
# The design under test is a reviewed allow-list, not shape rules:
# - docs/measures/evidence/contact_omissions.json names, per file, the sha256 of
#   the raw text, the sha256 of the committed (omitted) file and each omitted
#   line by its 1-based number and the sha256 of its raw text;
# - `omit(raw, entry)` replaces exactly the listed lines with the marker and
#   refuses (raises Refused, returns nothing) whenever a hash or a line number
#   does not fit, so a mis-anchored list can never wipe measure text;
# - `lint_file` checks a committed file against its entry (and, when the raw
#   rendering is at hand, line by line against it);
# - `guard_offenses` is the simple fail-closed guard: e-mail addresses and
#   phone-number patterns anywhere, and every entry it cannot read as text;
# - messages name files and line numbers, never the text of a line.
class ContactOmissionTest < Minitest::Test
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  EVIDENCE_DIR = File.join(REPO_ROOT, "docs/measures/evidence").freeze
  LIST_PATH = File.join(EVIDENCE_DIR, "contact_omissions.json").freeze
  SOURCE_DIR = File.join(EVIDENCE_DIR, "crs-v26/source").freeze
  RENDERING = File.join(SOURCE_DIR, "GPRAMeasuresV260.txt").freeze
  RENDERING_KEY = "crs-v26/source/GPRAMeasuresV260.txt"
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md").freeze
  PDF_HEADING = "## The published PDF (not committed)"
  TEXT_HEADING = "## The committed text rendering"
  SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  PDFTOTEXT_ROW = /^\|\s*pdftotext\s*\|\s*(.+?)\s*\|\s*$/
  MARKER = "[owner and contact omitted]"
  LINE = /[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+/
  LINE_ENDING = /(?:\r\n|\r|\n)\z/
  HEX64 = /\A[0-9a-f]{64}\z/
  INDENT = " " * 10
  NAMES = /Testperson|Avery|Jordan|Sample, M/
  NO_PDF = "the CRS v26 PDF is not available (set ROOK_CRS_V26_PDF to its path): a skip is not a pass"

  # One owner block of two name lines (3 and 4); the closing heading on line 5
  # carries a trailing dot after its number, as one heading of the real text does.
  MEASURE = [
    "2.1.1     Diabetes: Synthetic Measure",
    "2.1.1.1   Owner and Contact",
    "#{INDENT}Avery Testperson, MD",
    "#{INDENT}Jordan Sample, MPH",
    "2.1.1.2.  National Reporting",
    "#{INDENT}NATIONAL (synthetic measure text)",
    "2.1.1.3   Denominators",
    "#{INDENT}Synthetic denominator text — with a dash."
  ].freeze
  MEASURE_NAMES = [ 3, 4 ].freeze

  # Finding 5: one name line (3), then the dotted closing heading and measure text.
  FINDING_5 = [
    "2.1.1     Diabetes: Synthetic Measure",
    "2.1.1.1 Owner and Contact",
    "#{INDENT}Avery Testperson, MD",
    "2.1.1.2.  National Reporting",
    "#{INDENT}NATIONAL (synthetic measure text)",
    "2.1.1.3   Denominators",
    "#{INDENT}Synthetic denominator text.",
    "2.1.1.4   Numerators",
    "#{INDENT}Synthetic numerator text."
  ].freeze

  # --- helpers --------------------------------------------------------------

  def text(*lines) = lines.map { |line| "#{line}\n" }.join

  def sha(string) = Digest::SHA256.hexdigest(string)

  def split(string) = string.scan(LINE)

  def line_text(line) = line.sub(LINE_ENDING, "")

  # What the omission of `numbers` must produce, worked out here and not by the
  # code under test: leading blanks, the marker, the line's own ending.
  def omitted(raw, numbers)
    split(raw).each_with_index.map do |line, index|
      numbers.include?(index + 1) ? "#{line[/\A[ \t\f]*/]}#{MARKER}#{line[LINE_ENDING]}" : line
    end.join
  end

  # The allow-list entry for `raw` with `numbers` omitted, shaped as parsed JSON.
  # `hashed_from` maps a listed number to the raw line its hash is taken from
  # (a mis-anchored list); `result` overrides the text `omitted_sha256` is of.
  def entry_for(raw, numbers, hashed_from: {}, result: nil)
    lines = split(raw)
    {
      "rendering_sha256" => sha(raw),
      "omitted_sha256" => sha(result || omitted(raw, numbers)),
      "lines" => numbers.map { |n| { "line" => n, "sha256" => sha(line_text(lines.fetch(hashed_from.fetch(n, n) - 1))) } }
    }
  end

  def list_for(files)
    { "description" => "synthetic allow-list", "marker" => MARKER, "files" => files }
  end

  def with_list_file(content)
    Dir.mktmpdir("contact-omission-list-") do |dir|
      path = File.join(dir, "contact_omissions.json")
      File.write(path, content.is_a?(String) ? content : JSON.pretty_generate(content))
      yield path
    end
  end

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

  def guard_for(files)
    with_tree(files) { |root| ContactOmission.guard_offenses(root) }
  end

  # A tree of committed (omitted) files plus the list that names them.
  # `raws` maps a relative path to [raw text, listed line numbers].
  def with_listed_tree(raws, extra = {})
    files = raws.to_h { |relative, (raw, numbers)| [ relative, omitted(raw, numbers) ] }
    list = list_for(raws.to_h { |relative, (raw, numbers)| [ relative, entry_for(raw, numbers) ] })
    with_tree(files.merge(extra)) do |root|
      with_list_file(list) { |list_path| yield root, list_path }
    end
  end

  def refusal(raw, entry)
    assert_raises(ContactOmission::Refused) { ContactOmission.omit(raw, entry) }
  end

  def provenance_section(heading)
    lines = File.read(PROVENANCE, encoding: "UTF-8").lines
    start = lines.index { |line| line.strip == heading }
    refute_nil start, "PROVENANCE.md must have the heading #{heading.inspect}"
    lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }.join
  end

  def provenance_sha256(heading)
    match = provenance_section(heading).match(SHA256_ROW)
    refute_nil match, "PROVENANCE.md #{heading.inspect} must have a sha256 row"
    match[1]
  end

  # "<file>:<line>" of each offense, in order, without repeats (nil when an offense names no line).
  def locations(offenses) = offenses.map { |msg| msg[/\A(.+?:\d+): /, 1] }.uniq

  def read_utf8(path) = File.binread(path).force_encoding(Encoding::UTF_8)

  def committed_list = JSON.parse(File.read(LIST_PATH, encoding: "UTF-8"))

  # --- constants and small parts --------------------------------------------

  def test_marker_is_the_fixed_string
    assert_equal MARKER, ContactOmission::MARKER
  end

  def test_list_is_the_absolute_path_of_the_committed_allow_list
    assert_equal LIST_PATH, ContactOmission::LIST
  end

  def test_refused_is_a_standard_error
    assert_operator ContactOmission::Refused, :<, StandardError
  end

  def test_marker_line_keeps_leading_blanks_and_the_line_ending
    {
      "#{INDENT}Avery Testperson, MD\n" => "#{INDENT}#{MARKER}\n",
      "Avery Testperson\r\n" => "#{MARKER}\r\n",
      " \tAvery Testperson\r" => " \t#{MARKER}\r",
      "\f  Avery Testperson" => "\f  #{MARKER}",
      "Avery Testperson   \n" => "#{MARKER}\n"
    }.each do |line, expected|
      assert_equal expected, ContactOmission.marker_line(line), line.inspect
    end
  end

  def test_changed_lines_gives_the_one_based_numbers_of_changed_lines
    raw = text(*MEASURE)

    assert_equal MEASURE_NAMES, ContactOmission.changed_lines(raw, omitted(raw, MEASURE_NAMES))
    assert_empty ContactOmission.changed_lines(raw, raw)
  end

  # --- omit: exactly the listed lines ----------------------------------------

  def test_omit_replaces_exactly_the_listed_lines
    raw = text(*MEASURE)
    result = ContactOmission.omit(raw, entry_for(raw, MEASURE_NAMES))

    assert_equal omitted(raw, MEASURE_NAMES), result
    assert_equal [ "#{INDENT}#{MARKER}\n" ] * 2, split(result).values_at(2, 3)
    refute_match NAMES, result
  end

  def test_omit_keeps_every_other_line_byte_for_byte
    raw = "\fPage — one\r\n\r\n \tAvery Testperson\r\nBody\rLast line without an ending"
    result = ContactOmission.omit(raw, entry_for(raw, [ 3 ]))

    assert_equal "\fPage — one\r\n\r\n \t#{MARKER}\r\nBody\rLast line without an ending".b, result.b
  end

  def test_omit_with_no_listed_lines_returns_the_text_unchanged
    raw = text(*MEASURE)

    assert_equal raw, ContactOmission.omit(raw, entry_for(raw, []))
  end

  def test_omit_handles_a_listed_last_line_without_a_line_ending
    raw = "Body\nAvery Testperson"

    assert_equal "Body\n#{MARKER}", ContactOmission.omit(raw, entry_for(raw, [ 2 ]))
  end

  def test_omit_does_not_mutate_its_argument_and_is_deterministic
    raw = text(*MEASURE).freeze
    copy = raw.dup
    entry = entry_for(raw, MEASURE_NAMES)
    entry_copy = Marshal.load(Marshal.dump(entry))

    assert_equal ContactOmission.omit(raw, entry), ContactOmission.omit(raw, entry)
    assert_equal copy, raw
    assert_equal entry_copy, entry
  end

  def test_omit_takes_an_entry_read_back_through_load_list
    raw = text(*MEASURE)
    with_list_file(list_for("spec/x.txt" => entry_for(raw, MEASURE_NAMES))) do |path|
      entry = ContactOmission.entry(ContactOmission.load_list(path), "spec/x.txt")

      assert_equal omitted(raw, MEASURE_NAMES), ContactOmission.omit(raw, entry)
    end
  end

  # --- omit: refusals ----------------------------------------------------------

  # Must-have 1.
  def test_a_listed_line_whose_hash_does_not_match_makes_omit_refuse
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    entry["lines"][1]["sha256"] = sha("Some Other Line")
    error = refusal(raw, entry)

    assert_match(/\b4\b/, error.message, "the refusal names the line number")
    refute_match NAMES, error.message
  end

  # Must-have 2: the raw text as a whole is not the reviewed rendering.
  def test_raw_text_whose_sha256_differs_makes_omit_refuse
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)

    refusal(raw.sub("Synthetic denominator", "Synthetic changed denominator"), entry)
    refusal("#{raw}\n", entry)
    refusal(raw.chomp, entry)
    refusal(raw.gsub("\n", "\r\n"), entry)
  end

  # Must-have 2.
  def test_a_listed_line_past_the_end_makes_omit_refuse
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    entry["lines"] << { "line" => MEASURE.size + 1, "sha256" => sha("") }
    error = refusal(raw, entry)

    assert_match(/\b#{MEASURE.size + 1}\b/, error.message, "the refusal names the line number")
    refute_match NAMES, error.message
  end

  # Must-have 2: the recorded sha256 of the result was taken from a text that
  # also changed an unlisted line, so the honest result cannot equal it.
  def test_an_omitted_sha256_taken_from_a_result_that_changed_an_unlisted_line_makes_omit_refuse
    raw = text(*MEASURE)
    wider = omitted(raw, MEASURE_NAMES + [ 6 ])
    error = refusal(raw, entry_for(raw, MEASURE_NAMES, result: wider))

    refute_match NAMES, error.message
  end

  def with_marker_line(replacement)
    original = ContactOmission.method(:marker_line)
    ContactOmission.define_singleton_method(:marker_line) { |line| replacement.call(line) }
    yield
  ensure
    ContactOmission.define_singleton_method(:marker_line, original)
  end

  # Must-have 2, the post-check: even when the recorded sha256 fits, a result
  # whose line count differs from the raw text's is refused. The only way to get
  # such a result out of `omit` is a broken replacement, so one is put in.
  def test_a_result_with_a_different_line_count_is_refused_even_when_its_sha256_fits
    raw = text(*MEASURE)
    broken = ->(line) { "#{line[/\A[ \t\f]*/]}#{MARKER}\n#{line[/\A[ \t\f]*/]}#{MARKER}\n" }
    result = split(raw).each_with_index.map { |line, i| MEASURE_NAMES.include?(i + 1) ? broken.call(line) : line }.join
    entry = entry_for(raw, MEASURE_NAMES, result: result)

    with_marker_line(broken) { refusal(raw, entry) }
    assert_equal omitted(raw, MEASURE_NAMES), ContactOmission.omit(raw, entry_for(raw, MEASURE_NAMES)), "the real marker_line is back"
  end

  # Must-have 3 (a): finding 5 is impossible. The list names the name line only,
  # so the dotted closing heading and all measure text after it are untouched.
  def test_finding_5_only_the_listed_name_line_changes_and_measure_text_stays_byte_for_byte
    raw = text(*FINDING_5)
    result = ContactOmission.omit(raw, entry_for(raw, [ 3 ]))
    before = split(raw)
    after = split(result)

    assert_equal before.size, after.size
    assert_equal "#{INDENT}#{MARKER}\n", after[2]
    assert_equal before[0, 2].map(&:b), after[0, 2].map(&:b)
    assert_equal before[3..].map(&:b), after[3..].map(&:b), "the heading with the trailing dot and the measure text are untouched"
    assert_equal [ 3 ], ContactOmission.changed_lines(raw, result)
  end

  # Must-have 3 (b): a list whose numbers are off by one (they land on the
  # closing heading, or on measure text) with hashes taken from the name line.
  def test_finding_5_a_mis_anchored_list_is_refused_and_wipes_nothing
    raw = text(*FINDING_5).freeze
    copy = raw.dup
    [ 4, 5, 9 ].each do |landed|
      result = :nothing
      error = assert_raises(ContactOmission::Refused, "line #{landed}") do
        result = ContactOmission.omit(raw, entry_for(raw, [ landed ], hashed_from: { landed => 3 }))
      end

      assert_equal :nothing, result, "a refusal returns nothing"
      assert_match(/\b#{landed}\b/, error.message, "the refusal names line #{landed}")
      refute_match NAMES, error.message
      refute_match(/National Reporting|NATIONAL|numerator/i, error.message)
    end

    assert_equal copy, raw
  end

  def test_a_two_line_block_listed_one_line_too_low_is_refused
    raw = text(*MEASURE)
    shifted = MEASURE_NAMES.map { |n| n + 1 }
    entry = entry_for(raw, shifted, hashed_from: shifted.zip(MEASURE_NAMES).to_h)

    refusal(raw, entry)
  end

  # --- lint_file -----------------------------------------------------------------

  # Must-have 4.
  def test_lint_file_passes_for_the_omission_of_the_rendering
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    committed = ContactOmission.omit(raw, entry)

    assert_empty ContactOmission.lint_file("spec/x.txt", committed, entry, rendering: raw)
    assert_empty ContactOmission.lint_file("spec/x.txt", committed, entry)
  end

  def test_lint_file_passes_for_a_file_with_no_listed_lines
    raw = text(*MEASURE.values_at(0, 4, 5))
    entry = entry_for(raw, [])

    assert_empty ContactOmission.lint_file("spec/x.txt", raw, entry, rendering: raw)
    assert_empty ContactOmission.lint_file("spec/x.txt", raw, entry)
  end

  # Must-have 4.
  def test_lint_file_fails_when_a_listed_line_is_not_the_marker
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    committed = omitted(raw, [ 3 ])

    [ ContactOmission.lint_file("spec/x.txt", committed, entry, rendering: raw),
      ContactOmission.lint_file("spec/x.txt", committed, entry) ].each do |offenses|
      assert(offenses.any? { |msg| msg.start_with?("spec/x.txt:4: ") }, offenses.join("\n"))
      refute(offenses.any? { |msg| msg.start_with?("spec/x.txt:3: ") }, offenses.join("\n"))
      refute(offenses.any? { |msg| msg.match?(NAMES) }, "an offense never repeats the line")
    end
  end

  def test_lint_file_wants_the_marker_to_be_the_whole_listed_line
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    [ "#{INDENT}#{MARKER} Avery Testperson", "#{INDENT}Avery Testperson #{MARKER}", "#{INDENT}x#{MARKER}", "" ].each do |line|
      committed = omitted(raw, MEASURE_NAMES).lines.tap { |lines| lines[2] = "#{line}\n" }.join
      offenses = ContactOmission.lint_file("spec/x.txt", committed, entry, rendering: raw)

      assert_includes locations(offenses), "spec/x.txt:3", line.inspect
      refute(offenses.any? { |msg| msg.match?(NAMES) }, "an offense never repeats the line")
    end
  end

  # Must-have 4.
  def test_lint_file_fails_on_any_unlisted_line_that_differs_from_the_rendering
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    committed = omitted(raw, MEASURE_NAMES).lines.tap do |lines|
      lines[5] = "#{INDENT}#{MARKER}\n"
      lines[7] = "#{INDENT}Synthetic denominator text, edited by Jordan Sample, MPH.\n"
    end.join
    offenses = ContactOmission.lint_file("spec/x.txt", committed, entry, rendering: raw)

    assert_equal %w[spec/x.txt:6 spec/x.txt:8], locations(offenses).compact.sort, offenses.join("\n")
    assert_equal 1, offenses.count { |msg| msg.start_with?("spec/x.txt:6: ") }, "one offense per differing line"
    refute(offenses.any? { |msg| msg.match?(NAMES) || msg.include?("denominator") }, "an offense never repeats the line")
  end

  # Must-have 4.
  def test_lint_file_without_a_rendering_fails_when_the_committed_sha256_differs
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    committed = omitted(raw, MEASURE_NAMES).sub("NATIONAL", "NATIONAL edited by Avery Testperson")
    offenses = ContactOmission.lint_file("spec/x.txt", committed, entry)

    refute_empty offenses
    assert(offenses.any? { |msg| msg.start_with?("spec/x.txt: ") }, "a whole-file offense: #{offenses.join("\n")}")
    assert(offenses.all? { |msg| msg.start_with?("spec/x.txt: ", "spec/x.txt:") }, offenses.join("\n"))
    refute(offenses.any? { |msg| msg.match?(NAMES) }, "an offense never repeats the text")
  end

  def test_lint_file_fails_when_the_rendering_is_not_the_reviewed_one
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    other = raw.sub("Avery Testperson, MD", "Avery Q. Testperson, MD")
    offenses = ContactOmission.lint_file("spec/x.txt", omitted(raw, MEASURE_NAMES), entry, rendering: other)

    assert(offenses.any? { |msg| msg.start_with?("spec/x.txt: ") }, "the rendering's sha256 is a whole-file offense: #{offenses.join("\n")}")
    assert_includes locations(offenses), "spec/x.txt:3", "the listed line whose rendering text does not match is named"
    refute(offenses.any? { |msg| msg.match?(NAMES) }, "an offense never repeats the line")
  end

  def test_lint_file_fails_on_a_different_line_count
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    good = omitted(raw, MEASURE_NAMES)

    [ "#{good}Appended by Avery Testperson\n", good.lines[0...-1].join, good.lines.tap { |lines| lines.delete_at(5) }.join ].each do |committed|
      offenses = ContactOmission.lint_file("spec/x.txt", committed, entry, rendering: raw)

      refute_empty offenses
      assert(offenses.all? { |msg| msg.start_with?("spec/x.txt: ", "spec/x.txt:") }, offenses.join("\n"))
      refute(offenses.any? { |msg| msg.match?(NAMES) }, "an offense never repeats the line")
    end
  end

  def test_lint_file_fails_when_a_listed_line_is_past_the_end_of_the_committed_file
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    committed = omitted(raw, MEASURE_NAMES).lines.first(3).join

    refute_empty ContactOmission.lint_file("spec/x.txt", committed, entry)
    refute_empty ContactOmission.lint_file("spec/x.txt", committed, entry, rendering: raw)
  end

  # --- load_list and entry ----------------------------------------------------

  def valid_list
    raw = text(*MEASURE)
    list_for("spec/x.txt" => entry_for(raw, MEASURE_NAMES), "spec/y.txt" => entry_for(raw, []))
  end

  def assert_list_refused(content, note)
    with_list_file(content) do |path|
      error = assert_raises(ContactOmission::Refused, note) { ContactOmission.load_list(path) }

      refute_empty error.message, note
    end
  end

  def test_load_list_returns_the_parsed_list
    with_list_file(valid_list) do |path|
      assert_equal valid_list, ContactOmission.load_list(path)
    end
  end

  def test_load_list_reads_the_committed_list_by_default
    assert_equal committed_list, ContactOmission.load_list
  end

  # Must-have 6.
  def test_load_list_refuses_a_file_that_is_not_json
    assert_list_refused("not json {", "not JSON")
    assert_list_refused("", "empty")
    assert_list_refused("[]", "JSON, but not an object")
  end

  def test_load_list_refuses_another_marker
    assert_list_refused(valid_list.merge("marker" => "[omitted]"), "another marker")
    assert_list_refused(valid_list.reject { |key, _| key == "marker" }, "no marker")
  end

  def test_load_list_refuses_a_list_without_files
    assert_list_refused(valid_list.reject { |key, _| key == "files" }, "no files")
    assert_list_refused(valid_list.merge("files" => [ "spec/x.txt" ]), "files is not an object")
  end

  def test_load_list_refuses_an_entry_without_two_64_hex_file_hashes
    %w[rendering_sha256 omitted_sha256].each do |key|
      [ nil, "", "abc", "a" * 63, "a" * 65, "z" * 64, 12 ].each do |bad|
        list = valid_list
        bad.nil? ? list["files"]["spec/x.txt"].delete(key) : list["files"]["spec/x.txt"][key] = bad

        assert_list_refused(list, "#{key} = #{bad.inspect}")
      end
    end
  end

  def test_load_list_refuses_a_line_number_that_is_not_a_positive_integer
    [ 0, -1, 1.5, "3", nil ].each do |bad|
      list = valid_list
      list["files"]["spec/x.txt"]["lines"][0]["line"] = bad

      assert_list_refused(list, "line = #{bad.inspect}")
    end
  end

  def test_load_list_refuses_a_duplicate_line_number
    list = valid_list
    lines = list["files"]["spec/x.txt"]["lines"]
    lines << lines.first.dup

    assert_list_refused(list, "line 3 twice")
  end

  def test_load_list_refuses_a_line_hash_that_is_not_64_hex
    [ nil, "", "abc", "a" * 63, "z" * 64 ].each do |bad|
      list = valid_list
      list["files"]["spec/x.txt"]["lines"][1]["sha256"] = bad

      assert_list_refused(list, "line sha256 = #{bad.inspect}")
    end
  end

  def test_entry_returns_the_entry_of_a_listed_file
    list = valid_list

    assert_equal list["files"]["spec/x.txt"], ContactOmission.entry(list, "spec/x.txt")
  end

  def test_entry_refuses_a_file_that_is_not_listed
    error = assert_raises(ContactOmission::Refused) { ContactOmission.entry(valid_list, "spec/absent.txt") }

    assert_includes error.message, "spec/absent.txt"
  end

  # --- messages never carry the text of a line (must-have 7) -------------------

  def test_no_refusal_or_offense_message_carries_a_listed_lines_text
    raw = text(*MEASURE)
    entry = entry_for(raw, MEASURE_NAMES)
    bad_hash = Marshal.load(Marshal.dump(entry)).tap { |e| e["lines"][0]["sha256"] = sha("other") }
    refusals = [
      [ raw, bad_hash ],
      [ raw.sub("Jordan Sample, MPH", "Jordan Sample, MPH, RN"), entry ],
      [ raw, entry_for(raw, [ 4, 5 ], hashed_from: { 4 => 3, 5 => 4 }) ],
      [ raw, entry_for(raw, MEASURE_NAMES, result: raw) ]
    ].map { |text, bad| refusal(text, bad).message }
    offenses = ContactOmission.lint_file("spec/x.txt", raw, entry, rendering: raw) +
               ContactOmission.lint_file("spec/x.txt", raw, entry) +
               ContactOmission.lint_file("spec/x.txt", omitted(raw, [ 4, 5 ]), entry, rendering: raw)

    assert_equal 4, refusals.size
    assert_operator offenses.size, :>=, 4
    (refusals + offenses).each do |message|
      refute_match NAMES, message
      refute_match(/, MD|, MPH|National Reporting/, message)
    end
  end

  # --- the guard: e-mail addresses and phone numbers (must-have 5) ---------------

  def test_the_guard_fails_on_an_email_address_naming_file_and_line
    body = text("Measure logic.", "", "Questions go to avery.testperson@example.org today.", "More logic.")
    offenses = guard_for("spec/notes.txt" => body)

    assert_equal 1, offenses.size, offenses.join("\n")
    assert offenses.first.start_with?("spec/notes.txt:3: "), offenses.first
    refute_match(/avery|testperson|example\.org|Questions/i, offenses.first, "the message does not repeat the text")
  end

  def test_the_guard_fails_on_a_phone_number_naming_file_and_line
    body = text("Measure logic.", "Call (505) 555-0100 for help.", "Or 505-555-0101.", "Or 505.555-0102.", "Done.")
    offenses = guard_for("spec/notes.txt" => body)

    assert_equal 3, offenses.size, offenses.join("\n")
    assert_equal %w[spec/notes.txt:2: spec/notes.txt:3: spec/notes.txt:4:], offenses.map { |msg| msg[/\A\S+:\d+:/] }
    refute(offenses.any? { |msg| msg.match?(/555|0100|Call|help/) }, "the message does not repeat the text")
  end

  def test_the_guard_passes_marker_lines_and_plain_measure_text
    raw = text(*MEASURE)

    assert_empty guard_for("spec/x.txt" => omitted(raw, MEASURE_NAMES), "spec/plain.txt" => text("Measure logic."))
  end

  # The guard knows patterns, not people: a bare name is the allow-list's job.
  def test_the_guard_alone_does_not_claim_to_find_names
    assert_empty guard_for("spec/x.txt" => text(*MEASURE))
  end

  def test_measure_numbers_and_dates_are_not_phone_numbers
    body = text("Performance period 2025-2026, codes 250.00-250.93, value 140-90.", "LOINC 4548-4 and 17856-6.")

    assert_empty guard_for("spec/logic.txt" => body)
  end

  def test_phone_number_forms_are_flagged
    body = text("Measure logic.", "Call 555.010.0199 today.", "Call 555 010 0199 today.", "Call +1 555 010 0199.",
                "Call (555) 010-0199.", "Fax 5550100199", "Dial 5550100199.", "Phone:5550100199", "Done.")

    assert_equal (2..8).map { |line| "spec/phones.txt:#{line}" }, locations(guard_for("spec/phones.txt" => body))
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
        found = locations(guard_for("spec/phones.txt" => text("Measure logic.", line, "Done.")))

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
        found = locations(guard_for("spec/phones.txt" => text("Measure logic.", line, "Done.")))

        assert_equal [ "spec/phones.txt:2" ], found, line.inspect
      end
    end
  end

  def test_spaced_ranges_and_signed_values_are_not_phone_numbers
    body = text("Ages 5 - 17 and 18 - 64, doses 100 - 200 - 300 mg, change +12 or +1500 from baseline.",
                "Codes 250.00 - 250.93, CPT 59000 - 59076, pages 79 - 83, period 2025 - 2026.")

    assert_empty guard_for("spec/codes.txt" => body)
  end

  UNICODE_EMAILS = [ "josé@example.org", "ávery.testperson@example.org", "owner@exämple.org",
                     "owner@example.örg", "josé+crs@mail.example.org" ].freeze

  def test_an_email_address_with_unicode_letters_is_flagged
    UNICODE_EMAILS.each do |address|
      [ "Questions go to #{address} today.", address, "Email:#{address}" ].each do |line|
        offenses = guard_for("spec/notes.txt" => text("Measure logic.", line, "Done."))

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
    assert_empty guard_for("spec/codes.txt" => body)
  end

  def test_cr_only_and_crlf_line_endings_are_guarded_line_by_line
    cr = "Body\rMeasure logic\rCall 555-010-0199.\r\rBody\r"
    crlf = "Body\r\nWrite to avery.testperson@example.org\r\n\r\n\r\nBody\r\nCall 555-010-0199.\r\n"

    assert_equal %w[cr.txt:3], locations(guard_for("cr.txt" => cr))
    assert_equal %w[crlf.txt:2 crlf.txt:6], locations(guard_for("crlf.txt" => crlf))
    assert_empty guard_for("cr.txt" => "Body\rMeasure logic\r#{MARKER}\r\rBody\r")
  end

  # --- the guard: which files (fail closed) -------------------------------------

  def mail_line(name = "avery.testperson") = "Write to #{name}@example.org"

  def test_files_are_guarded_recursively_in_sorted_order
    files = {
      "b/deep/c.txt" => text("Body", mail_line),
      "a.txt" => text("Body", "More body", mail_line("jordan.sample")),
      "b/clean.txt" => text("Body", MARKER)
    }

    assert_equal %w[a.txt:3 b/deep/c.txt:2], locations(guard_for(files))
  end

  def test_a_missing_root_is_an_offense
    missing = File.join(Dir.tmpdir, "contact-omission-missing-#{Process.pid}-#{rand(1_000_000)}")

    refute_path_exists missing
    refute_empty ContactOmission.guard_offenses(missing)
    with_list_file(list_for({})) { |list_path| refute_empty ContactOmission.offenses(missing, list_path: list_path) }
  end

  def test_an_empty_root_is_an_offense
    Dir.mktmpdir("contact-omission-empty-") do |root|
      refute_empty ContactOmission.guard_offenses(root)
      with_list_file(list_for({})) { |list_path| refute_empty ContactOmission.offenses(root, list_path: list_path) }
    end
  end

  def test_an_empty_directory_is_an_offense_naming_it
    with_tree("ok.txt" => text("Body"), "sub/real.txt" => text("Body")) do |root|
      FileUtils.mkdir_p(File.join(root, "sub/empty"))
      FileUtils.mkdir_p(File.join(root, ".hidden-empty"))
      FileUtils.mkdir_p(File.join(root, "outer/inner"))
      offenses = ContactOmission.guard_offenses(root)

      assert_equal %w[.hidden-empty outer/inner sub/empty], offenses.map { |msg| msg[/\A[^:]+/].chomp("/") }.sort,
                   offenses.join("\n")
    end
  end

  def test_a_root_holding_only_an_empty_directory_is_not_clean
    Dir.mktmpdir("contact-omission-hollow-") do |root|
      FileUtils.mkdir_p(File.join(root, "spec"))

      refute_empty ContactOmission.guard_offenses(root)
    end
  end

  def test_committed_evidence_has_no_empty_directory
    empty = Dir.glob("**/*/", File::FNM_DOTMATCH, base: EVIDENCE_DIR).select { |dir| Dir.empty?(File.join(EVIDENCE_DIR, dir)) }

    assert_empty empty
  end

  def test_every_file_is_guarded_whatever_its_name
    names = %w[notes.md data.json UPPER.TXT extensionless .dotfile .hidden/deep/x.txt sub/.env sub/table.csv]
    files = names.to_h { |name| [ name, text("Body", "More body", mail_line) ] }

    assert_equal names.sort.map { |name| "#{name}:3" }, locations(guard_for(files))
  end

  def test_a_clean_tree_of_mixed_file_names_passes
    names = %w[notes.md data.json UPPER.TXT extensionless .hidden/deep/x.txt]

    assert_empty guard_for(names.to_h { |name| [ name, text("Body", "Measure logic", MARKER) ] })
  end

  def test_a_zero_byte_file_is_an_offense
    offenses = guard_for("ok.txt" => text("Body"), "sub/empty.txt" => "")

    assert_equal 1, offenses.size, offenses.join("\n")
    assert offenses.first.start_with?("sub/empty.txt:"), offenses.first
  end

  def test_a_file_with_no_text_is_an_offense
    { "blank.txt" => " \n\t\n\f\n", "newlines.txt" => "\n\r\n", "spaces.txt" => "   " }.each do |name, body|
      offenses = guard_for("ok.txt" => text("Body"), "sub/#{name}" => body)

      assert_equal 1, offenses.size, "#{name}: #{offenses.join("\n")}"
      assert offenses.first.start_with?("sub/#{name}:"), offenses.first
    end
  end

  def test_symlinks_are_offenses_and_are_not_followed
    Dir.mktmpdir("contact-omission-outside-") do |outside|
      File.write(File.join(outside, "names.txt"), text("Body", mail_line))
      with_tree("ok.txt" => text("Body"), "sub/real.txt" => text("Body")) do |root|
        File.symlink(File.join(root, "ok.txt"), File.join(root, "link.txt"))
        File.symlink(outside, File.join(root, "linked-dir"))
        File.symlink(File.join(outside, "names.txt"), File.join(root, "sub/linked-names.txt"))
        File.symlink(File.join(root, "absent.txt"), File.join(root, "sub/dangling.txt"))
        offenses = ContactOmission.guard_offenses(root)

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

        refute_empty ContactOmission.guard_offenses(root)
      end
    end
  end

  def test_a_fifo_is_an_offense_and_is_never_opened
    with_tree("ok.txt" => text("Body")) do |root|
      File.mkfifo(File.join(root, "pipe.txt"))
      offenses = Timeout.timeout(20) { ContactOmission.guard_offenses(root) }

      assert_equal 1, offenses.size, offenses.join("\n")
      assert offenses.first.start_with?("pipe.txt:"), offenses.first
    end
  end

  def not_utf8_bodies
    {
      "utf16.txt" => "\xFF\xFE".b + "Write to avery.testperson@example.org\n".encode("UTF-16LE").b,
      "invalid.txt" => "Body \xC3\x28 and \xFF line\n".b,
      "nul.txt" => "Body\0line\n".b,
      "latin1.txt" => "Avery Testperson \xE9\n".b
    }
  end

  def test_files_that_are_not_utf8_text_are_offenses_not_crashes
    not_utf8_bodies.each do |name, body|
      offenses = guard_for("ok.txt" => text("Body — with a dash"), name => body)

      assert_equal 1, offenses.size, "#{name}: #{offenses.join("\n")}"
      assert offenses.first.start_with?("#{name}:"), offenses.first
      assert_includes offenses.first, "not UTF-8 text"
      refute_includes offenses.first, "Testperson"
    end
  end

  def test_guard_lint_and_omission_do_not_depend_on_the_locale_encoding
    external = Encoding.default_external
    verbose = $VERBOSE
    $VERBOSE = nil
    Encoding.default_external = Encoding::US_ASCII
    dash = { "dash.txt" => text("Body — with a dash", "Write to ávery.testperson@example.org") }
    raw = text("Bódy — one", "Ávery Testperson", "Dénominator")
    entry = entry_for(raw, [ 2 ])

    offenses = guard_for(not_utf8_bodies.merge(dash))

    assert_includes locations(offenses), "dash.txt:2"
    assert_equal not_utf8_bodies.size, offenses.count { |msg| msg.include?("not UTF-8 text") }
    assert_equal text("Bódy — one", MARKER, "Dénominator"), ContactOmission.omit(raw, entry)
    assert_empty ContactOmission.lint_file("spec/x.txt", omitted(raw, [ 2 ]), entry, rendering: raw)
    with_listed_tree("spec/x.txt" => [ raw, [ 2 ] ]) do |root, list_path|
      assert_empty ContactOmission.offenses(root, list_path: list_path)
    end
  ensure
    Encoding.default_external = external
    $VERBOSE = verbose
  end

  # --- offenses: the guard plus the list ---------------------------------------

  def test_offenses_is_clean_for_a_tree_that_matches_its_list
    raw = text(*MEASURE)
    with_listed_tree({ "spec/x.txt" => [ raw, MEASURE_NAMES ], "source/y.txt" => [ text(*FINDING_5), [ 3 ] ] },
                     "spec/unlisted.txt" => text("Measure logic.")) do |root, list_path|
      assert_empty ContactOmission.offenses(root, list_path: list_path)
    end
  end

  def test_offenses_fails_when_a_listed_line_of_a_committed_file_names_a_person
    raw = text(*MEASURE)
    with_listed_tree("spec/x.txt" => [ raw, MEASURE_NAMES ]) do |root, list_path|
      File.binwrite(File.join(root, "spec/x.txt"), omitted(raw, [ 3 ]))
      offenses = ContactOmission.offenses(root, list_path: list_path)

      assert(offenses.any? { |msg| msg.start_with?("spec/x.txt:4: ") }, offenses.join("\n"))
      refute(offenses.any? { |msg| msg.match?(NAMES) }, "an offense never repeats the line")
    end
  end

  def test_offenses_fails_when_a_committed_file_is_not_the_reviewed_one
    raw = text(*MEASURE)
    with_listed_tree("spec/x.txt" => [ raw, MEASURE_NAMES ]) do |root, list_path|
      File.binwrite(File.join(root, "spec/x.txt"), "#{omitted(raw, MEASURE_NAMES)}Added by Jordan Sample\n")
      offenses = ContactOmission.offenses(root, list_path: list_path)

      assert(offenses.any? { |msg| msg.start_with?("spec/x.txt: ") }, "a whole-file offense: #{offenses.join("\n")}")
      refute(offenses.any? { |msg| msg.match?(NAMES) }, "an offense never repeats the text")
    end
  end

  def test_offenses_fails_when_a_listed_file_is_missing
    raw = text(*MEASURE)
    with_listed_tree("spec/x.txt" => [ raw, MEASURE_NAMES ], "spec/gone.txt" => [ raw, MEASURE_NAMES ]) do |root, list_path|
      File.delete(File.join(root, "spec/gone.txt"))
      offenses = ContactOmission.offenses(root, list_path: list_path)

      assert_equal 1, offenses.size, offenses.join("\n")
      assert offenses.first.start_with?("spec/gone.txt: ", "spec/gone.txt:"), offenses.first
    end
  end

  def test_offenses_includes_the_guard
    raw = text(*MEASURE)
    with_listed_tree({ "spec/x.txt" => [ raw, MEASURE_NAMES ] },
                     "spec/unlisted.txt" => text("Measure logic.", "Call (505) 555-0100.")) do |root, list_path|
      FileUtils.mkdir_p(File.join(root, "empty"))
      offenses = ContactOmission.offenses(root, list_path: list_path)

      assert_equal ContactOmission.guard_offenses(root).sort, offenses.sort
      assert_includes locations(offenses), "spec/unlisted.txt:2"
      assert(offenses.any? { |msg| msg.start_with?("empty") }, offenses.join("\n"))
    end
  end

  def test_offenses_reports_a_refused_list_as_an_offense_and_does_not_raise
    raw = text(*MEASURE)
    with_tree("spec/x.txt" => omitted(raw, MEASURE_NAMES)) do |root|
      [ "not json {", list_for("spec/x.txt" => entry_for(raw, MEASURE_NAMES)).merge("marker" => "[omitted]") ].each do |content|
        with_list_file(content) do |list_path|
          offenses = ContactOmission.offenses(root, list_path: list_path)

          refute_empty offenses, "a list that cannot be trusted is never a pass"
          assert(offenses.all?(String))
        end
      end
    end
  end

  # --- the committed tree (must-have 8) -----------------------------------------

  def test_committed_evidence_lints_clean
    offenses = ContactOmission.offenses(EVIDENCE_DIR)

    assert_empty offenses, offenses.join("\n")
    assert_empty ContactOmission.guard_offenses(EVIDENCE_DIR)
  end

  def test_the_committed_list_lists_the_v26_rendering_and_each_listed_file_exists
    files = committed_list.fetch("files")

    assert_includes files.keys, RENDERING_KEY
    refute_empty files.fetch(RENDERING_KEY).fetch("lines")
    files.each_key do |relative|
      assert_equal relative, relative.delete_prefix("/").squeeze("/"), "a path relative to docs/measures/evidence"
      refute_includes relative.split("/"), ".."
      assert File.file?(File.join(EVIDENCE_DIR, relative)), "#{relative} is listed but not committed"
    end
  end

  def test_every_committed_listed_file_has_the_listed_sha256
    committed_list.fetch("files").each do |relative, entry|
      assert_equal entry.fetch("omitted_sha256"), Digest::SHA256.file(File.join(EVIDENCE_DIR, relative)).hexdigest, relative
    end
  end

  # The pin of a rendering is `spec_source.text_rendering` of its version's
  # evidence.lock.json; the pin of an extract is its `extracts` row.
  def lock_pin(relative)
    version, kind, name = relative.split("/", 3)
    lock = JSON.parse(File.read(File.join(EVIDENCE_DIR, version, "evidence.lock.json"), encoding: "UTF-8"))
    if kind == "source"
      rendering = lock.fetch("spec_source").fetch("text_rendering")
      rendering.fetch("sha256") if rendering.fetch("file") == "source/#{name}"
    elsif kind == "spec"
      lock.fetch("extracts")[name]
    end
  end

  def test_every_committed_listed_sha256_is_the_one_pinned_in_its_evidence_lock
    committed_list.fetch("files").each do |relative, entry|
      pin = lock_pin(relative)

      refute_nil pin, "#{relative} has no pin in its evidence.lock.json"
      assert_equal pin, entry.fetch("omitted_sha256"), relative
    end
    assert_equal provenance_sha256(TEXT_HEADING), committed_list.fetch("files").fetch(RENDERING_KEY).fetch("omitted_sha256")
  end

  def test_every_listed_line_of_each_committed_file_is_the_marker_and_no_other_line_is
    committed_list.fetch("files").each do |relative, entry|
      lines = split(read_utf8(File.join(EVIDENCE_DIR, relative)))
      markers = lines.each_index.select { |i| line_text(lines[i]).sub(/\A[ \t\f]*/, "") == MARKER }.map { |i| i + 1 }

      assert_equal entry.fetch("lines").map { |line| line.fetch("line") }, markers, relative
    end
  end

  def test_the_committed_list_holds_only_hashes_and_line_numbers
    list = committed_list

    assert_equal %w[description files marker], list.keys.sort
    assert_equal MARKER, list.fetch("marker")
    assert_kind_of String, list.fetch("description")
    list.fetch("files").each do |relative, entry|
      assert_equal %w[lines omitted_sha256 rendering_sha256], entry.keys.sort, relative
      assert_match HEX64, entry.fetch("rendering_sha256"), relative
      assert_match HEX64, entry.fetch("omitted_sha256"), relative
      numbers = entry.fetch("lines").map do |line|
        assert_equal %w[line sha256], line.keys.sort, relative
        assert_kind_of Integer, line.fetch("line"), relative
        assert_match HEX64, line.fetch("sha256"), relative
        line.fetch("line")
      end

      assert_equal numbers.sort.uniq, numbers, "#{relative}: line numbers ascend without repeats"
      assert_operator numbers.first, :>=, 1, relative unless numbers.empty?
      assert_equal entry.fetch("rendering_sha256") == entry.fetch("omitted_sha256"), numbers.empty?,
                   "#{relative}: the two hashes are equal exactly when no line is listed"
    end
  end

  def test_the_committed_list_description_names_no_person_or_contact
    with_tree("description.txt" => "#{committed_list.fetch('description')}\n") do |root|
      assert_empty ContactOmission.guard_offenses(root)
    end
  end

  def test_committed_evidence_holds_only_regular_files_with_text
    entries = Dir.glob("**/*", File::FNM_DOTMATCH, base: EVIDENCE_DIR).reject { |entry| File.basename(entry) == "." }
    odd = entries.reject do |entry|
      stat = File.lstat(File.join(EVIDENCE_DIR, entry))
      stat.directory? || (stat.file? && !read_utf8(File.join(EVIDENCE_DIR, entry)).scrub.strip.empty?)
    end

    assert_empty odd, "entries under docs/measures/evidence that are not directories or regular files with text"
  end

  # --- provenance ----------------------------------------------------------------

  def test_provenance_records_the_pdftotext_version
    assert_match(/^\|\s*pdftotext\s*\|\s*[^|\s][^|]*\|\s*$/, provenance_section(TEXT_HEADING))
  end

  def test_provenance_records_the_omission_step
    assert_match(/^\|\s*Omission step\s*\|[^|]*rake evidence:render_v26[^|]*\|\s*$/,
                 provenance_section(TEXT_HEADING))
  end

  def test_provenance_names_the_allow_list_file
    assert_includes File.read(PROVENANCE, encoding: "UTF-8"), "contact_omissions.json"
  end

  def test_evidence_rake_tasks_are_defined
    out, status = Open3.capture2e("bundle", "exec", "rake", "-P", chdir: REPO_ROOT)

    assert_predicate status, :success?, out
    %w[evidence:render_v26 evidence:omit_contacts evidence:contact_lint].each do |task|
      assert_match(/^rake #{Regexp.escape(task)}$/, out)
    end
  end

  # --- rake tasks, run on a scratch copy of the repo tree --------------------------

  SCRATCH_EVIDENCE = "docs/measures/evidence"
  SCRATCH_RENDERING = "#{SCRATCH_EVIDENCE}/#{RENDERING_KEY}".freeze
  SCRATCH_EXTRACT_KEY = "crs-v25/spec/synthetic-measure.txt"
  SCRATCH_BODY = "synthetic committed rendering\n"
  # The owner line is line 2.
  SYNTHETIC_PAGE = [ "2.1.2.1   Owner and Contact", "          Program X: Avery Testperson, MD", "",
                     "2.1.2.2.  National Reporting", "          NATIONAL — synthetic" ].freeze
  # Owner lines on lines 12 and 13.
  LONG_PAGE = [ *Array.new(10) { |i| "Synthetic body line #{i + 1}." }, "2.1.2.1   Owner and Contact",
                "          Program X: Avery Testperson, MD", "          Jordan Sample, MPH", "",
                "2.1.2.2   National Reporting" ].freeze
  LONG_PAGE_OMITTED = LONG_PAGE.dup.tap { |lines| lines[11] = lines[12] = "          #{MARKER}" }.map { |line| "#{line}\n" }.join.freeze
  # What pdftotext prints when the text is not the reviewed one: one line more
  # at the top, so every listed number lands one line too high.
  SHIFTED_PAGE = [ "A line the reviewed rendering does not have.", *SYNTHETIC_PAGE ].freeze
  SCRATCH_EXTRACT = [ "[EVIDENCE EXTRACT — do not edit by hand]", "", "Owner and Contact", "Ávery Testperson, MD", "",
                      "2.1.2.2.", "", "NATIONAL — synthetic" ].freeze
  NOT_A_CRASH = /rake aborted!|Errno::|\.rb:\d+:in /

  # A scratch tree with its own Rakefile, a synthetic rendering, a synthetic
  # "PDF", a PROVENANCE.md that records that PDF's sha256 and an allow-list that
  # lists the synthetic rendering (`listed` lines of `reviewed`) and, when given,
  # synthetic extracts ({ relative => [raw, listed lines] }, written raw). The
  # tasks never touch the committed tree. Everything else is linked from the repo.
  def with_scratch_repo(reviewed: SYNTHETIC_PAGE, listed: [ 2 ], rendering_sha: nil, extracts: {})
    Dir.mktmpdir("contact-omission-repo-") do |repo|
      (Dir.children(REPO_ROOT) - %w[.git docs tmp Rakefile]).each do |entry|
        File.symlink(File.join(REPO_ROOT, entry), File.join(repo, entry))
      end
      FileUtils.cp(File.join(REPO_ROOT, "Rakefile"), repo)
      pdf = File.join(repo, "synthetic.pdf")
      File.binwrite(pdf, "%PDF-1.4 synthetic, not a real document\n")
      FileUtils.mkdir_p(File.dirname(File.join(repo, SCRATCH_RENDERING)))
      File.write(File.join(repo, SCRATCH_RENDERING), SCRATCH_BODY)
      write_scratch_provenance(repo, pdf, rendering_sha)
      write_scratch_list(repo, reviewed, listed, extracts)
      yield repo, pdf
    end
  end

  def write_scratch_provenance(repo, pdf, rendering_sha)
    head, tail = File.read(PROVENANCE, encoding: "UTF-8").split(PDF_HEADING, 2)
    tail, text_section = tail.split(TEXT_HEADING, 2)
    text_section = text_section.sub(/`[0-9a-f]{64}`/, "`#{rendering_sha}`") if rendering_sha
    File.write(File.join(File.dirname(File.join(repo, SCRATCH_RENDERING)), "PROVENANCE.md"),
               "#{head}#{PDF_HEADING}#{tail.sub(/`[0-9a-f]{64}`/, "`#{Digest::SHA256.file(pdf).hexdigest}`")}" \
               "#{TEXT_HEADING}#{text_section}")
  end

  def write_scratch_list(repo, reviewed, listed, extracts)
    files = { RENDERING_KEY => entry_for(text(*reviewed), listed) }
    extracts.each do |relative, (raw, numbers)|
      path = File.join(repo, SCRATCH_EVIDENCE, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, raw)
      files[relative] = entry_for(raw, numbers)
    end
    File.write(File.join(repo, SCRATCH_EVIDENCE, "contact_omissions.json"), JSON.pretty_generate(list_for(files)))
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

  def recorded_version = recorded_pdftotext[/\S+\z/]

  # `page` is what the stand-in pdftotext prints; `reviewed` and `listed` are
  # what the scratch allow-list was built from (by default the same page).
  def render_v26_in_scratch(version, page: SYNTHETIC_PAGE, reviewed: page, listed: [ 2 ], rendering_sha: nil)
    committed = Digest::SHA256.file(RENDERING).hexdigest
    with_scratch_repo(reviewed: reviewed, listed: listed, rendering_sha: rendering_sha) do |repo, pdf|
      out, status = with_pdftotext(version, page) { |env| rake_in(repo, env, "evidence:render_v26", "PDF=#{pdf}") }
      yield out, status, File.binread(File.join(repo, SCRATCH_RENDERING)), repo
    end

    assert_equal committed, Digest::SHA256.file(RENDERING).hexdigest, "the committed rendering is never rewritten"
  end

  def test_render_v26_writes_the_omitted_rendering_of_the_recorded_pdf
    render_v26_in_scratch(recorded_version) do |out, status, rendering|
      expected = SYNTHETIC_PAGE.dup.tap { |lines| lines[1] = "          #{MARKER}" }

      assert_predicate status, :success?, out
      assert_equal text(*expected).b, rendering
    end
  end

  # The task reports what it replaced, by line number only.
  def test_render_v26_prints_the_replaced_line_numbers_and_the_new_sha256
    render_v26_in_scratch(recorded_version, page: LONG_PAGE, listed: [ 12, 13 ]) do |out, status, rendering|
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
    render_v26_in_scratch(recorded_version, page: LONG_PAGE, listed: [ 12, 13 ], rendering_sha: sha256) do |out, status, _|
      assert_predicate status, :success?, out
      assert_match(/PROVENANCE/, out)
      assert_match(/\b(?:equals|matches|same as)\b/i, out, "says the new sha256 equals the recorded one")
      refute_match(differs, out)
    end
    render_v26_in_scratch(recorded_version, page: LONG_PAGE, listed: [ 12, 13 ], rendering_sha: "0" * 64) do |out, status, _|
      assert_predicate status, :success?, out
      assert_match(/PROVENANCE/, out)
      assert_match(differs, out, "says the new sha256 does not equal the recorded one")
    end
  end

  # The list alone decides which lines go: a line that merely looks like an
  # owner line stays when the reviewed list does not name it.
  def test_render_v26_replaces_only_the_listed_lines
    render_v26_in_scratch(recorded_version, page: LONG_PAGE, listed: [ 12 ]) do |out, status, rendering|
      expected = LONG_PAGE.dup.tap { |lines| lines[11] = "          #{MARKER}" }

      assert_predicate status, :success?, out
      assert_equal text(*expected).b, rendering
    end
  end

  # A refusal: pdftotext prints a text other than the reviewed one.
  def test_render_v26_writes_nothing_when_the_rendered_text_is_not_the_reviewed_one
    render_v26_in_scratch(recorded_version, page: SHIFTED_PAGE, reviewed: SYNTHETIC_PAGE) do |out, status, rendering|
      refute_predicate status, :success?, "render_v26 must abort when the omission refuses"
      assert_equal SCRATCH_BODY.b, rendering, "nothing written"
      refute_empty out.strip, "a refusal says why"
      refute_match(/Testperson|Program X|National Reporting|reviewed rendering does not have/, out, "never the text of a line")
      refute_match(NOT_A_CRASH, out, "a clear message, not a crash with a backtrace")
    end
  end

  # A refusal: the list is mis-anchored (the number lands on the closing
  # heading, the hash is the owner line's), so nothing may be wiped.
  def test_render_v26_writes_nothing_when_the_list_is_mis_anchored
    committed = Digest::SHA256.file(RENDERING).hexdigest
    with_scratch_repo do |repo, pdf|
      raw = text(*SYNTHETIC_PAGE)
      list = list_for(RENDERING_KEY => entry_for(raw, [ 4 ], hashed_from: { 4 => 2 }))
      File.write(File.join(repo, SCRATCH_EVIDENCE, "contact_omissions.json"), JSON.pretty_generate(list))
      out, status = with_pdftotext(recorded_version) { |env| rake_in(repo, env, "evidence:render_v26", "PDF=#{pdf}") }

      refute_predicate status, :success?, "render_v26 must abort when the omission refuses"
      assert_equal SCRATCH_BODY.b, File.binread(File.join(repo, SCRATCH_RENDERING)), "nothing written"
      assert_match(/\b4\b/, out, "the refusal names the line number")
      refute_match(/Testperson|Program X|National Reporting/, out, "never the text of a line")
      refute_match(NOT_A_CRASH, out, "a clear message, not a crash with a backtrace")
    end

    assert_equal committed, Digest::SHA256.file(RENDERING).hexdigest, "the committed rendering is never rewritten"
  end

  def test_render_v26_writes_nothing_when_the_list_does_not_list_the_rendering
    with_scratch_repo do |repo, pdf|
      File.write(File.join(repo, SCRATCH_EVIDENCE, "contact_omissions.json"), JSON.pretty_generate(list_for({})))
      out, status = with_pdftotext(recorded_version) { |env| rake_in(repo, env, "evidence:render_v26", "PDF=#{pdf}") }

      refute_predicate status, :success?, out
      assert_equal SCRATCH_BODY.b, File.binread(File.join(repo, SCRATCH_RENDERING)), "nothing written"
      refute_match(/Testperson|Program X/, out)
      refute_match(NOT_A_CRASH, out, "a clear message, not a crash with a backtrace")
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
      refute_match(NOT_A_CRASH, out, "a clear message, not a crash with a backtrace")
      assert_equal SCRATCH_BODY.b, rendering, "nothing written"
    end
  end

  def test_render_v26_refuses_a_pdf_other_than_the_recorded_one
    with_scratch_repo do |repo, pdf|
      File.binwrite(pdf, "%PDF-1.4 another synthetic document\n")
      out, status = with_pdftotext(recorded_version) { |env| rake_in(repo, env, "evidence:render_v26", "PDF=#{pdf}") }

      refute_predicate status, :success?, out
      assert_match(/sha256/i, out)
      assert_equal SCRATCH_BODY.b, File.binread(File.join(repo, SCRATCH_RENDERING)), "nothing written"
    end
  end

  # The task reads and writes UTF-8 whatever the locale says.
  def test_omit_contacts_task_omits_with_the_files_entry_under_the_c_locale
    raw = text(*SCRATCH_EXTRACT)
    with_scratch_repo(extracts: { SCRATCH_EXTRACT_KEY => [ raw, [ 4 ] ] }) do |repo, _|
      file = File.join(repo, SCRATCH_EVIDENCE, SCRATCH_EXTRACT_KEY)
      out, status = rake_in(repo, { "LANG" => "C", "LC_ALL" => "C" }, "evidence:omit_contacts", "FILE=#{file}")

      assert_predicate status, :success?, out.scrub
      assert_equal omitted(raw, [ 4 ]).b, File.binread(file)
      refute_match(/Testperson/, out.scrub)
    end
  end

  def test_omit_contacts_task_refuses_a_file_that_is_not_listed
    raw = text(*SCRATCH_EXTRACT)
    with_scratch_repo do |repo, _|
      file = File.join(repo, SCRATCH_EVIDENCE, SCRATCH_EXTRACT_KEY)
      FileUtils.mkdir_p(File.dirname(file))
      File.binwrite(file, raw)
      out, status = rake_in(repo, {}, "evidence:omit_contacts", "FILE=#{file}")

      refute_predicate status, :success?, "omit_contacts must abort for a file the list does not name"
      assert_equal raw.b, File.binread(file), "nothing written"
      assert_includes out, SCRATCH_EXTRACT_KEY, "the refusal names the file"
      refute_match(/Testperson/, out.scrub)
      refute_match(NOT_A_CRASH, out, "a clear message, not a crash with a backtrace")
    end
  end

  def test_omit_contacts_task_refuses_a_file_that_is_not_the_reviewed_text
    raw = text(*SCRATCH_EXTRACT)
    with_scratch_repo(extracts: { SCRATCH_EXTRACT_KEY => [ raw, [ 4 ] ] }) do |repo, _|
      file = File.join(repo, SCRATCH_EVIDENCE, SCRATCH_EXTRACT_KEY)
      edited = raw.sub("Ávery Testperson, MD", "Ávery Testperson, MD, and Jordan Sample")
      File.binwrite(file, edited)
      out, status = rake_in(repo, {}, "evidence:omit_contacts", "FILE=#{file}")

      refute_predicate status, :success?, "omit_contacts must abort when the omission refuses"
      assert_equal edited.b, File.binread(file), "nothing written"
      refute_match(/Testperson|Jordan Sample/, out.scrub)
      refute_match(NOT_A_CRASH, out, "a clear message, not a crash with a backtrace")
    end
  end

  def test_contact_lint_task_is_clean_after_a_render_and_fails_naming_file_and_line_after_an_edit
    render_v26_in_scratch(recorded_version, page: LONG_PAGE, listed: [ 12, 13 ]) do |out, status, _, repo|
      assert_predicate status, :success?, out
      clean, clean_status = rake_in(repo, {}, "evidence:contact_lint")

      assert_predicate clean_status, :success?, clean
      refute_empty clean.strip, "a clean run says so"

      edited = LONG_PAGE_OMITTED.lines.tap { |lines| lines[12] = "          Jordan Sample, MPH\n" }.join
      File.binwrite(File.join(repo, SCRATCH_RENDERING), edited)
      failed, failed_status = rake_in(repo, {}, "evidence:contact_lint")

      refute_predicate failed_status, :success?, "contact_lint must abort on an offense"
      assert_match(/^#{Regexp.escape(RENDERING_KEY)}:13: /, failed)
      refute_match(/Jordan Sample/, failed, "offenses name file and line, never the text")
      refute_match(NOT_A_CRASH, failed, "a clear message, not a crash with a backtrace")
    end
  end

  def test_contact_lint_task_fails_before_the_rendering_is_the_reviewed_one
    with_scratch_repo do |repo, _|
      out, status = rake_in(repo, {}, "evidence:contact_lint")

      refute_predicate status, :success?, "the scratch rendering is not the omission of the listed text"
      assert_match(/^#{Regexp.escape(RENDERING_KEY)}:/, out)
      refute_match(NOT_A_CRASH, out, "a clear message, not a crash with a backtrace")
    end
  end

  # --- pdftotext and reproducibility -----------------------------------------------

  def test_pdf_text_and_render_raise_when_pdftotext_fails
    raw = text(*MEASURE)
    Dir.mktmpdir("contact-omission-render-") do |dir|
      absent = File.join(dir, "absent.pdf")

      assert_raises(StandardError) { ContactOmission.pdf_text(absent) }
      error = assert_raises(StandardError) { ContactOmission.render(absent, entry_for(raw, MEASURE_NAMES)) }
      refute_kind_of ArgumentError, error, "render takes the PDF and the entry"
    end
  end

  def test_re_rendering_the_published_pdf_reproduces_the_committed_sha256
    pdf = ENV["ROOK_CRS_V26_PDF"].to_s
    skip NO_PDF if pdf.empty?
    flunk "ROOK_CRS_V26_PDF is set but does not name a readable file" unless File.file?(pdf) && File.readable?(pdf)

    assert_equal provenance_sha256(PDF_HEADING), Digest::SHA256.file(pdf).hexdigest,
                 "the PDF is not the one recorded in PROVENANCE.md"
    entry = ContactOmission.entry(ContactOmission.load_list, RENDERING_KEY)
    raw = ContactOmission.pdf_text(pdf)
    rendered = ContactOmission.render(pdf, entry)

    assert_equal entry.fetch("rendering_sha256"), Digest::SHA256.hexdigest(raw)
    assert_equal provenance_sha256(TEXT_HEADING), Digest::SHA256.hexdigest(rendered)
    assert_equal Digest::SHA256.file(RENDERING).hexdigest, Digest::SHA256.hexdigest(rendered)
    assert_empty ContactOmission.lint_file(RENDERING_KEY, read_utf8(RENDERING), entry, rendering: raw)
  end
end
