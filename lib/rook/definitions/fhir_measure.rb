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
      CANONICAL_BASE = "https://rook.lakeraven.com/fhir/Measure"
      MEASURE_POPULATION_SYSTEM = "http://terminology.hl7.org/CodeSystem/measure-population"
      STATUSES = %w[active retired draft].freeze
      SLUG_PATTERN = /\A[a-z0-9]+(-[a-z0-9]+)*\z/
      CLAUSE_ID_EXTENSION = "https://rook.lakeraven.com/fhir/StructureDefinition/definition-clause-id"
      SCORING_SYSTEM = "http://terminology.hl7.org/CodeSystem/measure-scoring"
      CLAUSE_ID_SYSTEM = "https://rook.lakeraven.com/fhir/CodeSystem/definition-clause-id"
      NON_TOPIC_KINDS = %w[populations index].freeze
      SHA256_PATTERN = /\A[0-9a-f]{64}\z/
      CONTROL_CHARACTER = /[\u0000-\u001F\u007F]/
      SOURCE_URL_PATTERN = %r{\Ahttps?://\S+\z}
      PAGE_CLAUSES = %w[denominators numerators definitions patient_lists notes].freeze

      # files: { "fhir/<slug>.json" => String } sorted by key; skipped: ["<slug>: <why>", ...].
      Projection = Struct.new(:files, :skipped, keyword_init: true)

      module_function

      def canonical(program, slug) = "#{CANONICAL_BASE}/#{program}-#{slug}"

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
        raise ArgumentError, "status must be one of #{STATUSES.join(', ')}, got #{status.inspect}" unless STATUSES.include?(status)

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
          json = project_topic(program, release, status, source, group.first, skipped)
          files["fhir/#{slug}.json"] = json if json
        end
        Projection.new(files: files.sort.to_h, skipped: skipped.sort)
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
            entries << { name: name, slug: slug_text(data, name), topic: data }
          elsif !NON_TOPIC_KINDS.include?(data["kind"])
            skipped << "#{name}: unknown kind #{data['kind'].inspect}"
          end
        end
        [ entries, skipped ]
      end

      def slug_text(data, name)
        slug = data.fetch("slug", name.delete_suffix(".yaml"))
        slug.is_a?(String) ? slug : name.delete_suffix(".yaml")
      end

      # The Measure JSON of one topic, or nil after naming why it is left out in `skipped`.
      def project_topic(program, release, status, source, entry, skipped)
        slug = entry[:slug]
        topic = entry[:topic]
        problem = topic_problem(program, release, topic, source)
        if problem.nil? && entry[:name] != "#{slug}.yaml"
          problem = "slug differs from its file name #{entry[:name]}"
        end
        if problem
          skipped << "#{slug}: #{problem}"
          return nil
        end
        "#{JSON.pretty_generate(measure(program, release, status, source, topic))}\n"
      rescue KeyError, TypeError, NoMethodError => e
        skipped << "#{slug}: malformed topic (#{e.class}: #{e.message})"
        nil
      end

      def topic_problem(program, release, topic, source)
        return "program #{topic['program'].inspect} is not #{program}" unless topic["program"] == program
        return "release #{topic['release'].inspect} is not #{release}" unless topic["release"] == release
        return "has no numerators" unless topic["numerators"].is_a?(Array) && !topic["numerators"].empty?
        return "has no denominators" unless topic["denominators"].is_a?(Array) && !topic["denominators"].empty?

        clause_problem(topic, source["page_count"]) || text_problem(topic)
      end

      def list(topic, key) = topic[key].is_a?(Array) ? topic[key] : nil

      # Every clause the Measure reads: the page lists, national_reporting and a non-null target.
      def all_clauses(topic)
        clauses = PAGE_CLAUSES.flat_map { |key| list(topic, key) || [] }
        clauses << topic["national_reporting"] unless topic["national_reporting"].nil?
        clauses << topic["target"] unless topic["target"].nil?
        clauses
      end

      def clause_problem(topic, page_count)
        clauses = all_clauses(topic)
        return "a clause is not a mapping" unless clauses.all?(Hash) && PAGE_CLAUSES.all? { |key| list(topic, key) }
        return "no clause has a page" if clauses.none? { |clause| clause.key?("page") }

        unpaged = clauses.reject { |clause| clause["page"].is_a?(Integer) && clause["page"] >= 1 }
        return "clause #{unpaged.first['id'].inspect} has no page or a page that is not an Integer >= 1" unless unpaged.empty?

        past = clauses.find { |clause| clause["page"] > page_count }
        return "clause #{past['id'].inspect} cites page #{past['page']}, past the PDF's #{page_count} pages" if past

        population_problem(topic) || duplicate_id_problem(clauses)
      end

      def population_problem(topic)
        slug = topic["slug"]
        { "denominators" => "denominator", "numerators" => "numerator" }.each do |key, kind|
          pattern = /\A#{Regexp.escape(slug.to_s)}##{kind}-[1-9][0-9]*\z/
          topic[key].each do |clause|
            id = clause["id"]
            return "#{key} clause id #{id.inspect} is not #{slug}##{kind}-N" unless id.is_a?(String) && id.match?(pattern)
            return "#{key} clause #{id} has no usable text" unless clean_string?(clause["text"])
          end
        end
        nil
      end

      def duplicate_id_problem(clauses)
        ids = clauses.map { |clause| clause["id"] }
        duplicate = ids.find { |id| ids.count(id) > 1 }
        "clauses share the id #{duplicate.inspect}" if duplicate
      end

      def text_problem(topic)
        %w[title section].each do |key|
          return "#{key} is not a non-blank String without control characters" unless clean_string?(topic[key])
        end
        slug = topic["slug"]
        "slug #{slug.inspect} does not match #{SLUG_PATTERN.source}" unless slug.is_a?(String) && slug.match?(SLUG_PATTERN)
      end

      def clean_string?(value)
        value.is_a?(String) && !value.strip.empty? && !value.match?(CONTROL_CHARACTER)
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

        return "source.yaml has no title" unless source["title"].is_a?(String) && !source["title"].empty?

        url = source["url"]
        return "source.yaml url is not an http(s) URL without whitespace" unless url.is_a?(String) && url.match?(SOURCE_URL_PATTERN)

        page_count = source["page_count"]
        return "source.yaml page_count is not an Integer >= 1" unless page_count.is_a?(Integer) && page_count >= 1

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
        all_clauses(topic).filter_map { |clause| clause["page"] }
      end

      def page_text(topic)
        pages = clause_pages(topic)
        pages.min == pages.max ? "page #{pages.min}" : "pages #{pages.min}-#{pages.max}"
      end

      def population(program, release, code, clause)
        {
          "extension" => [ { "url" => CLAUSE_ID_EXTENSION, "valueString" => clause.fetch("id") } ],
          "code" => { "coding" => [ { "system" => MEASURE_POPULATION_SYSTEM, "code" => code } ] },
          "description" => clause.fetch("text"),
          "criteria" => { "language" => "text/plain",
                          "reference" => "urn:rook:definitions:#{program}:#{release}:#{clause.fetch('id')}" }
        }
      end
    end
  end
end
