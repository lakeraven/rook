# frozen_string_literal: true

# Steps for features/harness/source_contact_omission.feature (rook#245).
# Every name in the synthetic extract is invented.

require "digest"
require "fileutils"
require "tmpdir"
require_relative "../../../test/support/contact_omission"

module SourceContactOmissionWorld
  REPO_ROOT = File.expand_path("../../..", __dir__).freeze
  EVIDENCE_DIR = File.join(REPO_ROOT, "docs/measures/evidence").freeze
  SOURCE_DIR = File.join(EVIDENCE_DIR, "crs-v26/source").freeze
  RENDERING = File.join(SOURCE_DIR, "GPRAMeasuresV260.txt").freeze
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md").freeze
  PDF_HEADING = "## The published PDF (not committed)"
  TEXT_HEADING = "## The committed text rendering"
  SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  PDF_ENV = "ROOK_CRS_V26_PDF"
  NO_PDF_MESSAGE = "the CRS v26 PDF is not available (set #{PDF_ENV} to its path): a skip is not a pass".freeze
  SLIPPED_EXTRACT = "spec/slipped-owner.txt"
  SLIPPED_LINE = 5
  REMNANT_EXTRACT = "spec/slipped-after-remnant.txt"
  REMNANT_LINE = 9
  SECOND_NAME_EXTRACT = "spec/second-name.txt"
  SECOND_NAME_LINE = 8
  PAGE_TITLE_EXTRACT = "spec/name-in-page-title-column.txt"
  PAGE_TITLE_LINE = 7
  PROSE_EXTRACT = "spec/name-introduced-by-prose.txt"
  PROSE_LINE = 5

  def write_synthetic_extract(relative, body)
    @contact_tmp = Dir.mktmpdir("harness-contact-omission-")
    path = File.join(@contact_tmp, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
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
  rendering = File.read(SourceContactOmissionWorld::RENDERING)
  contact_assert rendering.include?(ContactOmission::MARKER),
                 "GPRAMeasuresV260.txt must carry the omission marker"
  contact_assert ContactOmission.omit(rendering) == rendering,
                 "GPRAMeasuresV260.txt must be a fixed point of the omission step"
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
  @contact_rendered = ContactOmission.render(@contact_pdf)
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

Given("an extract with an Owner line that names a person") do
  @contact_expected = [ SourceContactOmissionWorld::SLIPPED_EXTRACT, SourceContactOmissionWorld::SLIPPED_LINE ]
  write_synthetic_extract(SourceContactOmissionWorld::SLIPPED_EXTRACT, <<~EXTRACT)
    [EVIDENCE EXTRACT — do not edit by hand]

    2.1.2     Diabetes: Synthetic Measure
    2.1.2.1   Owner and Contact
              Program X: Jordan Sample, MPH

    2.1.2.2   National Reporting
  EXTRACT
end

# The superseded plain (non-layout) extract shape: heading, blank, page-furniture remnant, blank, name, bare section number.
Given("an extract with an Owner name after a blank line and a page remnant") do
  @contact_expected = [ SourceContactOmissionWorld::REMNANT_EXTRACT, SourceContactOmissionWorld::REMNANT_LINE ]
  write_synthetic_extract(SourceContactOmissionWorld::REMNANT_EXTRACT, <<~EXTRACT)
    [EVIDENCE EXTRACT — do not edit by hand]

    2.1.2.1

    Owner and Contact

    Version 25.0

    Program X: Jordan Sample, MPH
    2.1.2.2

    National Reporting
  EXTRACT
end

# The owner region runs to the next section heading: a blank line does not end it.
Given("an extract with a second Owner name after a blank line") do
  @contact_expected = [ SourceContactOmissionWorld::SECOND_NAME_EXTRACT, SourceContactOmissionWorld::SECOND_NAME_LINE ]
  write_synthetic_extract(SourceContactOmissionWorld::SECOND_NAME_EXTRACT, <<~EXTRACT)
    [EVIDENCE EXTRACT — do not edit by hand]

    2.1.2.1

    Owner and Contact
    Program: Avery Testperson

    Jordan Sample, MPH
    2.1.2.2

    National Reporting
  EXTRACT
end

# Only a known page title is page furniture in the column after the document title.
Given("an extract with an Owner name in the page-title column") do
  @contact_expected = [ SourceContactOmissionWorld::PAGE_TITLE_EXTRACT, SourceContactOmissionWorld::PAGE_TITLE_LINE ]
  write_synthetic_extract(SourceContactOmissionWorld::PAGE_TITLE_EXTRACT, <<~EXTRACT)
    [EVIDENCE EXTRACT — do not edit by hand]

    2.1.1     Diabetes: Synthetic Measure
    2.1.1.1   Owner and Contact
              [owner and contact omitted]
    National GPRA/GPRAMA Report
    Performance Measure List and Definitions   Avery Testperson
    March 2026
    2.1.1.2   National Reporting
  EXTRACT
end

# Round 5, finding 3: outside a region, a line that holds an owner or contact word is an offense.
Given("an extract with a name introduced by a line of prose") do
  @contact_expected = [ SourceContactOmissionWorld::PROSE_EXTRACT, SourceContactOmissionWorld::PROSE_LINE ]
  write_synthetic_extract(SourceContactOmissionWorld::PROSE_EXTRACT, <<~EXTRACT)
    [EVIDENCE EXTRACT — do not edit by hand]

    2.1.1     Diabetes: Synthetic Measure
    2.1.1.3   Denominators
              Contact information for this measure:
              Avery Testperson

    2.1.1.4   Numerators
  EXTRACT
end

When("the name lint runs") do
  contact_assert @contact_tmp, "tmp extract tree missing"
  @contact_offenses = ContactOmission.offenses(@contact_tmp)
end

Then("it fails naming the file and line") do
  offenses = @contact_offenses || []
  prefix = "#{@contact_expected.join(':')}: "
  contact_assert offenses.any? { |msg| msg.start_with?(prefix) },
                 "name lint must name #{prefix.strip}\n#{offenses.join("\n")}"
end
