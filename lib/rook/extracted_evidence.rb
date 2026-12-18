# frozen_string_literal: true

require "rook/source_descriptor"

module Rook
  # rook#202: evidence extracted from a document counts toward a measure only
  # once a person confirms it. Feeds on the +:document_extracted+ channel tag
  # every resource (see .tag); .partition then splits a resource set into
  # what counts, what is excluded as "could not determine", and what a person
  # confirmed.
  #
  # A tagged resource is confirmed by a Provenance that is not itself tagged,
  # whose +target+ names it exactly (+Type/id+) and which has a +verifier+
  # agent (provenance-participant-type) whose +who.reference+ is a relative
  # +Practitioner/<id>+ or +RelatedPerson/<id>+, whose +who.type+ (when
  # present) equals that type, and which resolves to an untagged such
  # resource in the same set. The verifier must differ from every other agent
  # of that Provenance and of any tagged Provenance for the same resource
  # (references compared as trailing +Type/id+, base URL and +/_history/v+
  # stripped). A tagged resource whose +Type/id+ another resource shares is
  # excluded, and a Provenance with the resource's own +meta.source+ does not
  # confirm it. Anything else fails closed. Malformed shapes never raise.
  #
  # With no tagged resource, +counted+ holds the same objects in the same
  # order, so existing results do not move. Entries carry no demographics.
  module ExtractedEvidence
    CHANNEL = "document_extracted"
    PARTICIPANT_TYPE_SYSTEM = "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
    UNDETERMINED = "could not determine"
    REASON = "extracted from a document and not confirmed by a distinct person"
    PERSON_REFERENCE = %r{\A(Practitioner|RelatedPerson)/([A-Za-z0-9\-.]{1,64})\z}

    Excluded = Struct.new(:resource_type, :id, :source_id, :status, :reason)
    Confirmed = Struct.new(:resource_type, :id, :source_id, :channel, :verifier)

    # +counted+: resources that count (input order). +excluded+: Excluded
    # entries. +confirmed+: Confirmed entries. All frozen.
    Partition = Struct.new(:counted, :excluded, :confirmed)

    # True when +resource+ carries the document_extracted channel tag.
    def self.document_extracted?(resource)
      return false unless resource.is_a?(Hash)

      meta = resource["meta"]
      return false unless meta.is_a?(Hash)

      tags = meta["tag"]
      tags = [ tags ] if tags.is_a?(Hash)
      tags.is_a?(Array) && tags.any? { |tag| channel_tag?(tag) }
    end

    # Stamps the channel tag on +resource+ when +source+ is a
    # document_extracted source: other channels touch no tag. Returns +resource+.
    def self.tag(resource, source)
      return resource unless source.respond_to?(:document_extracted?) && source.document_extracted?

      meta = (resource["meta"] ||= {})
      tags = meta["tag"]
      tags = tags.is_a?(Hash) ? [ tags ] : Array(tags)
      tags << channel_coding unless tags.any? { |tag| channel_tag?(tag) }
      meta["tag"] = tags
      resource
    end

    def self.partition(resources)
      resources = resources.to_a
      return build([], resources, [], []) unless resources.any? { |r| document_extracted?(r) }

      context = Context.new(resources)
      counted = []
      excluded = []
      confirmed = []
      resources.each do |resource|
        if !document_extracted?(resource)
          counted << resource
        elsif (verifier = context.confirmation_for(resource))
          counted << resource
          confirmed << Confirmed.new(type_of(resource), id_of(resource), source_id_of(resource), CHANNEL, verifier).freeze
        else
          excluded << Excluded.new(type_of(resource), id_of(resource), source_id_of(resource), UNDETERMINED, REASON).freeze
        end
      end
      build(counted, nil, excluded, confirmed)
    end

    def self.channel_coding
      { "system" => SourceDescriptor::CHANNEL_TAG_SYSTEM, "code" => CHANNEL }
    end

    def self.channel_tag?(tag)
      tag.is_a?(Hash) && tag["system"] == SourceDescriptor::CHANNEL_TAG_SYSTEM && tag["code"] == CHANNEL
    end

    def self.build(counted, all, excluded, confirmed)
      Partition.new((all || counted).dup.freeze, excluded.freeze, confirmed.freeze).freeze
    end

    # Per-partition lookups: the people on record, the untagged and tagged
    # Provenance resources by target, and how often each "Type/id" occurs.
    class Context
      def initialize(resources)
        hashes = resources.select { |r| r.is_a?(Hash) }
        @counts = hashes.each_with_object(Hash.new(0)) { |r, map| (key = ExtractedEvidence.send(:target_key, r)) && map[key] += 1 }
        @people = hashes.reject { |r| ExtractedEvidence.document_extracted?(r) }
          .select { |r| PEOPLE.include?(r["resourceType"]) }
          .filter_map { |r| ExtractedEvidence.send(:target_key, r) }.to_h { |key| [ key, true ] }
        provenances = hashes.select { |r| r["resourceType"] == "Provenance" && r["target"].is_a?(Array) }
        @confirming, @extracting = provenances.partition { |r| !ExtractedEvidence.document_extracted?(r) }
      end

      # The verifier reference confirming +resource+, or nil (fail closed).
      def confirmation_for(resource)
        key = ExtractedEvidence.send(:target_key, resource)
        return nil if key.nil? || @counts[key] > 1

        blocked = blocked_references(key)
        source = resource["meta"]["source"]
        @confirming.each do |provenance|
          next if source.is_a?(String) && provenance.dig("meta", "source") == source
          next unless targets?(provenance, key)

          verifier = verifier_of(provenance, blocked)
          return verifier if verifier
        end
        nil
      end

      private

      def targets?(provenance, key)
        provenance["target"].any? { |t| t.is_a?(Hash) && t["reference"] == key }
      end

      # Normalized agents of every tagged Provenance for the same resource.
      def blocked_references(key)
        @extracting.select { |p| p["target"].any? { |t| t.is_a?(Hash) && ExtractedEvidence.send(:normalize, t["reference"]) == key } }
          .flat_map { |p| Array(p["agent"]) }
          .filter_map { |a| a.is_a?(Hash) ? ExtractedEvidence.send(:normalize, ExtractedEvidence.send(:who_reference, a)) : nil }
      end

      def verifier_of(provenance, blocked)
        agents = provenance["agent"]
        return nil unless agents.is_a?(Array)

        agents = agents.select { |a| a.is_a?(Hash) }
        agents.each_with_index do |agent, index|
          next unless ExtractedEvidence.send(:agent_code?, agent, "verifier")

          reference = ExtractedEvidence.send(:who_reference, agent)
          next unless ExtractedEvidence.send(:person?, agent["who"], reference) && @people[reference]

          others = agents.each_with_index.filter_map do |other, i|
            ExtractedEvidence.send(:normalize, ExtractedEvidence.send(:who_reference, other)) unless i == index
          end
          return reference unless (others + blocked).include?(reference)
        end
        nil
      end
    end

    PEOPLE = %w[Practitioner RelatedPerson].freeze
    NORMAL_REFERENCE = %r{(?:\A|/)([A-Za-z]+/[A-Za-z0-9\-.]{1,64})(?:/_history/[^/]+)?\z}

    # Trailing "Type/id" of a reference (base URL and /_history/<v> stripped).
    def self.normalize(reference)
      return nil unless reference.is_a?(String)

      match = NORMAL_REFERENCE.match(reference)
      match ? match[1] : reference
    end

    def self.agent_code?(agent, code)
      type = agent["type"]
      return false unless type.is_a?(Hash) && type["coding"].is_a?(Array)

      type["coding"].any? do |coding|
        coding.is_a?(Hash) && coding["system"] == PARTICIPANT_TYPE_SYSTEM && coding["code"] == code
      end
    end

    def self.who_reference(agent)
      who = agent["who"]
      reference = who.is_a?(Hash) ? who["reference"] : nil
      reference.is_a?(String) ? reference : nil
    end

    def self.person?(who, reference)
      match = reference && PERSON_REFERENCE.match(reference)
      return false unless match

      !who.key?("type") || who["type"].nil? || who["type"] == match[1]
    end

    def self.target_key(resource)
      type = type_of(resource)
      id = id_of(resource)
      type.is_a?(String) && id.is_a?(String) && !id.empty? ? "#{type}/#{id}" : nil
    end

    def self.type_of(resource) = resource["resourceType"]
    def self.id_of(resource) = resource["id"]

    def self.source_id_of(resource)
      source = resource["meta"]["source"]
      source.is_a?(String) ? SourceDescriptor.id_from_uri(source) : nil
    end

    private_class_method :channel_coding, :channel_tag?, :build, :normalize,
      :agent_code?, :who_reference, :person?, :target_key,
      :type_of, :id_of, :source_id_of
  end
end
