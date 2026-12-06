# frozen_string_literal: true

require "date"
require_relative "fileman_seeder"

module ParityHarness
  # Renders one parity population as an ordered list of FilemanSeeder calls
  # (rook#170). Each call names a public seeder method and passes only values
  # the population already carries. A fact the seeder cannot write raises
  # UnseedableFact, naming every such fact, before any call is returned.
  # Replaying the calls on the twin is #148's job. Rendering calls no RPC
  # and needs no twin.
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
    # labels and stay out of this table.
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
      "deceased" => { method: nil, reason: "FilemanSeeder has no method that writes it" }.freeze
    }.freeze

    def initialize(population) = @population = population

    def render
      refused = unseedable_facts
      raise UnseedableFact, refused if refused.any?

      @population.patients.flat_map { |patient| calls_for(patient) }.freeze
    end

    private

    # Patient order, and within a patient the order of SEEDING. nil and empty
    # lists are absent; a set deceased date is present.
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

    def call(parity_id, ref, fact, args)
      {
        parity_id: parity_id,
        ref: ref,
        method: SEEDING.fetch(fact).fetch(:method),
        args: args.freeze
      }.freeze
    end

    def patient_args(patient)
      {
        id: patient.name.delete_prefix(ParityPopulation::NAME_PREFIX).freeze,
        sex: patient.sex,
        dob: patient.dob,
        beneficiary: patient.beneficiary,
        community: patient.community
      }
    end

    def visit_args(parity_id, visit)
      {
        dfn: { ref: parity_id }.freeze,
        date: visit.fetch("date"),
        service_category: visit.fetch("service_category"),
        clinic: visit.fetch("clinic")
      }
    end
  end
end
