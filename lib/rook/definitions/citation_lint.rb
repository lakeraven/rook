# frozen_string_literal: true

require "json"

module Rook
  module Definitions
    # Checks the clause ids measure classes declare (MeasureDefinition.implements)
    # against the definitions as data (rook#235, ADR 0004). Program-neutral: it
    # reads <root>/<program>/<release>.json and knows no program's clause names.
    #
    # One finding per (class, clause) problem. A declaration is checked, in order,
    # for: a missing or unreadable declared release (fail closed), a declared
    # release newer than the pinned one, a clause absent from the declared
    # release, and, when the declared release is older than the pinned one, a
    # clause absent from or changed in the pinned release (text, marker, codes
    # or taxonomies; section and page changes never matter).
    class CitationLint
      Finding = Data.define(:measure_class, :clause_id, :message) do
        def to_s = message
      end

      CLAUSE_LISTS = %w[denominators numerators definitions patient_lists notes].freeze
      SINGLE_CLAUSES = %w[national_reporting target].freeze

      def initialize(program:, root: Extract::DEFINITIONS_ROOT, pinned: nil)
        @program = program
        @root = root
        @pinned = pinned
      end

      def call(classes)
        @releases = {}
        pinned = @pinned || default_pinned
        classes.flat_map { |klass| findings_for(klass, pinned) }
      end

      private

      def default_pinned
        releases = Extract.committed.select { |program, _| program == @program }.map(&:last)
        raise ExtractionError, "no committed release of #{@program}" if releases.empty?

        releases.max_by { |release| Gem::Version.new(release) }
      end

      def findings_for(klass, pinned)
        citations = klass.citations
        return [ finding(klass, nil, "#{klass.name} has no clause declarations") ] if citations.empty?

        citations.filter_map { |citation| check(klass, citation, pinned) }
      end

      def check(klass, citation, pinned)
        id = citation.clause_id
        declared = citation.release
        who = "#{klass.name} #{id}"
        clauses = release_clauses(declared)
        return finding(klass, id, "#{who}: release #{declared} is missing or unreadable") unless clauses

        if Gem::Version.new(declared) > Gem::Version.new(pinned)
          return finding(klass, id, "#{who}: declared release #{declared} is newer than pinned release #{pinned}")
        end

        old = clauses[id]
        return finding(klass, id, "#{who} does not exist in release #{declared}") unless old
        return nil unless Gem::Version.new(declared) < Gem::Version.new(pinned)

        pinned_clauses = release_clauses(pinned)
        return finding(klass, id, "#{who}: pinned release #{pinned} is missing or unreadable") unless pinned_clauses

        current = pinned_clauses[id]
        return finding(klass, id, "#{who} does not exist in pinned release #{pinned}") unless current

        changes = changes(old, current)
        return nil if changes.empty?

        finding(klass, id, "#{who} changed between release #{declared} and pinned release #{pinned}: #{changes.join('; ')}")
      end

      def changes(old, current)
        found = []
        %w[text marker].each do |field|
          next if old[field] == current[field]

          found << "#{field} was #{old[field].inspect}, now #{current[field].inspect}"
        end
        code_change = list_change("codes", old["codes"], current["codes"]) { |code| render_code(code) }
        found << code_change if code_change
        taxonomy_change = list_change("taxonomies", old["taxonomies"], current["taxonomies"], &:to_s)
        found << taxonomy_change if taxonomy_change
        found
      end

      def list_change(field, old, current, &render)
        old = Array(old)
        current = Array(current)
        return nil if old == current

        added = (current - old).map(&render)
        removed = (old - current).map(&render)
        return nil if added.empty? && removed.empty?

        "#{field} added #{added.join(', ')}; removed #{removed.join(', ')}"
      end

      def render_code(code)
        base = "#{code['label']} #{code['code']}"
        code["through"] ? "#{base} through #{code['through']}" : base
      end

      def finding(klass, clause_id, message) = Finding.new(measure_class: klass, clause_id: clause_id, message: message)

      # Clauses of a release keyed by id, or nil when its file is missing or unreadable.
      def release_clauses(release)
        return @releases[release] if @releases.key?(release)

        @releases[release] = load_clauses(release)
      end

      def load_clauses(release)
        data = JSON.parse(File.read(File.join(@root, @program, "#{release}.json"), encoding: "UTF-8"))
        index(data)
      rescue SystemCallError, JSON::ParserError, EncodingError
        nil
      end

      def index(data)
        found = Array(data["topics"]).flat_map do |topic|
          SINGLE_CLAUSES.filter_map { |key| topic[key] } + CLAUSE_LISTS.flat_map { |key| Array(topic[key]) }
        end
        found += Array(data.dig("populations", "criteria"))
        found.to_h { |clause| [ clause["id"], clause ] }
      end
    end
  end
end
