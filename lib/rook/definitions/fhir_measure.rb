# frozen_string_literal: true

require "json"
require "yaml"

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
      CLAUSE_ID_SYSTEM = "https://rook.lakeraven.com/fhir/CodeSystem/definition-clause-id"
      NON_TOPIC_KINDS = %w[populations index].freeze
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
        entries, skipped = read_documents(documents)
        source = valid_source(documents["source.yaml"], program, release)
        if source.is_a?(String)
          reason = "no Measure generated without provenance (#{source})"
          return Projection.new(files: {}, skipped: (skipped + entries.map { |e| "#{e[:slug]}: #{reason}" }).sort)
        end

        files = {}
        entries.group_by { |e| e[:slug] }.each do |slug, group|
          if group.size > 1
            skipped << "#{slug}: slug shared by #{group.map { |e| e[:name] }.join(', ')}; none projected"
            next
          end
          files["fhir/#{slug}.json"] = project_topic(program, release, status, source, group.first, skipped)
        end
        Projection.new(files: files.compact.sort.to_h, skipped: skipped.sort)
      end

      # Every YAML document except source.yaml: [{ name:, slug:, topic: }] for the topics, and the
      # entries naming each file that is unreadable or of an unknown kind.
      def read_documents(documents)
        entries = []
        skipped = []
        documents.sort.each do |name, text|
          next if name == "source.yaml" || !name.end_with?(".yaml")

          data = parse(text)
          if !data.is_a?(Hash)
            skipped << "#{name}: is not a readable YAML mapping"
          elsif data["kind"] == "topic"
            entries << { name: name, slug: data.fetch("slug", name.delete_suffix(".yaml")), topic: data }
          elsif !NON_TOPIC_KINDS.include?(data["kind"])
            skipped << "#{name}: unknown kind #{data['kind'].inspect}"
          end
        end
        [ entries, skipped ]
      end

      # The Measure JSON of one topic, or nil after naming why it is left out in `skipped`.
      def project_topic(program, release, status, source, entry, skipped)
        slug = entry[:slug]
        topic = entry[:topic]
        problem = topic_problem(program, release, topic)
        if problem
          skipped << "#{slug}: #{problem}"
          return nil
        end
        "#{JSON.pretty_generate(measure(program, release, status, source, topic))}\n"
      rescue KeyError, TypeError, NoMethodError => e
        skipped << "#{slug}: malformed topic (#{e.class}: #{e.message})"
        nil
      end

      def topic_problem(program, release, topic)
        return "program #{topic['program'].inspect} is not #{program}" unless topic["program"] == program
        return "release #{topic['release'].inspect} is not #{release}" unless topic["release"] == release
        return "has no numerators" unless topic["numerators"].is_a?(Array) && !topic["numerators"].empty?
        return "has no denominators" unless topic["denominators"].is_a?(Array) && !topic["denominators"].empty?

        "no clause has a page" if clause_pages(topic).empty?
      end

      def parse(text)
        YAML.safe_load(text.to_s)
      rescue Psych::Exception
        nil
      end

      # The source hash, or a String saying why there is none.
      def valid_source(text, program, release)
        return "source.yaml is missing" if text.nil?

        source = parse(text)
        return "source.yaml is not a YAML mapping" unless source.is_a?(Hash)
        return "source.yaml program is not #{program}" unless source["program"] == program
        return "source.yaml release is not #{release}" unless source["release"] == release

        sha = source["pdf_sha256"]
        return "source.yaml pdf_sha256 is not 64 lowercase hex characters" unless sha.is_a?(String) && sha.match?(SHA256_PATTERN)

        %w[title url].each do |key|
          return "source.yaml has no #{key}" unless source[key].is_a?(String) && !source[key].empty?
        end
        source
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
            { "code" => { "coding" => [ { "system" => CLAUSE_ID_SYSTEM, "code" => numerator.fetch("id") } ] },
              "population" => denominators.map { |c| population(program, release, "denominator", c) } +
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

      def clause_pages(topic)
        clauses = PAGE_CLAUSES.flat_map { |key| topic.fetch(key) } +
                  [ topic.fetch("national_reporting"), topic["target"] ].compact
        clauses.filter_map { |clause| clause["page"] }
      end

      def page_text(topic)
        pages = clause_pages(topic)
        pages.min == pages.max ? "page #{pages.min}" : "pages #{pages.min}-#{pages.max}"
      end

      def population(program, release, code, clause)
        {
          "extension" => [ { "url" => CLAUSE_ID_EXTENSION, "valueString" => clause.fetch("id") } ],
          "code" => { "coding" => [ { "system" => MeasureResult::MEASURE_POPULATION_SYSTEM, "code" => code } ] },
          "description" => clause.fetch("text"),
          "criteria" => { "language" => "text/plain",
                          "reference" => "urn:rook:definitions:#{program}:#{release}:#{clause.fetch('id')}" }
        }
      end
    end
  end
end
