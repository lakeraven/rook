# frozen_string_literal: true

require "json"
require_relative "run"

module Rook
  module Continuity
    # Patient-level difference between two runs of the same measures.
    #
    # Counts can match while patients move in opposite directions, so a match
    # is the absence of patient-level changes, not equal totals. The
    # unexplained count is the headline. Anything that cannot be determined
    # stays nil, never zero. This is the data a later report page will render.
    class Comparison
      def self.build(before_run, after_run)
        new(document_for(before_run, after_run))
      end

      def initialize(document)
        @document = deep_freeze(document)
        freeze
      end

      def to_h
        plain_copy(@document)
      end

      def to_json(*)
        JSON.generate(@document)
      end

      class << self
        private

        def document_for(before_run, after_run)
          unless before_run.readable? && after_run.readable?
            return blocked_document(before_run, after_run, unreadable_reason(before_run, after_run))
          end
          if before_run.period != after_run.period
            return blocked_document(before_run, after_run, "period mismatch")
          end

          measures = measure_rows(before_run, after_run)
          if measures.empty?
            return blocked_document(before_run, after_run, "neither run has a measure")
          end

          blocked = measures.any? { |row| row["status"] == "not_determined" }
          {
            "status" => blocked ? "not_determined" : "determined",
            "reason" => blocked ? joined_reason(measures) : nil,
            "before_source" => before_run.source,
            "after_source" => after_run.source,
            "period" => period_pair(before_run),
            "difference_count" => blocked ? nil : measures.sum { |row| row["differences"].size },
            "unexplained_count" => blocked ? nil : measures.sum { |row| row["unexplained_count"] },
            "measures" => measures
          }
        end

        def blocked_document(before_run, after_run, reason)
          labels = (before_run.measure_labels | after_run.measure_labels).sort
          {
            "status" => "not_determined",
            "reason" => reason,
            "before_source" => before_run.readable? ? before_run.source : nil,
            "after_source" => after_run.readable? ? after_run.source : nil,
            "period" => nil,
            "difference_count" => nil,
            "unexplained_count" => nil,
            "measures" => labels.map { |label| undetermined_measure(label, reason) }
          }
        end

        def unreadable_reason(before_run, after_run)
          parts = []
          parts << before_run.reason unless before_run.readable?
          parts << after_run.reason unless after_run.readable?
          join_reasons(parts)
        end

        def measure_rows(before_run, after_run)
          labels = (before_run.measure_labels | after_run.measure_labels).sort
          labels.map { |label| compare_measure(before_run, after_run, label) }
        end

        def compare_measure(before_run, after_run, label)
          unless before_run.measure?(label) && after_run.measure?(label)
            missing = before_run.measure?(label) ? "after" : "before"
            return undetermined_measure(label, "#{missing} run lacks measure")
          end

          before_exclusion = before_run.reports?(label, "exclusion")
          after_exclusion = after_run.reports?(label, "exclusion")
          if before_exclusion != after_exclusion
            return exclusion_undetermined(label)
          end

          determined_measure(before_run, after_run, label, compare_exclusion: before_exclusion)
        end

        def exclusion_undetermined(label)
          row = undetermined_measure(label, "exclusion reported by only one run")
          row["populations"]["exclusion"] = {
            "before" => nil,
            "after" => nil,
            "difference" => nil,
            "status" => "not_determined"
          }
          row
        end

        def determined_measure(before_run, after_run, label, compare_exclusion:)
          differences = []
          populations = {}
          %w[denominator numerator].each do |name|
            populations[name] = population_counts(before_run, after_run, label, name)
            differences.concat(population_differences(before_run, after_run, label, name))
          end
          if compare_exclusion
            populations["exclusion"] = population_counts(before_run, after_run, label, "exclusion")
            differences.concat(population_differences(before_run, after_run, label, "exclusion"))
          else
            populations["exclusion"] = {
              "before" => nil,
              "after" => nil,
              "difference" => nil,
              "status" => "not_reported"
            }
          end
          differences.sort_by! { |row| [ row["population"], row["patient_key"] ] }
          {
            "measure" => label,
            "status" => "determined",
            "reason" => nil,
            "match" => differences.empty?,
            "populations" => populations,
            "differences" => differences,
            "unexplained_count" => differences.count { |row| !row["explained"] }
          }
        end

        def undetermined_measure(label, reason)
          {
            "measure" => label,
            "status" => "not_determined",
            "reason" => reason,
            "match" => nil,
            "populations" => {
              "denominator" => nil_counts,
              "numerator" => nil_counts,
              "exclusion" => nil_counts
            },
            "differences" => [],
            "unexplained_count" => nil
          }
        end

        def population_counts(before_run, after_run, label, name)
          before_count = before_run.population(label, name).size
          after_count = after_run.population(label, name).size
          {
            "before" => before_count,
            "after" => after_count,
            "difference" => after_count - before_count
          }
        end

        def population_differences(before_run, after_run, label, name)
          before_members = before_run.population(label, name)
          after_members = after_run.population(label, name)
          rows = (before_members - after_members).map do |patient_key|
            difference_row(before_run, after_run, label, patient_key, name, "left")
          end
          (after_members - before_members).each do |patient_key|
            rows << difference_row(before_run, after_run, label, patient_key, name, "entered")
          end
          rows
        end

        def difference_row(before_run, after_run, label, patient_key, population, change)
          facts = differing_facts(
            before_run.patient_facts(patient_key),
            after_run.patient_facts(patient_key),
            change,
            before_run.explained_by(label).fetch(population, []) & after_run.explained_by(label).fetch(population, [])
          )
          reasons = facts.keys.map { |fact| Run::REASON_CODES.fetch(fact) }.sort
          {
            "patient_key" => patient_key,
            "population" => population,
            "change" => change,
            "explained" => !reasons.empty?,
            "reasons" => reasons,
            "differing_facts" => facts
          }
        end

        # A fact explains a move only in the direction that can cause it.
        # true then false explains "left"; false then true explains "entered".
        # Only facts both runs say the population reads can explain its moves.
        def differing_facts(before_facts, after_facts, change, allowed)
          return {} if before_facts.nil? || after_facts.nil?

          Run::REASON_CODES.each_key.with_object({}) do |fact, found|
            next unless allowed.include?(fact)
            before_value = before_facts[fact]
            after_value = after_facts[fact]
            next unless recorded_boolean?(before_value) && recorded_boolean?(after_value)
            next unless explains_change?(before_value, after_value, change)

            found[fact] = { "before" => before_value, "after" => after_value }
          end
        end

        def explains_change?(before_value, after_value, change)
          if change == "left"
            before_value == true && after_value == false
          else
            before_value == false && after_value == true
          end
        end

        def recorded_boolean?(value)
          value == true || value == false
        end

        def nil_counts
          { "before" => nil, "after" => nil, "difference" => nil }
        end

        def period_pair(run)
          { "start" => run.period["start"], "end" => run.period["end"] }
        end

        def joined_reason(measures)
          join_reasons(measures.map { |row| row["reason"] })
        end

        def join_reasons(parts)
          text = parts.filter_map { |part| reason_text(part) }.join("; ")
          text.empty? ? nil : text
        end

        def reason_text(part)
          return nil unless part.is_a?(String) && part.valid_encoding?

          stripped = part.strip
          stripped.empty? ? nil : stripped
        end
      end

      private

      def deep_freeze(object)
        case object
        when Hash
          object.each_value { |value| deep_freeze(value) }
          object.freeze
        when Array
          object.each { |value| deep_freeze(value) }
          object.freeze
        when String
          object.freeze
        else
          object
        end
      end

      def plain_copy(object)
        case object
        when Hash
          object.each_with_object({}) do |(key, value), copy|
            copy[plain_copy(key)] = plain_copy(value)
          end
        when Array
          object.map { |value| plain_copy(value) }
        when String
          object.dup
        else
          object
        end
      end
    end
  end
end
