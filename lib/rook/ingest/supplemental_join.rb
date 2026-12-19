# frozen_string_literal: true

require "rook/source_descriptor"
require "rook/extracted_evidence"
require "rook/crs/terminology"
require_relative "supplemental_vocabulary"
require_relative "tabular_feed"

module Rook
  module Ingest
    # Joins the supplemental registration facts (rook#157) a TabularFeed with
    # a +registration+ mapping yields to the Patients of the primary feed.
    #
    # +apply+ takes the Array Rook::Ingest.load returned and
    # +registration_sources:+, the Array of supplemental-channel
    # SourceDescriptors the run declares as its supplemental registration file
    # (possibly empty); anything else raises ArgumentError. A supplemental
    # fact is an Observation from a declared source (its +meta.source+ names
    # the id of one of +registration_sources+) whose +code.coding+ carries
    # FACT_SYSTEM. Its code must be one of ATTRIBUTES, its
    # +valueCodeableConcept+ must carry that fact's value system and a String
    # code, its +subject+ must be a Hash whose +identifier+ has String
    # +system+ and +value+ and no +reference+, and it must carry the
    # report-extract row lineage. A fact from a declared source that breaks
    # any of these raises RejectedError; a fact is never skipped for being
    # malformed.
    #
    # Facts come only from declared sources. A resource from any other source,
    # or with no +meta.source+, is never a fact whatever its shape: it is not
    # parsed, never raises, passes through as is and in place, and is not
    # reported as unmatched. A resource carrying the document_extracted
    # channel tag (Rook::ExtractedEvidence.document_extracted?) is never a
    # fact either. A tagged Patient is never joined to: its identifiers match
    # no row, and it is always unknown and marked, confirmed or not.
    #
    # Ids are exact Strings and are never coerced. A Patient whose +id+ is not
    # a non-empty String is never joined to: it is unknown, marked, and listed
    # in +unknown_patients+ with its id as given. Result#value looks up the
    # exact id it is given, so 12 never finds Patient "12".
    #
    # A fact resolves to a Patient when that Patient's +identifier+ has an
    # entry with exactly the same +system+ and +value+ strings ("0012" is not
    # "12", nor the Integer 12). The result's
    # +resources+ keep input order: a resolved fact is a copy whose subject
    # gains +reference+ "Patient/<id>" (the identifier stays); an unmatched
    # fact is left out and its row reported in +unmatched+; a Patient no fact
    # resolved to is a copy carrying UNDETERMINED_EXTENSION, and its fields are
    # unknown (never defaulted). Every other resource passes through as is.
    # Input hashes are never mutated.
    #
    # RejectedError (nothing is returned, so no supplemental value loads) when
    # one identifier matches more than one Patient, when facts from two rows
    # (in one extract or two) resolve to one Patient, when one row's facts name
    # different identifiers or repeat an attribute, or when a Patient already
    # carries an IHS beneficiary class that differs from its supplemental one.
    class SupplementalJoin
      # The supplemental file cannot be joined; see the class comment.
      class RejectedError < StandardError; end

      # A resolved supplemental value and where it came from.
      Value = Data.define(:code, :system, :source_id, :extract, :row, :mapping, :mapping_version)
      # A supplemental row whose identifier matches no Patient.
      Unmatched = Data.define(:source_id, :extract, :row)

      UNDETERMINED_REASON = "no supplemental registration row matched this patient"

      # What +apply+ returns.
      class Result
        attr_reader :resources, :unknown_patients, :unmatched

        def initialize(resources:, values:, unknown_patients:, unmatched:)
          @resources = resources.freeze
          @values = values.freeze
          @unknown_patients = unknown_patients.freeze
          @unmatched = unmatched.freeze
        end

        # The Value of +attribute+ (a key of ATTRIBUTES) for the Patient
        # +patient_id+, or nil when it is unknown.
        def value(patient_id, attribute)
          code = ATTRIBUTES.fetch(attribute) do
            raise ArgumentError, "unknown supplemental attribute #{attribute.inspect}"
          end
          @values.dig(patient_id, code)
        end
      end

      Fact = Data.define(:index, :code, :value, :identifier, :row_key)
      private_constant :Fact

      def self.apply(resources, registration_sources:)
        new(resources, registration_sources).result
      end

      def initialize(resources, registration_sources)
        raise ArgumentError, "resources must be an Array" unless resources.is_a?(Array)
        unless registration_sources.is_a?(Array) &&
            registration_sources.all? { |source| source.is_a?(SourceDescriptor) && source.supplemental? }
          raise ArgumentError, "registration_sources must be an Array of supplemental Rook::SourceDescriptors"
        end

        @input = resources
        @registration_ids = registration_sources.map(&:id)
      end

      def result
        patients = @input.select { |resource| patient?(resource) }
        index = identifier_index(patients)
        facts = @input.each_with_index.filter_map { |resource, i| parse_fact(resource, i) if fact?(resource) }
        require_one_identifier_per_row(facts)

        resolved, values, unmatched = resolve(facts, index)
        reject_conflicting_beneficiary(patients, values)

        unknown = patients.filter_map { |patient| patient["id"] if undetermined?(patient, values) }
        Result.new(
          resources: output(resolved, values),
          values: values,
          unknown_patients: unknown,
          unmatched: unmatched.values
        )
      end

      private

      def patient?(resource)
        resource.is_a?(Hash) && resource["resourceType"] == "Patient"
      end

      def patient_id(patient)
        patient["id"]
      end

      # Only an untagged Patient whose id is a non-empty String can be joined to.
      def joinable?(patient)
        id = patient_id(patient)
        !extracted?(patient) && id.is_a?(String) && !id.empty?
      end

      def undetermined?(patient, values)
        !joinable?(patient) || !values.key?(patient_id(patient))
      end

      def extracted?(resource)
        Rook::ExtractedEvidence.document_extracted?(resource)
      end

      # [system, value] => the distinct ids of the joinable Patients carrying it.
      def identifier_index(patients)
        index = Hash.new { |hash, key| hash[key] = [] }
        patients.select { |patient| joinable?(patient) }.each do |patient|
          id = patient_id(patient)
          list_of(patient["identifier"]).each do |entry|
            next unless entry.is_a?(Hash) && entry["system"].is_a?(String) && entry["value"].is_a?(String)

            ids = index[[ entry["system"], entry["value"] ]]
            ids << id unless ids.include?(id)
          end
        end
        index
      end

      def fact?(resource)
        resource.is_a?(Hash) && resource["resourceType"] == "Observation" &&
          !extracted?(resource) && fact_codings(resource).any? && declared_source?(resource)
      end

      def declared_source?(resource)
        @registration_ids.include?(source_id(resource))
      end

      def source_id(resource)
        meta = resource["meta"]
        uri = meta["source"] if meta.is_a?(Hash)
        SourceDescriptor.id_from_uri(uri) if uri.is_a?(String)
      end

      def fact_codings(resource)
        code = resource["code"]
        return [] unless code.is_a?(Hash)

        list_of(code["coding"]).select { |coding| coding.is_a?(Hash) && coding["system"] == FACT_SYSTEM }
      end

      def parse_fact(resource, index)
        codings = fact_codings(resource)
        reject_fact(index, "carries more than one fact code") unless codings.size == 1
        code = codings.first["code"]
        unless VALUE_SYSTEMS.key?(code)
          reject_fact(index, "is not a known supplemental fact")
        end

        value = fact_value(resource, index, code)
        Fact.new(
          index: index,
          code: code,
          value: value,
          identifier: fact_identifier(resource, index),
          row_key: [ value.source_id, value.extract, value.row ].freeze
        )
      end

      def fact_value(resource, index, code)
        system = VALUE_SYSTEMS.fetch(code)
        concept = resource["valueCodeableConcept"]
        codings = concept.is_a?(Hash) ? list_of(concept["coding"]) : []
        coding = codings.find { |entry| entry.is_a?(Hash) && entry["system"] == system }
        unless coding && coding["code"].is_a?(String) && !coding["code"].empty?
          reject_fact(index, "has no #{code} value")
        end

        lineage = TabularFeed.lineage(resource)
        unless lineage && lineage[:extract].is_a?(String) && lineage[:row].is_a?(Integer)
          reject_fact(index, "has no supplemental file row lineage")
        end
        Value.new(
          code: coding["code"], system: system, source_id: source_id(resource),
          extract: lineage[:extract], row: lineage[:row],
          mapping: lineage[:mapping], mapping_version: lineage[:mapping_version]
        )
      end

      def fact_identifier(resource, index)
        subject = resource["subject"]
        identifier = subject["identifier"] if subject.is_a?(Hash)
        unless identifier.is_a?(Hash) && identifier["system"].is_a?(String) && identifier["value"].is_a?(String)
          reject_fact(index, "has no patient identifier system and value")
        end
        reject_fact(index, "already names a patient reference") if subject.key?("reference")

        [ identifier["system"], identifier["value"] ]
      end

      def reject_fact(index, detail)
        raise RejectedError, "supplemental fact at resource #{index + 1} #{detail}"
      end

      # One row describes one patient.
      def require_one_identifier_per_row(facts)
        seen = {}
        facts.each do |fact|
          prior = (seen[fact.row_key] ||= fact.identifier)
          next if prior == fact.identifier

          raise RejectedError, "#{row_label(fact.row_key)} names more than one patient identifier"
        end
      end

      def resolve(facts, index)
        resolved = {}
        values = {}
        patient_rows = {}
        unmatched = {}
        facts.each do |fact|
          ids = index.fetch(fact.identifier, [])
          if ids.size > 1
            raise RejectedError,
              "#{row_label(fact.row_key)} matches more than one patient (#{ids.join(', ')})"
          end
          if ids.empty?
            unmatched[fact.row_key] ||= Unmatched.new(*fact.row_key)
            next
          end

          id = ids.first
          claim_patient(patient_rows, id, fact.row_key)
          per_patient = (values[id] ||= {})
          if per_patient.key?(fact.code)
            raise RejectedError, "#{row_label(fact.row_key)} repeats #{fact.code} for patient #{id}"
          end

          per_patient[fact.code] = fact.value
          resolved[fact.index] = id
        end
        [ resolved, values, unmatched ]
      end

      def claim_patient(patient_rows, id, row_key)
        prior = (patient_rows[id] ||= row_key)
        return if prior == row_key

        raise RejectedError,
          "#{row_label(prior)} and #{row_label(row_key)} both resolve to patient #{id}"
      end

      def row_label(row_key)
        source_id, extract, row = row_key
        "#{extract} (source #{source_id}) row #{row}"
      end

      def reject_conflicting_beneficiary(patients, values)
        patients.each do |patient|
          id = patient_id(patient)
          supplemental = values.dig(id, ATTRIBUTES.fetch(:beneficiary_class))
          next unless supplemental

          list_of(patient["extension"]).each do |entry|
            next unless entry.is_a?(Hash) && entry["url"] == Rook::Crs::Terminology::IHS_BENEFICIARY_EXT
            next if entry["valueCode"] == supplemental.code

            raise RejectedError,
              "patient #{id} already carries a beneficiary class that differs from " \
              "#{supplemental.extract} row #{supplemental.row}"
          end
        end
      end

      def output(resolved, values)
        @input.each_with_index.filter_map do |resource, i|
          if resolved.key?(i)
            with_reference(resource, resolved.fetch(i))
          elsif fact?(resource)
            nil
          elsif patient?(resource) && undetermined?(resource, values)
            with_undetermined_marker(resource)
          else
            resource
          end
        end
      end

      def with_reference(fact, id)
        copy = deep_copy(fact)
        copy["subject"]["reference"] = "Patient/#{id}"
        copy
      end

      # A lone Hash extension is kept as the first entry.
      def with_undetermined_marker(patient)
        copy = deep_copy(patient)
        copy["extension"] = list_of(copy["extension"]) +
          [ { "url" => UNDETERMINED_EXTENSION, "valueString" => UNDETERMINED_REASON } ]
        copy
      end

      def deep_copy(value)
        case value
        when Hash then value.to_h { |key, entry| [ key, deep_copy(entry) ] }
        when Array then value.map { |entry| deep_copy(entry) }
        else value
        end
      end

      # An Array as is, a lone Hash as a one-entry list, anything else empty.
      def list_of(value)
        case value
        when Array then value
        when Hash then [ value ]
        else []
        end
      end
    end
  end
end
