# frozen_string_literal: true

# Steps for features/harness/source_contact_omission.feature (rook#245).
# Every name in the synthetic texts is invented.

require "digest"
require "fileutils"
require "json"
require "tmpdir"
require_relative "../../../test/support/contact_omission"

module SourceContactOmissionWorld
  REPO_ROOT = File.expand_path("../../..", __dir__).freeze
  EVIDENCE_DIR = File.join(REPO_ROOT, "docs/measures/evidence").freeze
  SOURCE_DIR = File.join(EVIDENCE_DIR, "crs-v26/source").freeze
  RENDERING = File.join(SOURCE_DIR, "GPRAMeasuresV260.txt").freeze
  RENDERING_KEY = "crs-v26/source/GPRAMeasuresV260.txt"
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md").freeze
  PDF_HEADING = "## The published PDF (not committed)"
  TEXT_HEADING = "## The committed text rendering"
  SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  PDF_ENV = "ROOK_CRS_V26_PDF"
  NO_PDF_MESSAGE = "the CRS v26 PDF is not available (set #{PDF_ENV} to its path): a skip is not a pass".freeze
  MARKER = "[owner and contact omitted]"
  LINE = /[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+/
  SLIPPED_EXTRACT = "spec/slipped-owner.txt"
  # The owner line is line 5; the closing heading (with a trailing dot) is line 6.
  SYNTHETIC_TEXT = <<~TEXT
    [EVIDENCE EXTRACT — do not edit by hand]

    2.1.2     Diabetes: Synthetic Measure
    2.1.2.1   Owner and Contact
              Program X: Jordan Sample, MPH
    2.1.2.2.  National Reporting
              NATIONAL (synthetic measure text)
    2.1.2.3   Denominators
              Synthetic denominator text.
  TEXT
  OWNER_LINE = 5
  NAMES = /Jordan|Sample|Avery|Testperson|Program X/

  def contact_sha(text) = Digest::SHA256.hexdigest(text)

  def contact_lines(text) = text.scan(LINE)

  # The omission of `numbers`, worked out here and not by the code under test.
  def contact_omitted(raw, numbers)
    contact_lines(raw).each_with_index.map do |line, index|
      numbers.include?(index + 1) ? "#{line[/\A[ \t\f]*/]}#{MARKER}#{line[/(?:\r\n|\r|\n)\z/]}" : line
    end.join
  end

  # An allow-list entry for `raw`. `hashed_from` maps a listed number to the raw
  # line its hash is taken from (a mis-anchored list).
  def contact_entry(raw, numbers, hashed_from: {})
    lines = contact_lines(raw)
    {
      "rendering_sha256" => contact_sha(raw),
      "omitted_sha256" => contact_sha(contact_omitted(raw, numbers)),
      "lines" => numbers.map do |number|
        { "line" => number, "sha256" => contact_sha(lines.fetch(hashed_from.fetch(number, number) - 1).sub(/(?:\r\n|\r|\n)\z/, "")) }
      end
    }
  end

  # A scratch evidence tree holding `body` at `relative`, and a list naming it.
  def write_listed_extract(relative, body, entry)
    @contact_tmp = Dir.mktmpdir("harness-contact-omission-")
    @contact_root = File.join(@contact_tmp, "evidence")
    path = File.join(@contact_root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
    @contact_list = File.join(@contact_tmp, "contact_omissions.json")
    list = { "description" => "synthetic allow-list", "marker" => MARKER, "files" => { relative => entry } }
    File.write(@contact_list, JSON.pretty_generate(list))
  end

  def contact_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def provenance_sha256(heading)
    lines = File.read(PROVENANCE).lines
    start = lines.index { |line| line.strip == heading }
    contact_assert start, "PROVENANCE.md must have the heading #{heading.inspect}"
    section = lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }.join
    match = section.match(SHA256_ROW)
    contact_assert match, "PROVENANCE.md #{heading.inspect} must have a sha256 row"
    match[1]
  end
end

World(SourceContactOmissionWorld)

Before do
  @contact_tmp = nil
end

After do
  FileUtils.rm_rf(@contact_tmp) if @contact_tmp
end

When(%r{\Athe name lint runs over docs/measures/evidence\z}) do
  @contact_offenses = ContactOmission.offenses(SourceContactOmissionWorld::EVIDENCE_DIR)
end

Then("no line is an Owner or Contact line other than the omission marker") do
  contact_assert @contact_offenses.empty?,
                 "name lint must be clean:\n#{@contact_offenses.join("\n")}"
  list = ContactOmission.load_list
  entry = ContactOmission.entry(list, SourceContactOmissionWorld::RENDERING_KEY)
  lines = contact_lines(File.read(SourceContactOmissionWorld::RENDERING, encoding: "UTF-8"))
  contact_assert !entry.fetch("lines").empty?, "the allow-list must list the rendering's omitted lines"
  entry.fetch("lines").each do |listed|
    line = lines.fetch(listed.fetch("line") - 1).strip
    contact_assert line == ContactOmission::MARKER,
                   "GPRAMeasuresV260.txt:#{listed.fetch('line')} is listed but is not the omission marker"
  end
  committed = Digest::SHA256.file(SourceContactOmissionWorld::RENDERING).hexdigest
  contact_assert committed == entry.fetch("omitted_sha256"),
                 "GPRAMeasuresV260.txt must have the sha256 the allow-list records"
end

Given(%r{\Athe PDF whose sha256 is recorded in PROVENANCE\.md\z}) do
  pdf = ENV[SourceContactOmissionWorld::PDF_ENV].to_s
  skip_this_scenario(SourceContactOmissionWorld::NO_PDF_MESSAGE) if pdf.empty?
  contact_assert File.file?(pdf) && File.readable?(pdf),
                 "#{SourceContactOmissionWorld::PDF_ENV} is set but does not name a readable file"
  recorded = provenance_sha256(SourceContactOmissionWorld::PDF_HEADING)
  contact_assert Digest::SHA256.file(pdf).hexdigest == recorded,
                 "the PDF is not the one recorded in PROVENANCE.md"
  @contact_pdf = pdf
end

When("pdftotext and the omission step run") do
  entry = ContactOmission.entry(ContactOmission.load_list, SourceContactOmissionWorld::RENDERING_KEY)
  @contact_rendered = ContactOmission.render(@contact_pdf, entry)
end

Then("the result's sha256 equals the one recorded") do
  actual = Digest::SHA256.hexdigest(@contact_rendered)
  recorded = provenance_sha256(SourceContactOmissionWorld::TEXT_HEADING)
  contact_assert actual == recorded,
                 "re-rendered sha256 #{actual} does not equal the recorded #{recorded}"
  committed = Digest::SHA256.file(SourceContactOmissionWorld::RENDERING).hexdigest
  contact_assert actual == committed,
                 "re-rendered sha256 #{actual} does not equal the committed file's #{committed}"
end

# The list names line 5 of the extract; the committed extract still carries the name there.
Given("an extract whose listed Owner line names a person") do
  raw = SourceContactOmissionWorld::SYNTHETIC_TEXT
  @contact_expected = [ SourceContactOmissionWorld::SLIPPED_EXTRACT, SourceContactOmissionWorld::OWNER_LINE ]
  write_listed_extract(SourceContactOmissionWorld::SLIPPED_EXTRACT, raw,
                       contact_entry(raw, [ SourceContactOmissionWorld::OWNER_LINE ]))
end

When("the name lint runs") do
  contact_assert @contact_root, "tmp extract tree missing"
  @contact_offenses = ContactOmission.offenses(@contact_root, list_path: @contact_list)
end

Then("it fails naming the file and line") do
  offenses = @contact_offenses || []
  prefix = "#{@contact_expected.join(':')}: "
  contact_assert offenses.any? { |msg| msg.start_with?(prefix) },
                 "name lint must name #{prefix.strip}\n#{offenses.join("\n")}"
  contact_assert offenses.none? { |msg| msg.match?(SourceContactOmissionWorld::NAMES) },
                 "an offense must not repeat the line's text"
end

# The whole-text sha256 is the one the list records, so only the line's own hash can stop the omission.
Given("a rendering whose listed Owner line is not the reviewed one") do
  @contact_raw = SourceContactOmissionWorld::SYNTHETIC_TEXT.dup.freeze
  @contact_entry = contact_entry(@contact_raw, [ SourceContactOmissionWorld::OWNER_LINE ])
  @contact_entry["lines"][0]["sha256"] = contact_sha("          Program X: Avery Testperson, MD")
  @contact_refused_line = SourceContactOmissionWorld::OWNER_LINE
end

# Finding 5: the number lands on `2.1.2.2.  National Reporting`; the hash is the owner line's.
Given("a rendering whose list lands one line too low, on the closing heading") do
  owner = SourceContactOmissionWorld::OWNER_LINE
  @contact_raw = SourceContactOmissionWorld::SYNTHETIC_TEXT.dup.freeze
  @contact_entry = contact_entry(@contact_raw, [ owner + 1 ], hashed_from: { owner + 1 => owner })
  @contact_refused_line = owner + 1
end

When("the omission step runs") do
  @contact_result = :nothing
  @contact_refusal = nil
  begin
    @contact_result = ContactOmission.omit(@contact_raw, @contact_entry)
  rescue ContactOmission::Refused => error
    @contact_refusal = error
  end
end

Then("it refuses naming the line and returns nothing") do
  contact_assert @contact_refusal, "the omission must refuse (it returned #{@contact_result == :nothing ? 'nothing' : 'a text'})"
  contact_assert @contact_result == :nothing, "a refusal returns nothing"
  contact_assert @contact_refusal.message.match?(/\b#{@contact_refused_line}\b/),
                 "the refusal must name line #{@contact_refused_line}: #{@contact_refusal.message}"
  contact_assert !@contact_refusal.message.match?(SourceContactOmissionWorld::NAMES),
                 "the refusal must not repeat the line's text"
end

Then("no measure text is replaced") do
  contact_assert @contact_raw == SourceContactOmissionWorld::SYNTHETIC_TEXT, "the raw text is untouched"
  contact_assert !@contact_refusal.message.match?(/National Reporting|NATIONAL|Denominators/),
                 "the refusal must not repeat measure text"
end
