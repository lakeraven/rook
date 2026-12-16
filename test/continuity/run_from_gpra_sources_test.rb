# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "rook/ingest"
require "date"

# rook#255 gate round 1: a continuity run built from a National GPRA
# evaluation reads supplemental facts only when it is told the feed sources.
# Run.from_gpra and GpraRunBuilder.build take sources: (default [], an Array
# of Rook::SourceDescriptor, validated as Rook::Crs::Population validates it)
# and pass it to NationalGpraReport. An Epic-style run, whose beneficiary class
# and GPRA community arrive only on the supplemental feed, is then readable;
# without sources: the same facts are not read and the run stays unreadable.
#
# Synthetic data only: invented ids (pt-cs-N) and source ids.
class Rook::Continuity::RunFromGpraSourcesTest < Minitest::Test
  T = Rook::Crs::Terminology
  Run = Rook::Continuity::Run
  Builder = Rook::Continuity::GpraRunBuilder

  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
  DEP18 = "Depression Screening 18+"
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"

  PRIMARY = Rook::SourceDescriptor.new(id: "synthetic-cs-fhir", platform: :epic, channel: :primary_fhir)
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "synthetic-cs-supplemental", platform: :epic, channel: :supplemental)
  SOURCES = [ PRIMARY, SUPPLEMENTAL ].freeze
  PID = "pt-cs-1"

  def test_run_from_gpra_reads_supplemental_facts_given_sources
    run = Run.from_gpra(resources: epic_resources, period: PERIOD, source: "epic-after",
                        patient_key: :resource_id, sources: SOURCES)

    assert run.readable?, run.reason.inspect
    assert_equal [ PID ], run.population(DEP18, "denominator")
    assert_equal true, run.patient_facts(PID).fetch("beneficiary_status")
  end

  def test_builder_reads_supplemental_facts_given_sources
    run = Builder.build(resources: epic_resources, period: PERIOD, source: "epic-after",
                        patient_key: :resource_id, sources: SOURCES)

    assert run.readable?, run.reason.inspect
    assert_equal [ PID ], run.population(DEP18, "denominator")
    assert_equal true, run.patient_facts(PID).fetch("beneficiary_status")
  end

  def test_without_sources_the_same_facts_are_not_read_and_the_run_is_unreadable
    [ {}, { sources: [] } ].each do |options|
      run = Run.from_gpra(resources: epic_resources, period: PERIOD, source: "epic-after",
                          patient_key: :resource_id, **options)

      refute run.readable?, options.inspect
      assert_kind_of String, run.reason
    end
  end

  def test_a_supplemental_fact_on_a_primary_channel_source_is_not_read
    primary_only = [ PRIMARY, Rook::SourceDescriptor.new(id: SUPPLEMENTAL.id, platform: :epic, channel: :primary_fhir) ]
    run = Run.from_gpra(resources: epic_resources, period: PERIOD, source: "epic-after",
                        patient_key: :resource_id, sources: primary_only)

    refute run.readable?
  end

  def test_an_extension_only_patient_is_unchanged_with_sources
    resources = Rook::Ingest.load(
      feed([ patient(PID, beneficiary: "01", community: true), encounter(PID) ], PRIMARY),
      feed([], SUPPLEMENTAL)
    )
    run = Run.from_gpra(resources: resources, period: PERIOD, source: "rpms-after",
                        patient_key: :resource_id, sources: SOURCES)

    assert run.readable?, run.reason.inspect
    assert_equal [ PID ], run.population(DEP18, "denominator")
  end

  def test_sources_is_validated_as_population_validates_it
    # The keyword must exist, so the raises below are about the value.
    Run.from_gpra(resources: epic_resources, period: PERIOD, source: "epic-after",
                  patient_key: :resource_id, sources: SOURCES)
    Builder.build(resources: epic_resources, period: PERIOD, source: "epic-after",
                  patient_key: :resource_id, sources: SOURCES)

    twin = Rook::SourceDescriptor.new(id: PRIMARY.id, platform: :epic, channel: :supplemental)
    [ [ "synthetic-cs-supplemental" ], [ PRIMARY, nil ], [ { id: "synthetic-cs-fhir" } ], PRIMARY,
      "synthetic-cs-fhir", [ PRIMARY, twin ] ].each do |bad|
      assert_raises(ArgumentError, bad.inspect) do
        Run.from_gpra(resources: epic_resources, period: PERIOD, source: "epic-after",
                      patient_key: :resource_id, sources: bad)
      end
      assert_raises(ArgumentError, bad.inspect) do
        Builder.build(resources: epic_resources, period: PERIOD, source: "epic-after",
                      patient_key: :resource_id, sources: bad)
      end
    end
  end

  private

  # A patient with no extensions on the primary feed; beneficiary class "01"
  # and GPRA community true only on the supplemental feed.
  def epic_resources
    Rook::Ingest.load(
      feed([ patient(PID), encounter(PID) ], PRIMARY),
      feed([ beneficiary_fact(PID, "01"), community_fact(PID, true) ], SUPPLEMENTAL)
    )
  end

  def feed(resources, source)
    Rook::Ingest::ResourceFeed.new(resources: resources, source: source)
  end

  def patient(id, beneficiary: nil, community: nil)
    extension = []
    extension << { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary } unless beneficiary.nil?
    extension << { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => community } unless community.nil?
    resource = { "resourceType" => "Patient", "id" => id, "gender" => "female", "birthDate" => "1980-05-05" }
    resource["extension"] = extension unless extension.empty?
    resource
  end

  def encounter(patient_id)
    {
      "resourceType" => "Encounter", "id" => "enc-#{patient_id}", "status" => "finished",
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
end
