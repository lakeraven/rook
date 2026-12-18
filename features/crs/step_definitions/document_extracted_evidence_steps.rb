# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../../../lib", __dir__)

require "rook"
require "rook/crs/national_gpra_report"
require_relative "../support/document_extracted_fixture"

# rook#202 steps. Resources enter through the ingest seam: one primary FHIR
# feed and, when a scenario has one, one document-extracted feed.
module DocumentExtractedWorld
  FIXTURE = DocumentExtractedFixture
  DEPRESSION = "Depression Screening 18+"

  def dx_assert(condition, message)
    raise "document-extracted assertion failed: #{message}" unless condition
  end

  def dx_primary_source
    Rook::SourceDescriptor.new(id: "site-fhir", platform: :rpms, channel: :primary_fhir)
  end

  def dx_docs_source
    Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)
  end

  def dx_report(primary, extracted)
    feeds = [ Rook::Ingest::ResourceFeed.new(resources: primary, source: dx_primary_source) ]
    feeds << Rook::Ingest::ResourceFeed.new(resources: extracted, source: dx_docs_source) unless extracted.empty?
    Rook::Crs::NationalGpraReport.new(resources: Rook::Ingest.load(*feeds), period: FIXTURE::PERIOD)
  end

  def dx_report_api(method)
    dx_assert(@dx_report.respond_to?(method), "NationalGpraReport##{method} is not defined")
    @dx_report.public_send(method)
  end

  def dx_patient_named!(name)
    dx_assert(name == @dx_patient_name, "unknown patient #{name.inspect}")
  end

  def dx_verifier_reference
    "Practitioner/#{@dx_practitioner.fetch('id')}"
  end

  def dx_add_provenance(verifier:, assembler: { "reference" => FIXTURE::EXTRACTOR }, author: nil)
    @dx_primary << FIXTURE.provenance(target: "Observation/#{FIXTURE::SCREENING_ID}",
      verifier: verifier, assembler: assembler, author: author)
  end

  # A shape value: :practitioner names the Background Practitioner; a Hash is
  # used as given; nil leaves the agent at its default.
  def dx_who(shape, default)
    return default if shape.nil?

    shape == :practitioner ? { "reference" => dx_verifier_reference } : shape
  end

  def dx_clone(resources)
    Marshal.load(Marshal.dump(resources))
  end
end

World(DocumentExtractedWorld)

Given("a synthetic patient {string} who meets the Depression Screening 18+ denominator") do |name|
  @dx_patient_name = name
  @dx_patient_id = "P-EXT-1"
  @dx_primary = DocumentExtractedFixture.patient(@dx_patient_id, name)
  @dx_extracted = []
  control = dx_report(dx_clone(@dx_primary), [])
  dx_assert(control.in_denominator?(@dx_patient_id, DocumentExtractedWorld::DEPRESSION),
    "fixture bug: the patient does not meet the #{DocumentExtractedWorld::DEPRESSION} denominator")
  dx_assert(!control.in_numerator?(@dx_patient_id, DocumentExtractedWorld::DEPRESSION),
    "fixture bug: the patient is in the numerator with no screening")
end

# The verifier's own Practitioner resource rides on the primary feed: a
# confirmation counts only when its verifier is on record and not extracted.
Given("a Practitioner named {string} who verifies extracted evidence") do |name|
  @dx_practitioner = DocumentExtractedFixture.practitioner("example-clinician", name)
  @dx_primary << @dx_practitioner
end

Given("a depression screening extracted from a document for {string}") do |name|
  dx_patient_named!(name)
  @dx_extracted << DocumentExtractedFixture.screening(@dx_patient_id)
end

Given("a depression screening from the primary FHIR feed for {string}") do |name|
  dx_patient_named!(name)
  @dx_primary << DocumentExtractedFixture.screening(@dx_patient_id)
end

Given("{string} confirmed the extracted screening as its verifier") do |name|
  dx_assert(@dx_practitioner && @dx_practitioner.dig("name", 0, "text") == name, "unknown verifier #{name.inspect}")
  dx_add_provenance(verifier: { "reference" => dx_verifier_reference })
end

Given("the extracted screening has a Provenance whose verifier is {string}") do |label|
  shape = DocumentExtractedFixture::NON_CONFIRMING_VERIFIERS.fetch(label) { raise "unknown verifier shape #{label.inspect}" }
  dx_add_provenance(verifier: dx_who(shape[:verifier], nil),
    assembler: dx_who(shape[:assembler], { "reference" => DocumentExtractedFixture::EXTRACTOR }),
    author: dx_who(shape[:author], nil))
end

When("Rook runs the CRS National GPRA report over the feeds") do
  @dx_report = dx_report(@dx_primary, @dx_extracted)
end

Then("{string} is in the Depression Screening 18+ numerator") do |name|
  dx_patient_named!(name)
  dx_assert(@dx_report.in_numerator?(@dx_patient_id, DocumentExtractedWorld::DEPRESSION),
    "#{name} is not in the #{DocumentExtractedWorld::DEPRESSION} numerator")
end

Then("{string} is not in the Depression Screening 18+ numerator") do |name|
  dx_patient_named!(name)
  dx_assert(@dx_report.in_denominator?(@dx_patient_id, DocumentExtractedWorld::DEPRESSION),
    "#{name} left the #{DocumentExtractedWorld::DEPRESSION} denominator")
  dx_assert(!@dx_report.in_numerator?(@dx_patient_id, DocumentExtractedWorld::DEPRESSION),
    "an unconfirmed extracted screening put #{name} in the #{DocumentExtractedWorld::DEPRESSION} numerator")
end

Then("the evidence for the screening names channel {string} and verifier {string}") do |channel, verifier|
  confirmed = dx_report_api(:confirmed_extracted)
  entry = confirmed.find { |e| e.id == DocumentExtractedFixture::SCREENING_ID }
  dx_assert(entry, "the screening is not in confirmed_extracted: #{confirmed.inspect}")
  dx_assert(entry.channel == channel, "channel is #{entry.channel.inspect}, expected #{channel.inspect}")
  dx_assert(entry.source_id == "site-docs", "source_id is #{entry.source_id.inspect}")
  dx_assert(@dx_practitioner.dig("name", 0, "text") == verifier, "fixture bug: verifier #{verifier.inspect}")
  dx_assert(entry.verifier == dx_verifier_reference,
    "verifier is #{entry.verifier.inspect}, expected #{dx_verifier_reference.inspect}")
  dx_assert(dx_report_api(:excluded_unconfirmed).empty?, "a confirmed screening is still listed as excluded")
end

Then("the report lists the extracted screening as {string}, not as absent") do |status|
  excluded = dx_report_api(:excluded_unconfirmed)
  entry = excluded.find { |e| e.id == DocumentExtractedFixture::SCREENING_ID }
  dx_assert(entry, "the screening is not listed in excluded_unconfirmed: #{excluded.inspect}")
  dx_assert(entry.status == status, "status is #{entry.status.inspect}, expected #{status.inspect}")
  dx_assert(entry.resource_type == "Observation", "resource_type is #{entry.resource_type.inspect}")
  dx_assert(entry.source_id == "site-docs", "source_id is #{entry.source_id.inspect}")
  dx_assert(!entry.inspect.include?(@dx_patient_name), "the excluded entry names the patient")
  dx_assert(dx_report_api(:confirmed_extracted).empty?, "an unconfirmed screening is listed as confirmed")
  dx_assert(dx_report_api(:complete?) == false, "a run with undetermined evidence must be incomplete")
  reasons = dx_report_api(:incomplete_reasons).select { |r| r.include?(status) }
  dx_assert(reasons.size == 1, "expected one #{status.inspect} reason, got #{@dx_report.incomplete_reasons.inspect}")
  dx_assert(reasons.first.match?(/(?<![\d.])1(?!\.?\d)/), "reason does not state the count 1: #{reasons.first.inspect}")
  dx_assert(!reasons.first.include?(@dx_patient_name), "the reason names the patient")
end

Then("the report counts exactly as the same population with no extracted feed") do
  baseline = Rook::Crs::NationalGpraReport.new(resources: dx_clone(@dx_primary).map { |r| r.except("meta") },
    period: DocumentExtractedFixture::PERIOD)
  dx_assert(baseline.memberships == @dx_report.memberships, "memberships moved")
  counts = ->(report) { report.results.map { |r| [ report.parity_label(r), r.denominator, r.numerator ] } }
  dx_assert(counts.call(baseline) == counts.call(@dx_report), "result counts moved")
  dx_assert(dx_report_api(:excluded_unconfirmed).empty?, "a primary run lists excluded evidence")
  dx_assert(dx_report_api(:confirmed_extracted).empty?, "a primary run lists extracted evidence")
  dx_assert(@dx_report.complete?, "a primary run is incomplete: #{@dx_report.incomplete_reasons.inspect}")
end
