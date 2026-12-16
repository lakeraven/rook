# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/ingest"

# rook#255 gate round 1: a supplemental fact attaches to a patient only when its
# subject.reference names a Patient. A reference to another resource type
# (relative Type/id, with or without /_history/<vid>, or an absolute URL ending
# in /Type/id) or a bare id with no type is ignored and counted in
# ignored_supplemental_facts (fail closed). A clinic-code fact whose
# encounter.reference does not name an Encounter holds the patient out under
# "clinic-code", as an unresolved encounter already does.
#
# Synthetic data only: invented ids (pt-rt-N, enc-rt-N) and source ids.
class PopulationSupplementalReferenceTypesTest < Minitest::Test
  T = Rook::Crs::Terminology
  PERIOD = (Date.new(2025, 1, 1)..Date.new(2025, 12, 31)).freeze
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  BASE_URL = "https://fhir.example.test/synthetic/r4"

  PRIMARY = Rook::SourceDescriptor.new(id: "synthetic-rt-fhir", platform: :epic, channel: :primary_fhir)
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "synthetic-rt-supplemental", platform: :epic, channel: :supplemental)
  SOURCES = [ PRIMARY, SUPPLEMENTAL ].freeze
  PID = "pt-rt-1"
  ENC = "enc-rt-1"

  NON_PATIENT_SUBJECTS = [
    "Practitioner/#{PID}",
    "Group/#{PID}",
    "Location/#{PID}",
    "Practitioner/#{PID}/_history/2",
    "#{BASE_URL}/Practitioner/#{PID}",
    "#{BASE_URL}/Group/#{PID}/_history/4",
    PID
  ].freeze

  PATIENT_SUBJECTS = [
    "Patient/#{PID}",
    "Patient/#{PID}/_history/3",
    "#{BASE_URL}/Patient/#{PID}"
  ].freeze

  # -- subject.reference -------------------------------------------------------

  # The patient's own extension says 01; a fact saying 04 would be a conflict
  # if it were attached. Ignored, the extension alone determines the class.
  def test_a_beneficiary_fact_whose_subject_is_not_a_patient_is_ignored_and_counted
    NON_PATIENT_SUBJECTS.each do |reference|
      population = population_for(
        primary: [ patient(PID, beneficiary: "01", community: true), encounter(PID) ],
        supplemental: [ with_subject(beneficiary_fact(PID, "04"), reference) ]
      )
      record = population.record(PID)

      assert_equal :determined, record.fact_determination("beneficiary-class").status, reference
      assert_equal "01", record.beneficiary_class, reference
      assert_equal 1, population.ignored_supplemental_facts, reference
      refute record.undetermined?, reference
    end
  end

  # With no extension, a fact that names another type never admits the patient:
  # the class is missing (could not determine), not "01".
  def test_a_fact_whose_subject_is_not_a_patient_never_admits_the_patient
    NON_PATIENT_SUBJECTS.each do |reference|
      population = population_for(
        primary: [ patient(PID), encounter(PID) ],
        supplemental: [ with_subject(beneficiary_fact(PID, "01"), reference),
                        with_subject(community_fact(PID, true), reference) ]
      )
      record = population.record(PID)

      assert_equal :missing, record.fact_determination("beneficiary-class").status, reference
      assert_equal :missing, record.fact_determination("gpra-community").status, reference
      refute record.user_population?(PERIOD), reference
      assert record.undetermined?, reference
      assert_equal 2, population.ignored_supplemental_facts, reference
    end
  end

  def test_a_report_counts_facts_whose_subject_is_not_a_patient
    report = Rook::Crs::NationalGpraReport.new(
      period: PERIOD,
      resources: load_feeds(
        primary: [ patient(PID, beneficiary: "01", community: true), encounter(PID) ],
        supplemental: [ with_subject(beneficiary_fact(PID, "04"), "Practitioner/#{PID}") ]
      ),
      sources: SOURCES
    )

    assert_equal 1, report.ignored_supplemental_facts
    assert_empty report.undetermined_patients
  end

  # Guard: a Patient reference in any of the accepted forms is read.
  def test_a_fact_whose_subject_names_the_patient_is_read
    PATIENT_SUBJECTS.each do |reference|
      population = population_for(
        primary: [ patient(PID), encounter(PID) ],
        supplemental: [ with_subject(beneficiary_fact(PID, "01"), reference),
                        with_subject(community_fact(PID, true), reference) ]
      )
      record = population.record(PID)

      assert_equal "01", record.beneficiary_class, reference
      assert record.gpra_community?, reference
      assert record.user_population?(PERIOD), reference
      assert_equal 0, population.ignored_supplemental_facts, reference
    end
  end

  # -- encounter.reference on a clinic-code fact ---------------------------------

  NON_ENCOUNTER_REFERENCES = [
    "Patient/#{ENC}",
    "Condition/#{ENC}",
    "Patient/#{ENC}/_history/2",
    "#{BASE_URL}/Observation/#{ENC}",
    ENC
  ].freeze

  ENCOUNTER_REFERENCES = [
    "Encounter/#{ENC}",
    "Encounter/#{ENC}/_history/2",
    "#{BASE_URL}/Encounter/#{ENC}"
  ].freeze

  def test_a_clinic_fact_whose_encounter_reference_is_not_an_encounter_holds_the_patient_out
    NON_ENCOUNTER_REFERENCES.each do |reference|
      population = population_for(
        primary: [ patient(PID), encounter(PID, id: ENC) ],
        supplemental: [ *admitting_facts(PID), with_encounter(clinic_fact(PID, ENC, "30"), reference) ]
      )
      record = population.record(PID)

      assert record.undetermined?, reference
      refute record.user_population?(PERIOD), reference
      assert_equal 1, population.undetermined_fact_counts.fetch("clinic-code"), reference
      assert_equal 0, population.undetermined_fact_counts.fetch("beneficiary-class"), reference
    end
  end

  # Guard: an Encounter reference in any accepted form attaches the clinic.
  def test_a_clinic_fact_whose_encounter_reference_names_the_encounter_is_read
    ENCOUNTER_REFERENCES.each do |reference|
      population = population_for(
        primary: [ patient(PID), encounter(PID, id: ENC) ],
        supplemental: [ *admitting_facts(PID), with_encounter(clinic_fact(PID, ENC, "30"), reference) ]
      )
      record = population.record(PID)

      assert_equal :determined, record.clinic_code_determination(ENC).status, reference
      assert_equal "30", record.clinic_code_determination(ENC).value, reference
      refute record.undetermined?, reference
    end
  end

  private

  def feed(resources, source)
    Rook::Ingest::ResourceFeed.new(resources: resources, source: source)
  end

  def load_feeds(primary:, supplemental:)
    Rook::Ingest.load(feed(primary, PRIMARY), feed(supplemental, SUPPLEMENTAL))
  end

  def population_for(primary:, supplemental:)
    Rook::Crs::Population.new(load_feeds(primary: primary, supplemental: supplemental), sources: SOURCES)
  end

  def patient(id, beneficiary: nil, community: nil)
    extension = []
    extension << { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary } unless beneficiary.nil?
    extension << { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => community } unless community.nil?
    resource = { "resourceType" => "Patient", "id" => id, "gender" => "female", "birthDate" => "1980-05-05" }
    resource["extension"] = extension unless extension.empty?
    resource
  end

  def encounter(patient_id, id: "enc-#{patient_id}")
    {
      "resourceType" => "Encounter", "id" => id, "status" => "finished",
      "class" => { "system" => ACT_CODE, "code" => "AMB" },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "period" => { "start" => "2025-06-01" }
    }
  end

  def fact(patient_id, code, value, id:)
    {
      "resourceType" => "Observation", "id" => id, "status" => "final",
      "code" => { "coding" => [ { "system" => T::SUPPLEMENTAL_FACT_SYSTEM, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }.merge(value)
  end

  def beneficiary_fact(patient_id, code)
    value = { "valueCodeableConcept" => { "coding" => [ { "system" => T::BENEFICIARY_CLASS_SYSTEM, "code" => code } ] } }
    fact(patient_id, "beneficiary-class", value, id: "beneficiary-#{patient_id}")
  end

  def community_fact(patient_id, value)
    fact(patient_id, "gpra-community", { "valueBoolean" => value }, id: "gpra-#{patient_id}")
  end

  def clinic_fact(patient_id, encounter_id, code)
    value = {
      "encounter" => { "reference" => "Encounter/#{encounter_id}" },
      "valueCodeableConcept" => { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => code } ] }
    }
    fact(patient_id, "clinic-code", value, id: "clinic-#{patient_id}")
  end

  def admitting_facts(patient_id)
    [ beneficiary_fact(patient_id, "01"), community_fact(patient_id, true) ]
  end

  def with_subject(resource, reference)
    resource.merge("subject" => { "reference" => reference })
  end

  def with_encounter(resource, reference)
    resource.merge("encounter" => { "reference" => reference })
  end
end
