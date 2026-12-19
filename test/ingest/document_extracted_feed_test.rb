# frozen_string_literal: true

require "test_helper"
require "json"
require "tmpdir"

# rook#202: feeds on the :document_extracted channel stamp a channel tag on
# every resource, beside meta.source. Feeds on the other channels add no tag
# and never remove one (fail closed). The descriptors are built inside each
# test so a missing channel fails that test, not the file.
class Rook::Ingest::DocumentExtractedFeedTest < Minitest::Test
  # Literal on purpose: the file must load before the constant exists.
  TAG_SYSTEM = "urn:lakeraven:source-channel"
  EXTRACTED_TAG = { "system" => TAG_SYSTEM, "code" => "document_extracted" }.freeze
  OTHER_TAG = { "system" => "https://tags.example.test/workflow", "code" => "reviewed-batch" }.freeze
  OTHER_CHANNELS = %i[primary_fhir supplemental report_extract].freeze

  # -- ResourceFeed -----------------------------------------------------------

  def test_resource_feed_tags_each_resource_and_stamps_meta_source
    resources = resource_feed(extracted_source, [ observation("obs-1"), observation("obs-2") ]).each_resource.to_a

    resources.each do |resource|
      assert_equal [ EXTRACTED_TAG ], resource.dig("meta", "tag")
      assert_equal "urn:lakeraven:source:site-docs", resource.dig("meta", "source")
    end
  end

  def test_resource_feed_tag_uses_the_descriptor_constant
    resource = resource_feed(extracted_source, [ observation("obs-1") ]).each_resource.first

    assert_includes resource.dig("meta", "tag"),
      { "system" => Rook::SourceDescriptor::CHANNEL_TAG_SYSTEM, "code" => "document_extracted" }
  end

  def test_resource_feed_keeps_other_tags
    input = observation("obs-1", meta: { "tag" => [ OTHER_TAG.dup ] })
    resource = resource_feed(extracted_source, [ input ]).each_resource.first

    assert_equal [ OTHER_TAG, EXTRACTED_TAG ].sort_by(&:to_a), resource.dig("meta", "tag").sort_by(&:to_a)
  end

  def test_resource_feed_does_not_duplicate_an_existing_channel_tag
    input = observation("obs-1", meta: { "tag" => [ EXTRACTED_TAG.dup, OTHER_TAG.dup ] })
    resource = resource_feed(extracted_source, [ input ]).each_resource.first

    assert_equal 1, resource.dig("meta", "tag").count(EXTRACTED_TAG)
    assert_includes resource.dig("meta", "tag"), OTHER_TAG
  end

  def test_resource_feed_tag_is_an_array
    resource = resource_feed(extracted_source, [ observation("obs-1") ]).each_resource.first

    assert_kind_of Array, resource.dig("meta", "tag")
  end

  def test_resource_feed_on_other_channels_adds_no_tag
    OTHER_CHANNELS.each do |channel|
      resource = resource_feed(source_on(channel), [ observation("obs-#{channel}") ]).each_resource.first

      assert_nil resource.dig("meta", "tag"), "#{channel} feed must not add a tag"
    end
  end

  def test_resource_feed_on_other_channels_keeps_other_tags_unchanged
    OTHER_CHANNELS.each do |channel|
      input = observation("obs-#{channel}", meta: { "tag" => [ OTHER_TAG.dup ] })
      resource = resource_feed(source_on(channel), [ input ]).each_resource.first

      assert_equal [ OTHER_TAG ], resource.dig("meta", "tag"), "#{channel} feed changed the tags"
    end
  end

  def test_resource_feed_on_other_channels_does_not_remove_an_existing_channel_tag
    # The extractor's mark survives a re-feed over another channel: fail closed.
    extracted_source # the channel must exist for the rule to mean anything
    OTHER_CHANNELS.each do |channel|
      input = observation("obs-#{channel}", meta: { "tag" => [ EXTRACTED_TAG.dup ] })
      resource = resource_feed(source_on(channel), [ input ]).each_resource.first

      assert_includes resource.dig("meta", "tag"), EXTRACTED_TAG, "#{channel} feed removed the channel tag"
      assert Rook::ExtractedEvidence.document_extracted?(resource),
        "#{channel} feed made a tagged resource read as unextracted"
    end
  end

  # -- NdjsonFeed -------------------------------------------------------------

  def test_ndjson_feed_tags_each_resource_and_stamps_meta_source
    with_ndjson([ observation("obs-1"), observation("obs-2", meta: { "tag" => [ OTHER_TAG ] }) ]) do |path|
      resources = Rook::Ingest::NdjsonFeed.new(paths: [ path ], source: extracted_source).each_resource.to_a

      resources.each do |resource|
        assert_equal 1, resource.dig("meta", "tag").count(EXTRACTED_TAG)
        assert_equal "urn:lakeraven:source:site-docs", resource.dig("meta", "source")
      end
      assert_includes resources.last.dig("meta", "tag"), OTHER_TAG
    end
  end

  def test_ndjson_feed_does_not_duplicate_an_existing_channel_tag
    with_ndjson([ observation("obs-1", meta: { "tag" => [ EXTRACTED_TAG ] }) ]) do |path|
      resource = Rook::Ingest::NdjsonFeed.new(paths: [ path ], source: extracted_source).each_resource.first

      assert_equal [ EXTRACTED_TAG ], resource.dig("meta", "tag")
    end
  end

  def test_ndjson_feed_on_other_channels_adds_no_tag_and_removes_none
    extracted_source
    OTHER_CHANNELS.each do |channel|
      with_ndjson([ observation("obs-a"), observation("obs-b", meta: { "tag" => [ EXTRACTED_TAG ] }) ]) do |path|
        plain, tagged = Rook::Ingest::NdjsonFeed.new(paths: [ path ], source: source_on(channel)).each_resource.to_a

        assert_nil plain.dig("meta", "tag"), "#{channel} NDJSON feed must not add a tag"
        assert_equal [ EXTRACTED_TAG ], tagged.dig("meta", "tag"), "#{channel} NDJSON feed changed the channel tag"
      end
    end
  end

  # -- Ingest.load --------------------------------------------------------------

  def test_ingest_load_accepts_document_extracted_feeds
    primary = resource_feed(source_on(:primary_fhir), [ observation("obs-primary") ])
    extracted = resource_feed(extracted_source, [ observation("obs-extracted") ])

    loaded = Rook::Ingest.load(primary, extracted)

    assert_equal %w[obs-primary obs-extracted], loaded.map { |r| r["id"] }
    assert_nil loaded.first.dig("meta", "tag")
    assert_equal [ EXTRACTED_TAG ], loaded.last.dig("meta", "tag")
    assert_equal "site-docs", Rook::Ingest.source_id(loaded.last)
  end

  # A feed that only duck-types the contract (+source+ and +each_resource+)
  # and stamps nothing: Ingest.load tags it from its source all the same.
  def test_ingest_load_tags_a_duck_typed_document_extracted_feed_that_does_not_stamp
    feed = duck_feed(extracted_source, [ observation("obs-1"), observation("obs-2", meta: { "tag" => [ OTHER_TAG.dup ] }) ])

    loaded = Rook::Ingest.load(feed)

    assert_equal %w[obs-1 obs-2], loaded.map { |r| r["id"] }
    loaded.each do |resource|
      assert_equal 1, Array(resource.dig("meta", "tag")).count(EXTRACTED_TAG), "#{resource['id']} was not tagged"
      assert Rook::ExtractedEvidence.document_extracted?(resource)
    end
    assert_includes loaded.last.dig("meta", "tag"), OTHER_TAG
  end

  def test_ingest_load_does_not_double_tag_a_feed_that_already_stamps
    loaded = Rook::Ingest.load(resource_feed(extracted_source, [ observation("obs-1") ]))

    assert_equal [ EXTRACTED_TAG ], loaded.first.dig("meta", "tag")
  end

  def test_ingest_load_adds_no_tag_to_duck_typed_feeds_on_other_channels
    extracted_source
    feeds = OTHER_CHANNELS.map { |channel| duck_feed(source_on(channel), [ observation("obs-#{channel}") ]) }

    loaded = Rook::Ingest.load(*feeds)

    assert_equal OTHER_CHANNELS.size, loaded.size
    loaded.each { |resource| assert_nil resource.dig("meta", "tag"), "#{resource['id']} was tagged" }
  end

  def test_requiring_rook_ingest_loads_extracted_evidence
    lib = File.expand_path("../../lib", __dir__)
    script = 'require "rook/ingest"; exit(defined?(Rook::ExtractedEvidence) ? 0 : 1)'

    assert system(RbConfig.ruby, "-I", lib, "-e", script),
      "require \"rook/ingest\" must load Rook::ExtractedEvidence"
  end

  # -- Feeds that still refuse the channel --------------------------------------

  def test_bulk_export_refuses_document_extracted
    source = extracted_source
    error = assert_raises(ArgumentError) do
      Rook::Ingest::BulkExport.new(base_url: "https://fhir.example.test/r4", group_id: "group-1",
        source: source, token_provider: -> { "synthetic-token" }, transport: Object.new)
    end
    assert_includes error.message, "primary_fhir"
  end

  def test_tabular_feed_refuses_document_extracted
    source = extracted_source
    error = assert_raises(ArgumentError) do
      Rook::Ingest::TabularFeed.new(path: "/no/such/extract.csv", mapping: nil, source: source)
    end
    assert_includes error.message, "report_extract"
  end

  private

  def extracted_source
    Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)
  end

  def source_on(channel)
    Rook::SourceDescriptor.new(id: "site-#{channel}", platform: :rpms, channel: channel)
  end

  def resource_feed(source, resources)
    Rook::Ingest::ResourceFeed.new(resources: resources, source: source)
  end

  # Satisfies the feed contract and nothing else: no meta.source, no tag.
  def duck_feed(source, resources)
    Struct.new(:source, :resources) do
      def each_resource(&block)
        return enum_for(:each_resource) unless block

        resources.each(&block)
      end
    end.new(source, resources)
  end

  def observation(id, meta: nil)
    resource = {
      "resourceType" => "Observation",
      "id" => id,
      "status" => "final",
      "code" => { "coding" => [ { "system" => "http://loinc.org", "code" => "44261-6" } ] },
      "subject" => { "reference" => "Patient/zztest-alpha" },
      "effectiveDateTime" => "2025-04-01"
    }
    resource["meta"] = meta if meta
    resource
  end

  def with_ndjson(resources)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "Observation.ndjson")
      File.write(path, resources.map { |r| JSON.generate(r) }.join("\n") + "\n")
      yield path
    end
  end
end
