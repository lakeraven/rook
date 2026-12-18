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
  # present) equals that type, and which differs from every +assembler+
  # agent's +who.reference+. Anything else fails closed: the resource is
  # excluded. Malformed shapes never raise.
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

      confirmations = confirmations_by_target(resources)
      counted = []
      excluded = []
      confirmed = []
      resources.each do |resource|
        if !document_extracted?(resource)
          counted << resource
        elsif (verifier = confirmations[target_key(resource)])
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

    # "Type/id" => verifier reference, first valid confirmation winning.
    def self.confirmations_by_target(resources)
      resources.each_with_object({}) do |resource, map|
        next unless resource.is_a?(Hash) && resource["resourceType"] == "Provenance"
        next if document_extracted?(resource)
        next unless resource["target"].is_a?(Array) && resource["agent"].is_a?(Array)

        verifier = confirming_verifier(resource["agent"])
        next unless verifier

        resource["target"].each do |target|
          reference = target.is_a?(Hash) ? target["reference"] : nil
          map[reference] ||= verifier if reference.is_a?(String)
        end
      end
    end

    def self.confirming_verifier(agents)
      agents = agents.select { |agent| agent.is_a?(Hash) }
      assemblers = agents.select { |agent| agent_code?(agent, "assembler") }.map { |agent| who_reference(agent) }
      agents.each do |agent|
        next unless agent_code?(agent, "verifier")

        reference = who_reference(agent)
        return reference if person?(agent["who"], reference) && !assemblers.include?(reference)
      end
      nil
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

    private_class_method :channel_coding, :channel_tag?, :build, :confirmations_by_target,
      :confirming_verifier, :agent_code?, :who_reference, :person?, :target_key,
      :type_of, :id_of, :source_id_of
  end
end
