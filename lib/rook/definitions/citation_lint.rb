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
        declared_release = release(declared)
        return unusable(klass, id, who, declared, declared_release) unless declared_release.key?(:clauses)
        clauses = declared_release[:clauses]

        if Gem::Version.new(declared) > Gem::Version.new(pinned)
          return finding(klass, id, "#{who}: declared release #{declared} is newer than pinned release #{pinned}")
        end

        old = clauses[id]
        return finding(klass, id, "#{who} does not exist in release #{declared}") unless old
        return nil unless Gem::Version.new(declared) < Gem::Version.new(pinned)

        pinned_release = release(pinned)
        return unusable(klass, id, who, pinned, pinned_release, "pinned ") unless pinned_release.key?(:clauses)

        current = pinned_release[:clauses][id]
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
        sides = []
        sides << "added #{added.join(', ')}" unless added.empty?
        sides << "removed #{removed.join(', ')}" unless removed.empty?
        return nil if sides.empty?

        "#{field} #{sides.join('; ')}"
      end

      def render_code(code)
        base = "#{code['label']} #{code['code']}"
        code["through"] ? "#{base} through #{code['through']}" : base
      end

      def finding(klass, clause_id, message) = Finding.new(measure_class: klass, clause_id: clause_id, message: message)

      def unusable(klass, id, who, release, state, prefix = "")
        finding(klass, id, "#{who}: #{prefix}release #{release} is unusable: #{state[:unusable]}")
      end

      # A release as {clauses: {id => clause}}, or {unusable: reason}; cached per call.
      def release(release)
        @releases[release] ||= load_release(release)
      end

      def load_release(release)
        data = JSON.parse(File.read(File.join(@root, @program, "#{release}.json"), encoding: "UTF-8"))
        reason = shape_problem(data, release)
        return { unusable: reason } if reason

        index(data)
      rescue SystemCallError, JSON::ParserError, EncodingError
        { unusable: "missing or unreadable" }
      end

      def shape_problem(data, release)
        return "not a JSON object" unless data.is_a?(Hash)
        return "kind is #{data['kind'].inspect}, not \"release\"" unless data["kind"] == "release"

        if data["program"] != @program || data["release"] != release
          return "program/release mismatch: file says #{data['program'].inspect} #{data['release'].inspect}, " \
                 "path says #{@program.inspect} #{release.inspect}"
        end
        nil
      end

      def index(data)
        found = []
        problem = collect(data, found)
        return { unusable: problem } if problem

        duplicates = found.map { |clause| clause["id"] }.tally.select { |_, count| count > 1 }.keys
        return { unusable: "duplicate clause id #{duplicates.join(', ')}" } unless duplicates.empty?

        { clauses: found.to_h { |clause| [ clause["id"], clause ] } }
      end

      # Appends every clause to `found`; returns a reason when the shape is malformed.
      def collect(data, found)
        topics = data.fetch("topics", [])
        return "topics is not an array" unless topics.is_a?(Array)

        topics.each do |topic|
          return "a topic is not an object" unless topic.is_a?(Hash)

          SINGLE_CLAUSES.each do |key|
            return "#{key} is not an object or null" unless topic[key].nil? || topic[key].is_a?(Hash)

            found << topic[key] if topic[key]
          end
          CLAUSE_LISTS.each do |key|
            problem = collect_list(topic.fetch(key, []), key, found)
            return problem if problem
          end
        end
        populations = data.fetch("populations", {})
        return "populations is not an object" unless populations.is_a?(Hash)

        collect_list(populations.fetch("criteria", []), "population criteria", found)
      end

      def collect_list(list, name, found)
        return "#{name} is not an array" unless list.is_a?(Array)

        list.each do |clause|
          return "a clause in #{name} is not an object" unless clause.is_a?(Hash)
          return "a clause in #{name} has no String id" unless clause["id"].is_a?(String)

          found << clause
        end
        nil
      end
    end
  end
end
