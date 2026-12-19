# frozen_string_literal: true

require "json"

module Rook
  module Continuity
    # One recorded run of measure populations, loaded from JSON.
    #
    # Validation never raises. A missing file, invalid JSON, or a malformed
    # document becomes an unreadable run so a comparison can say the result
    # was not determined, instead of treating the gap as zero patients.
    class Run
      POPULATIONS = %w[denominator numerator exclusion].freeze
      REQUIRED_POPULATIONS = %w[denominator numerator].freeze
      EXPLAINED_BY = "explained_by"
      # Fact key to the reason code a differing recorded value explains.
      # A fact that is missing or null on either side never explains a move.
      REASON_CODES = {
        "visit" => "missing visit",
        "clinic_mapped" => "unmapped clinic",
        "lab_in_taxonomy" => "lab code not in the taxonomy",
        "beneficiary_status" => "absent beneficiary status"
      }.freeze

      attr_reader :reason, :source, :period

      def self.load(path)
        source = File.read(path, encoding: "UTF-8")
        from_h(JSON.parse(source, allow_duplicate_key: false))
      rescue JSON::ParserError => error
        unreadable("invalid json: #{error.message}")
      rescue SystemCallError, EncodingError, TypeError, ArgumentError => error
        unreadable("could not read run: #{error.message}")
      end

      def self.from_h(hash)
        failure = validation_failure(hash)
        return unreadable(failure) if failure

        new(freeze_document(hash), nil)
      end

      def self.unreadable(reason)
        message = utf8_reason(reason.is_a?(String) ? reason.dup : reason.to_s.dup)
        message = "unreadable run" unless reason_text?(message)
        new(nil, message.freeze)
      end

      def initialize(document, reason)
        @reason = reason
        @document = document
        @source = document&.[]("source")
        @period = document&.[]("period")
        @measures = populations_of(document&.[]("measures"))
        @explained_by = explained_by_of(document&.[]("measures"))
        @patients = document&.[]("patients")
        freeze
      end
      private_class_method :new

      def self.from_gpra(resources:, period:, source:, patient_key:, sources: [])
        GpraRunBuilder.build(resources: resources, period: period, source: source, patient_key: patient_key,
                             sources: sources)
      end

      def readable?
        @reason.nil?
      end

      # The plain JSON-shaped document (String keys) Run.from_h accepts. An
      # unreadable run carries only its reason.
      def to_h
        return { "readable" => false, "reason" => @reason } unless readable?

        plain_copy(@document)
      end

      def to_json(*)
        JSON.generate(to_h)
      end

      # Population => the fact keys it reads. A measure that does not say
      # reads every fact in each population it reports (REASON_CODES order);
      # nil for an unreadable run or an unknown label.
      def explained_by(label)
        return nil unless measure?(label)

        @explained_by.fetch(label)
      end

      def measure_labels
        return [] unless readable?

        @measures.keys
      end

      def measure?(label)
        readable? && @measures.key?(label)
      end

      def reports?(label, population)
        body = measure_body(label)
        !body.nil? && body.key?(population)
      end

      def population(label, population_name)
        body = measure_body(label)
        return nil unless body&.key?(population_name)

        body[population_name]
      end

      def patient_facts(patient_key)
        return nil unless readable?

        @patients[patient_key]
      end

      class << self
        private

        def validation_failure(hash)
          return "top level is not an object" unless hash.is_a?(Hash)
          return "document contains invalid utf-8" unless utf8_document?(hash)
          return "source is not a non-empty string" unless nonempty_string?(hash["source"])

          period_failure(hash["period"]) ||
            measures_failure(hash["measures"]) ||
            patients_failure(hash["patients"], population_keys(hash["measures"]))
        end

        def utf8_document?(object)
          case object
          when String
            valid_utf8?(object)
          when Hash
            object.all? { |key, value| utf8_document?(key) && utf8_document?(value) }
          when Array
            object.all? { |value| utf8_document?(value) }
          else
            true
          end
        end

        # Binary and other encodings are malformed even when the bytes are valid UTF-8.
        def valid_utf8?(string)
          return false unless string.encoding == Encoding::UTF_8 || string.encoding == Encoding::US_ASCII

          string.valid_encoding?
        end

        def utf8_reason(text)
          text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        rescue EncodingError
          text.dup.force_encoding(Encoding::UTF_8).scrub
        end

        def nonempty_string?(value)
          value.is_a?(String) && !value.empty?
        end

        def reason_text?(text)
          text.is_a?(String) && text.valid_encoding? && !text.strip.empty?
        end

        def period_failure(period)
          return "period requires string start and end" unless period.is_a?(Hash)
          return "period requires string start and end" unless period["start"].is_a?(String) && period["end"].is_a?(String)

          nil
        end

        def measures_failure(measures)
          return "measures is not an object" unless measures.is_a?(Hash)

          measures.each do |label, measure|
            return "measure label is not a non-empty string" unless nonempty_string?(label)

            failure = measure_failure(measure)
            return failure if failure
          end
          nil
        end

        def measure_failure(measure)
          return "measure value is not an object" unless measure.is_a?(Hash)

          unknown = measure.keys - POPULATIONS - [ EXPLAINED_BY ]
          return "unknown population key" unless unknown.empty?

          REQUIRED_POPULATIONS.each do |name|
            return "measure is missing #{name}" unless measure.key?(name)
          end

          POPULATIONS.each do |name|
            next unless measure.key?(name)

            failure = population_failure(measure[name])
            return failure if failure
          end
          measure.key?(EXPLAINED_BY) ? explained_by_failure(measure[EXPLAINED_BY], measure) : nil
        end

        # explained_by maps each reported population to the facts it reads.
        def explained_by_failure(listed, measure)
          return "explained_by is not an object" unless listed.is_a?(Hash)

          listed.each do |name, facts|
            unless name.is_a?(String) && POPULATIONS.include?(name) && measure.key?(name)
              return "explained_by names a population the measure does not report"
            end

            failure = explained_facts_failure(facts)
            return failure if failure
          end
          nil
        end

        def explained_facts_failure(facts)
          unless facts.is_a?(Array) && facts.all?(String) && (facts - REASON_CODES.keys).empty?
            return "explained_by is not an array of fact keys"
          end
          return "duplicate fact key in explained_by" if facts.uniq.size != facts.size

          nil
        end

        def population_failure(members)
          return "population is not an array of non-empty strings" unless members.is_a?(Array)

          members.each do |member|
            unless member.is_a?(String) && !member.empty?
              return "population is not an array of non-empty strings"
            end
          end
          return "duplicate patient key in a population" if members.uniq.size != members.size

          nil
        end

        def population_keys(measures)
          measures.each_value.flat_map do |measure|
            POPULATIONS.filter_map { |name| measure[name] if measure.key?(name) }
          end.flatten
        end

        def patients_failure(patients, keys)
          return "patients is not an object" unless patients.is_a?(Hash)

          missing = keys.uniq.reject { |key| patients.key?(key) }
          unless missing.empty?
            return "patient listed in a population is absent from patients"
          end

          patients.each do |key, facts|
            return "patient key is not a non-empty string" unless nonempty_string?(key)

            failure = facts_failure(facts)
            return failure if failure
          end
          nil
        end

        def facts_failure(facts)
          return "patient facts are not an object" unless facts.is_a?(Hash)

          facts.each do |fact, value|
            return "unknown fact key" unless REASON_CODES.key?(fact)
            return "fact value must be true, false, or null" unless value == true || value == false || value.nil?
          end
          nil
        end

        def freeze_document(hash)
          {
            "source" => hash["source"].dup.freeze,
            "period" => {
              "start" => hash["period"]["start"].dup.freeze,
              "end" => hash["period"]["end"].dup.freeze
            }.freeze,
            "measures" => freeze_measures(hash["measures"]),
            "patients" => freeze_patients(hash["patients"])
          }.freeze
        end

        def freeze_measures(measures)
          measures.each_with_object({}) do |(label, measure), copy|
            populations = {}
            POPULATIONS.each do |name|
              next unless measure.key?(name)

              populations[name] = measure[name].map { |key| key.dup.freeze }.freeze
            end
            populations[EXPLAINED_BY] = freeze_explained_by(measure[EXPLAINED_BY]) if measure.key?(EXPLAINED_BY)
            copy[copied_key(label)] = populations.freeze
          end.freeze
        end

        def freeze_explained_by(listed)
          listed.to_h do |name, facts|
            [ name.dup.freeze, facts.map { |fact| fact.dup.freeze }.freeze ]
          end.freeze
        end

        def freeze_patients(patients)
          patients.each_with_object({}) do |(key, facts), copy|
            copied_facts = facts.each_with_object({}) do |(fact, value), facts_copy|
              facts_copy[fact.dup.freeze] = value
            end
            copy[copied_key(key)] = copied_facts.freeze
          end.freeze
        end

        def copied_key(key)
          key.is_a?(String) ? key.dup.freeze : key
        end
      end

      private

      # The measures without their explained_by lists: only populations.
      def populations_of(measures)
        measures&.transform_values { |body| body.except(EXPLAINED_BY) }
      end

      def explained_by_of(measures)
        all = REASON_CODES.keys.freeze
        measures&.transform_values do |body|
          body[EXPLAINED_BY] || body.slice(*POPULATIONS).transform_values { all }.freeze
        end
      end

      def plain_copy(object)
        case object
        when Hash then object.to_h { |key, value| [ key.dup, plain_copy(value) ] }
        when Array then object.map { |value| plain_copy(value) }
        when String then object.dup
        else object
        end
      end

      def measure_body(label)
        return nil unless readable?

        @measures[label]
      end
    end
  end
end
