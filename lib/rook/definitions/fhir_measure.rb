# frozen_string_literal: true

require "json"
require "yaml"
require "rook/measure_result"

module Rook
  module Definitions
    # Projects the definitions YAML of one program release into FHIR R4 Measure resources
    # (rook#236, ADR 0004): one per topic, so a MeasureReport's `measure` names something
    # real, versioned and traceable to the pinned PDF.
    #
    # Reads YAML text only: never the rendering, the PDF, or any text outside the YAML. The
    # Measures carry no CQL: each population's criteria is plain text that references its
    # clause, and no `expression` is ever written (no CQL Library exists). Without a valid
    # source.yaml (the provenance of the PDF) no Measure is produced at all.
    module FhirMeasure
      CLAUSE_ID_EXTENSION = "https://rook.lakeraven.com/fhir/StructureDefinition/definition-clause-id"
      SCORING_SYSTEM = "http://terminology.hl7.org/CodeSystem/measure-scoring"
      POPULATION_SYSTEM = MeasureResult::MEASURE_POPULATION_SYSTEM
      SHA256_PATTERN = /\A[0-9a-f]{64}\z/
      PAGE_CLAUSES = %w[denominators numerators definitions patient_lists notes].freeze

      # files: { "fhir/<slug>.json" => String } sorted by key; skipped: ["<slug>: <why>", ...].
      Projection = Struct.new(:files, :skipped, keyword_init: true)

      module_function

      def canonical(program, slug) = "#{MeasureResult::MEASURE_CANONICAL_BASE}/#{program}-#{slug}"

      # "active" for the newest pinned release, "retired" for an older one, "draft" otherwise.
      def status_for(release, committed_releases)
        newest = committed_releases.map { |r| Gem::Version.new(r) }.max
        return "draft" if newest.nil?

        version = Gem::Version.new(release)
        if version == newest then "active"
        elsif version < newest then "retired"
        else "draft"
        end
      end

      def project(program:, release:, status:, documents:)
        topics = topic_documents(documents)
        source = valid_source(documents["source.yaml"])
        return Projection.new(files: {}, skipped: unprovenanced(topics)) if source.is_a?(String)

        files = topics.to_h do |slug, topic|
          [ "fhir/#{slug}.json", "#{JSON.pretty_generate(measure(program, release, status, source, topic))}\n" ]
        end
        Projection.new(files: files.sort.to_h, skipped: [])
      end

      # { slug => topic hash } for every topic document, in file-name order.
      def topic_documents(documents)
        documents.sort.filter_map do |name, text|
          next if name == "source.yaml" || !name.end_with?(".yaml")

          data = parse(text)
          next unless data.is_a?(Hash) && data["kind"] == "topic"

          [ data.fetch("slug", name.delete_suffix(".yaml")), data ]
        end.to_h
      end

      def parse(text)
        YAML.safe_load(text.to_s)
      rescue Psych::Exception
        nil
      end

      # The source hash, or a String saying why there is none.
      def valid_source(text)
        return "source.yaml is missing" if text.nil?

        source = parse(text)
        return "source.yaml is not a YAML mapping" unless source.is_a?(Hash)

        sha = source["pdf_sha256"]
        return "source.yaml pdf_sha256 is not 64 lowercase hex characters" unless sha.is_a?(String) && sha.match?(SHA256_PATTERN)

        %w[title url].each do |key|
          return "source.yaml has no #{key}" unless source[key].is_a?(String) && !source[key].empty?
        end
        source
      end

      def unprovenanced(topics)
        reason = "no Measure generated without provenance"
        topics.keys.map { |slug| "#{slug}: #{reason}" }
      end

      def measure(program, release, status, source, topic)
        slug = topic.fetch("slug")
        denominators = topic.fetch("denominators")
        {
          "resourceType" => "Measure",
          "url" => canonical(program, slug),
          "version" => release,
          "title" => topic.fetch("title"),
          "status" => status,
          "scoring" => { "coding" => [ { "system" => SCORING_SYSTEM, "code" => "proportion" } ] },
          "relatedArtifact" => [ related_artifact(program, release, source, topic) ],
          "group" => topic.fetch("numerators").map do |numerator|
            { "population" => denominators.map { |c| population(program, release, "denominator", c) } +
                              [ population(program, release, "numerator", numerator) ] }
          end
        }
      end

      def related_artifact(program, release, source, topic)
        section = topic.fetch("section")
        {
          "type" => "citation",
          "label" => "#{program} #{release} §#{section}",
          "display" => source.fetch("title"),
          "citation" => "#{source.fetch('title')}, section #{section}, #{page_text(topic)}. " \
                        "PDF sha256 #{source.fetch('pdf_sha256')}",
          "url" => source.fetch("url")
        }
      end

      def page_text(topic)
        clauses = PAGE_CLAUSES.flat_map { |key| topic.fetch(key) } +
                  [ topic.fetch("national_reporting"), topic["target"] ].compact
        pages = clauses.map { |clause| clause.fetch("page") }
        pages.min == pages.max ? "page #{pages.min}" : "pages #{pages.min}-#{pages.max}"
      end

      def population(program, release, code, clause)
        {
          "extension" => [ { "url" => CLAUSE_ID_EXTENSION, "valueString" => clause.fetch("id") } ],
          "code" => { "coding" => [ { "system" => POPULATION_SYSTEM, "code" => code } ] },
          "description" => clause.fetch("text"),
          "criteria" => { "language" => "text/plain",
                          "reference" => "urn:rook:definitions:#{program}:#{release}:#{clause.fetch('id')}" }
        }
      end
    end
  end
end
