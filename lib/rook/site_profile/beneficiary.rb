# frozen_string_literal: true

require "rook/crs/terminology"
require "rook/site_profile/validation"

module Rook
  class SiteProfile
    BENEFICIARY_SOURCE_EXT =
      "https://terminology.lakeraven.com/StructureDefinition/site-profile-beneficiary-source"
    BENEFICIARY_UNDETERMINED_EXT =
      "https://terminology.lakeraven.com/StructureDefinition/site-profile-beneficiary-undetermined"
    BENEFICIARY_STATUS_UNDETERMINED = "could not determine"

    REASON_UNREADABLE_FACT = "unreadable fact"
    REASON_NO_MATCHING_RULE = "no matching rule"
    REASON_RULES_DISAGREE = "rules disagree"

    # The profile's +beneficiary+ section (rook#174): ordered rules that read
    # a site fact and map it to a two-digit IHS beneficiary classification.
    #
    # Every rule is evaluated on every Patient. An unreadable fact, no match,
    # or matches that disagree leave the Patient undetermined: no canonical
    # +IHS_BENEFICIARY_EXT+ fact at all, plus an undetermined extension naming
    # the reason and the rules involved. Absence of a fact matches nothing and
    # is never evidence of either status. A fact that is present is unreadable
    # when its value is not one of the rule's +values+, when it carries more
    # than one value key (even a null one), when it repeats, or when the
    # Patient's +extension+ is neither a list nor a single mapping; an
    # unreadable fact is never treated as absent. A rule may not read a URL
    # this profile writes. Otherwise the classification is
    # written, sourced to the first matching rule in profile order. Any
    # canonical fact, source, or undetermined extension already on the Patient
    # is removed first, so no stale fact survives.
    class Beneficiary
      include Validation

      SECTION_KEYS = %w[rules].freeze
      RULE_KEYS = {
        "registration_field" => %w[name source url values].freeze,
        "roster" => %w[name source entries].freeze
      }.freeze
      ROSTER_ENTRY_KEYS = %w[patient classification].freeze
      CLASSIFICATION = /\A[0-9]{2}\z/
      FACT_VALUE_KEYS = %w[valueString valueCode].freeze
      OWNED_URLS = [
        Rook::Crs::Terminology::IHS_BENEFICIARY_EXT,
        BENEFICIARY_SOURCE_EXT,
        BENEFICIARY_UNDETERMINED_EXT
      ].freeze

      # +lookup+ maps a site value (registration_field) or a Patient id
      # (roster) to a classification.
      Rule = Data.define(:name, :source, :url, :lookup)
      UNREADABLE = :unreadable_fact
      private_constant :Rule, :UNREADABLE

      def initialize(section, version)
        unless section.is_a?(Hash)
          raise InvalidProfileError, "beneficiary must be a mapping"
        end

        require_known_keys(section, SECTION_KEYS, "beneficiary")
        @version = version
        @rules = parse_rules(section["rules"])
      end

      # Rewrites +patient+ (a copy owned by the caller) in place. Returns nil
      # when determined, otherwise the fail-closed reason.
      def apply(patient)
        reason, rules, classification = decide(patient)
        kept = (extension_list(patient["extension"]) || []).reject { |entry| owned_extension?(entry) }
        if reason
          kept << undetermined_extension(reason, rules)
        else
          kept << { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => classification }
          kept << source_extension(rules.first)
        end
        patient["extension"] = kept
        reason
      end

      private

      def parse_rules(raw)
        unless raw.is_a?(Array) && !raw.empty?
          raise InvalidProfileError, "beneficiary rules must be a non-empty list"
        end

        seen = {}
        raw.map do |entry|
          rule = parse_rule(entry)
          raise InvalidProfileError, "duplicate rule name #{rule.name}" if seen.key?(rule.name)

          seen[rule.name] = true
          rule
        end.freeze
      end

      def parse_rule(entry)
        raise InvalidProfileError, "beneficiary rule must be a mapping" unless entry.is_a?(Hash)

        source = entry["source"]
        allowed = RULE_KEYS[source]
        unless allowed
          raise InvalidProfileError, "rule source #{source.inspect} is not a beneficiary source"
        end

        require_known_keys(entry, allowed, "#{source} rule")
        name = freeze_token(entry["name"], "rule name", invisible: true)
        if source == "roster"
          Rule.new(name: name, source: source.dup.freeze, url: nil, lookup: parse_roster(entry["entries"], name))
        else
          Rule.new(name: name, source: source.dup.freeze, url: require_url(entry["url"]),
                   lookup: parse_values(entry["values"]))
        end
      end

      def require_url(value)
        unless absolute_uri?(value)
          raise InvalidProfileError, "rule url must be an absolute http, https, or urn URI"
        end

        if OWNED_URLS.include?(value)
          raise InvalidProfileError, "rule url #{value} is written by the site profile and cannot be read"
        end

        value.dup.freeze
      end

      def parse_values(raw)
        unless raw.is_a?(Hash) && !raw.empty?
          raise InvalidProfileError, "rule values must be a non-empty mapping"
        end

        raw.to_h do |value, classification|
          [ freeze_token(value, "rule value", invisible: true), require_classification(classification) ]
        end.freeze
      end

      def parse_roster(raw, rule_name)
        unless raw.is_a?(Array) && !raw.empty?
          raise InvalidProfileError, "roster entries must be a non-empty list"
        end

        raw.each_with_object({}) do |entry, roster|
          raise InvalidProfileError, "roster entry must be a mapping" unless entry.is_a?(Hash)

          require_known_keys(entry, ROSTER_ENTRY_KEYS, "roster entry")
          patient = freeze_token(entry["patient"], "roster patient", invisible: true)
          if roster.key?(patient)
            raise InvalidProfileError, "duplicate roster patient #{patient} in rule #{rule_name}"
          end

          roster[patient] = require_classification(entry["classification"])
        end.freeze
      end

      def require_classification(value)
        unless value.is_a?(String) && value.match?(CLASSIFICATION)
          raise InvalidProfileError, "classification must be a string of two ASCII digits"
        end

        value.dup.freeze
      end

      # [reason, rules to name, classification]. Order of +@rules+ decides
      # only which rule is recorded.
      def decide(patient)
        results = @rules.map { |rule| [ rule, evaluate(rule, patient) ] }
        unreadable = results.select { |_, result| result == UNREADABLE }.map(&:first)
        return [ REASON_UNREADABLE_FACT, unreadable, nil ] if unreadable.any?

        matched = results.select { |_, result| result.is_a?(String) }
        return [ REASON_NO_MATCHING_RULE, [], nil ] if matched.empty?

        rules = matched.map(&:first)
        classifications = matched.map(&:last).uniq
        return [ REASON_RULES_DISAGREE, rules, nil ] if classifications.size > 1

        [ nil, rules, classifications.first ]
      end

      # A classification String, +UNREADABLE+, or nil for no match.
      def evaluate(rule, patient)
        if rule.source == "roster"
          id = patient["id"]
          id.is_a?(String) ? rule.lookup[id] : nil
        else
          registration_field(rule, patient)
        end
      end

      def registration_field(rule, patient)
        raw = patient["extension"]
        list = raw.nil? ? [] : extension_list(raw)
        return UNREADABLE unless list

        facts = list.select { |entry| entry.is_a?(Hash) && entry["url"] == rule.url }
        return if facts.empty?
        return UNREADABLE if facts.size > 1

        fact = facts.first
        keys = FACT_VALUE_KEYS.select { |key| fact.key?(key) }
        return UNREADABLE unless keys.size == 1

        value = fact[keys.first]
        return UNREADABLE unless value.is_a?(String)

        rule.lookup.fetch(value, UNREADABLE)
      end

      def owned_extension?(entry)
        entry.is_a?(Hash) && OWNED_URLS.include?(entry["url"])
      end

      def source_extension(rule)
        {
          "url" => BENEFICIARY_SOURCE_EXT,
          "extension" => [
            string_part("rule", rule.name),
            string_part("source", rule.source),
            string_part("version", @version)
          ]
        }
      end

      def undetermined_extension(reason, rules)
        parts = [ string_part("status", BENEFICIARY_STATUS_UNDETERMINED), string_part("reason", reason) ]
        parts.concat(rules.map { |rule| string_part("rule", rule.name) })
        parts << string_part("version", @version)
        { "url" => BENEFICIARY_UNDETERMINED_EXT, "extension" => parts }
      end

      def string_part(url, value)
        { "url" => url, "valueString" => value }
      end
    end
  end
end
