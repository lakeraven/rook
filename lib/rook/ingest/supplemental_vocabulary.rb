# frozen_string_literal: true

module Rook
  module Ingest
    # The code systems and attribute codes the supplemental registration file
    # (rook#157) is read and joined with. Kept apart from the join itself so
    # ReportMapping, TabularFeed and Rook::Crs::PatientRecord can name them
    # without loading the join (which needs TabularFeed). The join and its
    # result are in supplemental_join.rb.
    class SupplementalJoin
      # Observation.code system of a supplemental fact.
      FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
      # Value system of a beneficiary-class fact: the two-digit IHS
      # beneficiary classification.
      BENEFICIARY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
      # Value system of an eligibility-status fact (C, D, I, P).
      ELIGIBILITY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-eligibility-status"
      # Patient extension the join adds when no supplemental fact resolved to
      # that Patient. Rook::Crs holds such a patient out of every measure.
      UNDETERMINED_EXTENSION = "https://terminology.lakeraven.com/StructureDefinition/supplemental-undetermined"
      # Attribute name => fact code (Observation.code.coding.code).
      ATTRIBUTES = { beneficiary_class: "beneficiary-class", eligibility: "eligibility-status" }.freeze
      # Fact code => the value system its valueCodeableConcept must carry.
      VALUE_SYSTEMS = {
        "beneficiary-class" => BENEFICIARY_SYSTEM,
        "eligibility-status" => ELIGIBILITY_SYSTEM
      }.freeze
    end
  end
end
