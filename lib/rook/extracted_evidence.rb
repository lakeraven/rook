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
  # confirm it. The extractor cannot confirm: the who and onBehalfOf of every
  # agent of each tagged Provenance that targets the resource, shares its
  # +meta.source+ or has an unresolvable target are blocked, an in-scope agent
  # with no usable who blocks confirmation outright, and a verifier's own
  # onBehalfOf must be a non-blocked Practitioner/RelatedPerson. A verifier
  # +Type/id+ shared by two resources does not confirm. Tagged Provenance is
  # extractor lineage: listed in +lineage+, never counted nor excluded.
  # Anything else fails closed. Malformed shapes never raise.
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

    # A document_extracted-tagged Provenance: the extractor's own lineage.
    Lineage = Struct.new(:resource_type, :id, :source_id)

    # +counted+: resources that count (input order). +excluded+: Excluded
    # entries. +confirmed+: Confirmed entries. +lineage+: Lineage entries for
    # tagged Provenance resources, which are neither counted nor excluded.
    # All frozen.
    Partition = Struct.new(:counted, :excluded, :confirmed, :lineage)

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

      # A feed that hands over something that is not a resource is malformed,
      # not a TypeError: the same error the feeds raise for other bad shapes.
      raise Rook::Ingest::MalformedResourceError, "document feed resource is not an object" unless resource.is_a?(Hash)
      raise Rook::Ingest::MalformedResourceError, "document feed resource meta is not an object" unless resource["meta"].nil? || resource["meta"].is_a?(Hash)

      meta = (resource["meta"] ||= {})
      tags = meta["tag"]
      tags = tags.is_a?(Hash) ? [ tags ] : Array(tags)
      tags << channel_coding unless tags.any? { |tag| channel_tag?(tag) }
      meta["tag"] = tags
      resource
    end

    def self.partition(resources)
      resources = resources.to_a
      return build([], resources, [], [], []) unless resources.any? { |r| document_extracted?(r) }

      context = Context.new(resources)
      counted = []
      excluded = []
      confirmed = []
      lineage = []
      resources.each do |resource|
        if !document_extracted?(resource)
          counted << resource
        elsif resource["resourceType"] == "Provenance"
          lineage << Lineage.new(type_of(resource), id_of(resource), source_id_of(resource)).freeze
        elsif (verifier = context.confirmation_for(resource))
          counted << resource
          confirmed << Confirmed.new(type_of(resource), id_of(resource), source_id_of(resource), CHANNEL, verifier).freeze
        else
          excluded << Excluded.new(type_of(resource), id_of(resource), source_id_of(resource), UNDETERMINED, REASON).freeze
        end
      end
      build(counted, nil, excluded, confirmed, lineage)
    end

    def self.channel_coding
      { "system" => SourceDescriptor::CHANNEL_TAG_SYSTEM, "code" => CHANNEL }
    end

    def self.channel_tag?(tag)
      tag.is_a?(Hash) && tag["system"] == SourceDescriptor::CHANNEL_TAG_SYSTEM && tag["code"] == CHANNEL
    end

    def self.build(counted, all, excluded, confirmed, lineage)
      Partition.new((all || counted).dup.freeze, excluded.freeze, confirmed.freeze, lineage.freeze).freeze
    end

    # Per-partition lookups: how often each "Type/id" occurs, the untagged
    # people on record, the untagged Provenance resources by target, and the
    # tagged (extractor lineage) Provenance resources.
    class Context
      def initialize(resources)
        hashes = resources.select { |r| r.is_a?(Hash) }
        @counts = hashes.each_with_object(Hash.new(0)) { |r, map| (key = ExtractedEvidence.send(:target_key, r)) && map[key] += 1 }
        @people = hashes.reject { |r| ExtractedEvidence.document_extracted?(r) }
          .select { |r| PEOPLE.include?(r["resourceType"]) }
          .filter_map { |r| ExtractedEvidence.send(:target_key, r) }.to_h { |key| [ key, true ] }
        provenances = hashes.select { |r| r["resourceType"] == "Provenance" }
        tagged, untagged = provenances.partition { |r| ExtractedEvidence.document_extracted?(r) }
        @extracting = tagged
        @confirming = untagged.select { |r| r["target"].is_a?(Array) }
      end

      # The verifier reference confirming +resource+, or nil (fail closed).
      def confirmation_for(resource)
        key = ExtractedEvidence.send(:target_key, resource)
        return nil if key.nil? || @counts[key] > 1

        source = resource["meta"]["source"]
        blocked = blocked_references(key, source)
        return nil if blocked.nil?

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

      # Every who and onBehalfOf reference (trailing Type/id) of every agent of
      # each in-scope tagged Provenance: one that targets +key+, shares the
      # resource's meta.source, or whose targets cannot all be resolved to
      # resources in the set. nil when an in-scope agent names no usable who
      # (the extractor cannot be ruled out).
      def blocked_references(key, source)
        blocked = []
        @extracting.each do |provenance|
          next unless in_scope?(provenance, key, source)

          agents = provenance["agent"]
          return nil unless agents.is_a?(Array)

          agents.each do |agent|
            return nil unless agent.is_a?(Hash)

            # An extractor identity that cannot be compared (identifier-only,
            # urn:uuid, contained, malformed) cannot be ruled out.
            who = ExtractedEvidence.send(:comparable_reference, agent["who"])
            return nil unless who

            blocked << who
            next if agent["onBehalfOf"].nil?

            on_behalf_of = ExtractedEvidence.send(:comparable_reference, agent["onBehalfOf"])
            return nil unless on_behalf_of

            blocked << on_behalf_of
          end
        end
        blocked
      end

      def in_scope?(provenance, key, source)
        return true if source.is_a?(String) && provenance.dig("meta", "source") == source

        targets = provenance["target"]
        return true unless targets.is_a?(Array) && !targets.empty?

        targets.any? do |target|
          reference = ExtractedEvidence.send(:lineage_reference, target)
          reference.nil? || reference == key || !@counts.key?(reference)
        end
      end

      def verifier_of(provenance, blocked)
        agents = provenance["agent"]
        return nil unless agents.is_a?(Array)

        agents = agents.select { |a| a.is_a?(Hash) }
        agents.each_with_index do |agent, index|
          next unless ExtractedEvidence.send(:agent_code?, agent, "verifier")
          next if ExtractedEvidence.send(:other_participant_code?, agent)

          reference = ExtractedEvidence.send(:who_reference, agent)
          next unless ExtractedEvidence.send(:person?, agent["who"], reference) && @people[reference] && @counts[reference] == 1
          next unless on_behalf_of_ok?(agent, blocked)

          others = other_references(agents, index)
          next if others.nil?

          return reference unless (others + blocked).include?(reference)
        end
        nil
      end

      # The who and onBehalfOf of every agent but the one at +index+, or nil
      # when any of them cannot be compared with the verifier.
      def other_references(agents, index)
        references = []
        agents.each_with_index do |other, i|
          next if i == index

          who = ExtractedEvidence.send(:comparable_reference, other["who"])
          return nil unless who

          references << who
          next if other["onBehalfOf"].nil?

          on_behalf_of = ExtractedEvidence.send(:comparable_reference, other["onBehalfOf"])
          return nil unless on_behalf_of

          references << on_behalf_of
        end
        references
      end

      # A verifier's own onBehalfOf, when present, must resolve to exactly one
      # untagged Practitioner or RelatedPerson in the set that is not the
      # extractor.
      def on_behalf_of_ok?(agent, blocked)
        return true if agent["onBehalfOf"].nil?

        reference = ExtractedEvidence.send(:comparable_reference, agent["onBehalfOf"])
        !reference.nil? && PERSON_REFERENCE.match?(reference) && @people[reference] == true &&
          @counts[reference] == 1 && !blocked.include?(reference)
      end
    end

    PEOPLE = %w[Practitioner RelatedPerson].freeze
    COMPARABLE_REFERENCE = %r{\A(?:[A-Za-z][A-Za-z0-9+.\-]*://[^?#\s]*/)?([A-Z][A-Za-z]+)/([A-Za-z0-9\-.]{1,64})(?:/_history/[A-Za-z0-9\-.]{1,64})?\z}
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

    # Trailing "Type/id" of a Reference-shaped Hash's literal reference (white
    # space stripped), or nil when it has none.
    def self.lineage_reference(ref)
      reference = ref.is_a?(Hash) ? ref["reference"] : nil
      return nil unless reference.is_a?(String) && !reference.strip.empty?

      normalize(reference.strip)
    end

    # Strict comparable form of a Reference: relative or absolute Type/id,
    # optional /_history/<v>, nothing else. Returns the trailing "Type/id", or
    # nil for an identifier-only, display-only, urn:, contained, trailing-slash
    # or query-string reference.
    def self.comparable_reference(ref)
      reference = ref.is_a?(Hash) ? ref["reference"] : nil
      return nil unless reference.is_a?(String)

      match = COMPARABLE_REFERENCE.match(reference.strip)
      match ? "#{match[1]}/#{match[2]}" : nil
    end

    # True when the agent carries a participant-type code other than verifier
    # (one agent cannot be both verifier and author or assembler).
    def self.other_participant_code?(agent)
      agent["type"]["coding"].any? do |coding|
        coding.is_a?(Hash) && coding["system"] == PARTICIPANT_TYPE_SYSTEM && coding["code"] != "verifier"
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
      :agent_code?, :lineage_reference, :comparable_reference, :other_participant_code?, :who_reference, :person?, :target_key,
      :type_of, :id_of, :source_id_of
  end
end
