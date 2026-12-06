# frozen_string_literal: true

require "date"
require_relative "parity_population"

module ParityHarness
  # Renders one parity population as an ordered list of FilemanSeeder calls
  # (rook#170). Each call names a public seeder method and passes only values
  # the population already carries. A fact the seeder cannot write raises
  # UnseedableFact, naming every such fact, before any call is returned.
  # Replaying the calls on the twin is #148's job. Rendering calls no RPC
  # and needs no twin.
  # An arg `{ ref: "<ref>" }` is the result of the earlier call with that ref.
  # The driver resolves it, e.g. the DFN seed_patient returned.
  class SeedRenderer
    class UnseedableFact < StandardError
      attr_reader :facts

      def initialize(facts)
        @facts = facts.map(&:freeze).freeze
        super(@facts.map { |parity_id, fact|
          "#{parity_id} #{fact}: #{SeedRenderer::SEEDING.fetch(fact).fetch(:reason)}"
        }.join("; "))
      end
    end

    # Population fact => the FilemanSeeder method that writes it, and the
    # reason this renderer refuses the fact. method nil: FilemanSeeder has
    # no writer for it. reason nil: the fact is rendered from the population's
    # own values. "patient" is the demographic record. Cohorts are harness
    # labels and stay out of this table. gpra_taxonomy is site setup, refused
    # per patient whose community is outside gpra_communities.
    SEEDING = {
      "patient" => { method: :seed_patient, reason: nil }.freeze,
      "visits" => { method: :seed_visit, reason: nil }.freeze,
      "povs" => {
        method: :seed_pov,
        reason: "seed_pov needs a SNOMED CT concept the population does not carry"
      }.freeze,
      "problems" => {
        method: :seed_problem,
        reason: "seed_problem cannot set the date entered and the population status is not a BGOPROB status name"
      }.freeze,
      "labs" => { method: nil, reason: "FilemanSeeder has no method that writes it" }.freeze,
      "vitals" => { method: nil, reason: "FilemanSeeder has no method that writes it" }.freeze,
      "deceased" => { method: nil, reason: "FilemanSeeder has no method that writes it" }.freeze,
      "gpra_taxonomy" => {
        method: nil,
        reason: "GPRA taxonomy membership is site setup, not a FilemanSeeder call, " \
                "and the twin's taxonomy setup does not take it from the population"
      }.freeze
    }.freeze

    # How each patient member and visit key is treated. :rendered values go
    # into a call, :refused facts carry a SEEDING reason, :label fields are
    # harness identity. render rejects a population field this table omits.
    PATIENT_FIELDS = {
      "parity_id" => :label,
      "name" => :rendered,
      "sex" => :rendered,
      "dob" => :rendered,
      "beneficiary" => :rendered,
      "community" => :rendered,
      "cohorts" => :label,
      "visits" => :rendered,
      "povs" => :refused,
      "problems" => :refused,
      "labs" => :refused,
      "vitals" => :refused,
      "deceased" => :refused
    }.freeze

    VISIT_FIELDS = {
      "key" => :label,
      "date" => :rendered,
      "service_category" => :rendered,
      "clinic" => :rendered
    }.freeze

    def initialize(population) = @population = population

    def render
      check_field_tables
      refused = unseedable_facts
      raise UnseedableFact, refused if refused.any?

      calls = @population.patients.flat_map { |patient| calls_for(patient) }
      reject_duplicate_refs(calls)
      calls.freeze
    end

    private

    # A new Patient member or visit key must be declared here, and a refused
    # patient field must name its SEEDING reason, or the fact would be dropped.
    def check_field_tables
      missing_patient = ParityPopulation::Patient.members.map(&:to_s) - PATIENT_FIELDS.keys
      if missing_patient.any?
        raise ArgumentError, "patient fields #{missing_patient.inspect} are not declared in PATIENT_FIELDS"
      end

      missing_visit = ParityPopulation::VISIT_KEYS - VISIT_FIELDS.keys
      if missing_visit.any?
        raise ArgumentError, "visit fields #{missing_visit.inspect} are not declared in VISIT_FIELDS"
      end

      PATIENT_FIELDS.each do |field, disposition|
        next unless disposition == :refused
        next unless SEEDING.dig(field, :reason).nil?

        raise ArgumentError, "refused patient field #{field.inspect} has no SEEDING reason"
      end
    end

    # Patient order, and within a patient the order of SEEDING. nil and empty
    # lists are absent; a set deceased date is present. A community outside
    # gpra_communities is present as gpra_taxonomy.
    def unseedable_facts
      @population.patients.flat_map { |patient|
        SEEDING.filter_map { |fact, row|
          next if row[:reason].nil?
          next unless carried?(patient, fact)

          [ patient.parity_id, fact ]
        }
      }
    end

    def carried?(patient, fact)
      case fact
      when "povs" then list_carried?(patient.povs)
      when "problems" then list_carried?(patient.problems)
      when "labs" then list_carried?(patient.labs)
      when "vitals" then list_carried?(patient.vitals)
      when "deceased" then !patient.deceased.nil?
      when "gpra_taxonomy" then !@population.gpra_communities.include?(patient.community)
      else
        raise ArgumentError, "no presence rule for population fact #{fact.inspect}"
      end
    end

    def list_carried?(list) = !list.nil? && !list.empty?

    def calls_for(patient)
      parity_id = patient.parity_id
      [ call(parity_id, parity_id, "patient", patient_args(patient)) ] +
        patient.visits.map { |visit|
          ref = "#{parity_id}/#{visit.fetch("key")}"
          call(parity_id, ref, "visits", visit_args(parity_id, visit))
        }
    end

    # Every call ref, not only visits. Two calls with one ref are an error
    # before render returns the list.
    def reject_duplicate_refs(calls)
      seen = {}
      calls.each do |call|
        ref = call.fetch(:ref)
        if seen.key?(ref)
          raise ArgumentError, "#{call.fetch(:parity_id)} duplicate call ref #{ref}"
        end

        seen[ref] = true
      end
    end

    def call(parity_id, ref, fact, args)
      {
        parity_id: frozen_copy(parity_id),
        ref: frozen_copy(ref),
        method: SEEDING.fetch(fact).fetch(:method),
        args: frozen_copy(args)
      }.freeze
    end

    # Frozen copies of strings placed in a call. The population's own
    # objects stay untouched.
    def frozen_copy(value)
      case value
      when String
        value.dup.freeze
      when Hash
        value.to_h { |key, child| [ frozen_copy(key), frozen_copy(child) ] }.freeze
      when Array
        value.map { |child| frozen_copy(child) }.freeze
      else
        value
      end
    end

    def patient_args(patient)
      {
        id: patient.name.delete_prefix(ParityPopulation::NAME_PREFIX),
        sex: patient.sex,
        dob: patient.dob,
        beneficiary: patient.beneficiary,
        community: patient.community
      }
    end

    def visit_args(parity_id, visit)
      {
        dfn: { ref: parity_id },
        date: visit.fetch("date"),
        service_category: visit.fetch("service_category"),
        clinic: visit.fetch("clinic")
      }
    end
  end
end
