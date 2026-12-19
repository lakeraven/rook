# frozen_string_literal: true

require "test_helper"

# rook#202: a fourth channel for evidence extracted from a document. It is
# distinguishable from the three existing channels, which stay as they were.
class Rook::SourceDescriptorDocumentExtractedTest < Minitest::Test
  def test_channels_add_document_extracted_after_the_existing_three
    assert_equal %i[primary_fhir supplemental report_extract document_extracted],
      Rook::SourceDescriptor::CHANNELS
  end

  def test_document_extracted_channel_is_accepted
    source = Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)

    assert_equal :document_extracted, source.channel
  end

  def test_document_extracted_channel_accepts_a_string
    source = Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: "document_extracted")

    assert_equal :document_extracted, source.channel
  end

  def test_document_extracted_predicate_is_true_only_for_that_channel
    source = Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)

    assert_predicate source, :document_extracted?
    refute_predicate source, :primary?
    refute_predicate source, :supplemental?
    refute_predicate source, :report_extract?
  end

  def test_document_extracted_predicate_is_false_for_the_other_channels
    %i[primary_fhir supplemental report_extract].each do |channel|
      source = Rook::SourceDescriptor.new(id: "site-#{channel}", platform: :rpms, channel: channel)

      refute source.document_extracted?, "#{channel} must not read as document_extracted"
    end
  end

  def test_channel_tag_system
    assert_equal "urn:lakeraven:source-channel", Rook::SourceDescriptor::CHANNEL_TAG_SYSTEM
  end

  def test_document_extracted_source_uri_uses_the_usual_scheme
    source = Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)

    assert_equal "urn:lakeraven:source:site-docs", source.uri
  end

  def test_document_extracted_differs_from_primary_with_the_same_id
    extracted = Rook::SourceDescriptor.new(id: "site", platform: :rpms, channel: :document_extracted)
    primary = Rook::SourceDescriptor.new(id: "site", platform: :rpms, channel: :primary_fhir)

    refute_equal primary, extracted
  end
end
