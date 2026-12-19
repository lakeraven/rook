# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/ingest"
require_relative "site_profile_report_support"

# rook#255: Rook::Crs::Population reads beneficiary class, GPRA community and
# IHS clinic code from supplemental-fact Observations, but only from resources
# whose SourceDescriptor channel is :supplemental. Precedence and conflicts
# fail closed: a fact that is missing, conflicting or unreadable is "could not
# determine", never "not 01", never "not a resident" and never a default
# clinic, and the patient is held out and counted.
#
# Synthetic data only: invented patient ids (pt-sf-N) and source ids.
class PopulationSupplementalFactsTest < Minitest::Test
  include SiteProfileReportSupport

  T = Rook::Crs::Terminology
  REPORT = Rook::Crs::NationalGpraReport

  # The values are pinned here as literals so the builders below do not
  # depend on the constants this issue adds.
  SUPPLEMENTAL_FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
  BENEFICIARY_CLASS_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
  ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  OTHER_SYSTEM = "https://example.org/synthetic-site/other-code"
  OBS_CATEGORY = "http://terminology.hl7.org/CodeSystem/observation-category"

  PERIOD = (Date.new(2025, 1, 1)..Date.new(2025, 12, 31)).freeze
  VISIT_DATE = "2025-06-01"

  PRIMARY = Rook::SourceDescriptor.new(id: "synthetic-epic-fhir", platform: :epic, channel: :primary_fhir)
  SUPPLEMENTAL = Rook::SourceDescriptor.new(
    id: "synthetic-epic-supplemental", platform: :epic, channel: :supplemental
  )
  SUPPLEMENTAL_B = Rook::SourceDescriptor.new(
    id: "synthetic-epic-supplemental-b", platform: :epic, channel: :supplemental
  )
  EXTRACT = Rook::SourceDescriptor.new(id: "synthetic-epic-extract", platform: :epic, channel: :report_extract)
  SOURCES = [ PRIMARY, SUPPLEMENTAL ].freeze
  EXTENSION_SOURCE = "Patient.extension"
  ENCOUNTER_TYPE_SOURCE = "Encounter.type"
  FACT_NAMES = %w[beneficiary-class gpra-community clinic-code].freeze

  # -- terminology -------------------------------------------------------------

  def test_terminology_carries_the_supplemental_fact_and_beneficiary_class_systems
    assert_equal SUPPLEMENTAL_FACT_SYSTEM, T::SUPPLEMENTAL_FACT_SYSTEM
    assert_equal BENEFICIARY_CLASS_SYSTEM, T::BENEFICIARY_CLASS_SYSTEM
  end

  # -- sources: ----------------------------------------------------------------

  def test_one_argument_population_still_builds_an_extension_only_patient
    population = Rook::Crs::Population.new(
      [ patient("pt-sf-1", beneficiary: "01", community: true), encounter("pt-sf-1") ]
    )
    record = population.record("pt-sf-1")

    assert_equal "01", record.beneficiary_class
    assert record.gpra_community?
    assert record.user_population?(PERIOD)
    refute record.undetermined?
  end

  def test_sources_must_be_an_array_of_source_descriptors
    Rook::Crs::Population.new([], sources: [ PRIMARY, SUPPLEMENTAL ]) # the keyword must exist

    [ [ "synthetic-epic-supplemental" ], [ PRIMARY, nil ], [ { id: "synthetic-epic-fhir" } ], PRIMARY,
      "synthetic-epic-fhir" ].each do |bad|
      assert_raises(ArgumentError, bad.inspect) { Rook::Crs::Population.new([], sources: bad) }
    end
  end

  def test_two_sources_with_the_same_id_raise
    Rook::Crs::Population.new([], sources: [ PRIMARY ]) # the keyword must exist
    twin = Rook::SourceDescriptor.new(id: PRIMARY.id, platform: :epic, channel: :supplemental)

    assert_raises(ArgumentError) { Rook::Crs::Population.new([], sources: [ PRIMARY, twin ]) }
  end

  def test_report_passes_sources_through_to_the_population
    resources = load_feeds(
      primary: [ patient("pt-sf-1"), encounter("pt-sf-1") ],
      supplemental: [ beneficiary_fact("pt-sf-1", "01"), community_fact("pt-sf-1", true) ]
    )
    with_sources = REPORT.new(period: PERIOD, resources: resources, sources: SOURCES)
    without_sources = REPORT.new(period: PERIOD, resources: resources)

    assert_empty with_sources.undetermined_patients
    assert with_sources.in_denominator?("pt-sf-1", DEP18)
    assert_equal({ "beneficiary-class" => 0, "gpra-community" => 0, "clinic-code" => 0 },
                 with_sources.undetermined_fact_counts)
    assert_equal 0, with_sources.ignored_supplemental_facts

    # Without sources no fact is read: both are counted as ignored and the
    # patient could not be determined.
    assert_equal [ "pt-sf-1" ], without_sources.undetermined_patients
    assert_equal 2, without_sources.ignored_supplemental_facts
    refute without_sources.in_denominator?("pt-sf-1", DEP18)
  end

  def test_site_profile_report_passes_sources_through_to_the_population
    primary = gpra_diabetic("pt-sf-1", departments: MAPPED).map do |resource|
      resource["resourceType"] == "Patient" ? resource.except("extension") : resource
    end
    resources = load_feeds(
      primary: primary,
      supplemental: [ beneficiary_fact("pt-sf-1", "01"), community_fact("pt-sf-1", true) ]
    )
    application = fixture_profile.apply(resources)
    report = REPORT.new(period: PERIOD, site_profile: application, sources: SOURCES)

    assert_empty report.undetermined_patients
    assert report.in_denominator?("pt-sf-1", POOR)
    assert_equal 0, report.ignored_supplemental_facts
  end

  # -- supplemental facts admit a patient ---------------------------------------

  def test_supplemental_beneficiary_class_and_community_admit_a_patient
    record, population = record_for(
      primary: [ patient("pt-sf-1"), encounter("pt-sf-1") ],
      supplemental: [ beneficiary_fact("pt-sf-1", "01"), community_fact("pt-sf-1", true) ]
    )

    assert_determination record.fact_determination("beneficiary-class"), :determined, "01", [ SUPPLEMENTAL.id ]
    assert_determination record.fact_determination("gpra-community"), :determined, true, [ SUPPLEMENTAL.id ]
    assert_equal "01", record.beneficiary_class
    assert record.gpra_community?
    assert record.user_population?(PERIOD)
    refute record.undetermined?
    assert_equal 0, population.ignored_supplemental_facts
    assert_equal({ "beneficiary-class" => 0, "gpra-community" => 0, "clinic-code" => 0 },
                 population.undetermined_fact_counts)
  end

  def test_amended_and_corrected_facts_are_read
    %w[amended corrected].each do |status|
      record, = record_for(
        primary: [ patient("pt-sf-1"), encounter("pt-sf-1") ],
        supplemental: [ beneficiary_fact("pt-sf-1", "01", status: status),
                        community_fact("pt-sf-1", true, status: status) ]
      )

      assert_equal "01", record.beneficiary_class, status
      assert record.gpra_community?, status
      assert record.user_population?(PERIOD), status
    end
  end

  def test_a_supplemental_fact_coding_need_not_be_the_first_coding
    fact = beneficiary_fact("pt-sf-1", "01")
    fact["code"]["coding"].unshift({ "system" => OTHER_SYSTEM, "code" => "beneficiary" })
    record, = record_for(
      primary: [ patient("pt-sf-1"), encounter("pt-sf-1") ],
      supplemental: [ fact, community_fact("pt-sf-1", true) ]
    )

    assert_equal "01", record.beneficiary_class
  end

  # -- missing is unknown ------------------------------------------------------

  def test_a_missing_beneficiary_class_is_could_not_determine_not_non_beneficiary
    report = report_for(
      primary: [ patient("pt-sf-2"), encounter("pt-sf-2") ],
      supplemental: [ community_fact("pt-sf-2", true) ]
    )
    record = report.patient_records.find { |r| r.id == "pt-sf-2" }

    assert_determination record.fact_determination("beneficiary-class"), :missing, nil, []
    assert_nil record.beneficiary_class
    refute record.user_population?(PERIOD)
    assert record.undetermined?
    assert_equal [ "pt-sf-2" ], report.undetermined_patients
    assert_equal({ "beneficiary-class" => 1, "gpra-community" => 0, "clinic-code" => 0 },
                 report.undetermined_fact_counts)
    assert_in_no_population report, "pt-sf-2"
  end

  def test_a_known_non_beneficiary_class_is_out_not_undetermined
    report = report_for(
      primary: [ patient("pt-sf-2"), encounter("pt-sf-2") ],
      supplemental: [ beneficiary_fact("pt-sf-2", "04"), community_fact("pt-sf-2", true) ]
    )
    record = report.patient_records.find { |r| r.id == "pt-sf-2" }

    assert_determination record.fact_determination("beneficiary-class"), :determined, "04", [ SUPPLEMENTAL.id ]
    refute record.undetermined?
    refute record.user_population?(PERIOD)
    assert_empty report.undetermined_patients
    assert_equal 0, report.undetermined_fact_counts.fetch("beneficiary-class")
  end

  def test_a_missing_gpra_community_is_could_not_determine_not_non_resident
    report = report_for(
      primary: [ patient("pt-sf-3"), encounter("pt-sf-3") ],
      supplemental: [ beneficiary_fact("pt-sf-3", "01") ]
    )
    record = report.patient_records.find { |r| r.id == "pt-sf-3" }

    assert_determination record.fact_determination("gpra-community"), :missing, nil, []
    refute record.gpra_community?
    assert record.undetermined?
    assert_equal [ "pt-sf-3" ], report.undetermined_patients
    assert_equal({ "beneficiary-class" => 0, "gpra-community" => 1, "clinic-code" => 0 },
                 report.undetermined_fact_counts)
    assert_in_no_population report, "pt-sf-3"
  end

  def test_a_known_non_resident_is_out_not_undetermined
    record, = record_for(
      primary: [ patient("pt-sf-3"), encounter("pt-sf-3") ],
      supplemental: [ beneficiary_fact("pt-sf-3", "01"), community_fact("pt-sf-3", false) ]
    )

    assert_determination record.fact_determination("gpra-community"), :determined, false, [ SUPPLEMENTAL.id ]
    refute record.gpra_community?
    refute record.undetermined?
    refute record.user_population?(PERIOD)
  end

  def test_a_patient_with_neither_extension_nor_fact_is_held_out_and_counted_once_per_fact
    report = report_for(primary: [ patient("pt-sf-4"), encounter("pt-sf-4") ], supplemental: [])

    assert_equal [ "pt-sf-4" ], report.undetermined_patients
    assert_equal({ "beneficiary-class" => 1, "gpra-community" => 1, "clinic-code" => 0 },
                 report.undetermined_fact_counts)
  end

  # -- extension and fact ------------------------------------------------------

  def test_extension_and_fact_that_agree_are_used
    record, = record_for(
      primary: [ patient("pt-sf-1", beneficiary: "01", community: true), encounter("pt-sf-1") ],
      supplemental: [ beneficiary_fact("pt-sf-1", "01"), community_fact("pt-sf-1", true) ]
    )

    assert_determination record.fact_determination("beneficiary-class"), :determined, "01",
                         [ EXTENSION_SOURCE, SUPPLEMENTAL.id ]
    assert_determination record.fact_determination("gpra-community"), :determined, true,
                         [ EXTENSION_SOURCE, SUPPLEMENTAL.id ]
    assert record.user_population?(PERIOD)
    refute record.undetermined?
  end

  def test_extension_and_fact_that_disagree_on_beneficiary_class_are_a_conflict_naming_both
    report = report_for(
      primary: [ patient("pt-sf-3", beneficiary: "01", community: true), encounter("pt-sf-3") ],
      supplemental: [ beneficiary_fact("pt-sf-3", "04") ]
    )
    record = report.patient_records.find { |r| r.id == "pt-sf-3" }

    assert_determination record.fact_determination("beneficiary-class"), :conflict, nil,
                         [ EXTENSION_SOURCE, SUPPLEMENTAL.id ]
    assert_nil record.beneficiary_class
    refute record.user_population?(PERIOD)
    assert record.undetermined?
    assert_equal [ "pt-sf-3" ], report.undetermined_patients
    assert_equal 1, report.undetermined_fact_counts.fetch("beneficiary-class")
    assert_in_no_population report, "pt-sf-3"
  end

  def test_extension_and_fact_that_disagree_on_community_are_a_conflict
    record, population = record_for(
      primary: [ patient("pt-sf-3", beneficiary: "01", community: true), encounter("pt-sf-3") ],
      supplemental: [ community_fact("pt-sf-3", false) ]
    )

    assert_determination record.fact_determination("gpra-community"), :conflict, nil,
                         [ EXTENSION_SOURCE, SUPPLEMENTAL.id ]
    refute record.gpra_community?
    assert record.undetermined?
    assert_equal 1, population.undetermined_fact_counts.fetch("gpra-community")
  end

  def test_two_facts_that_disagree_are_a_conflict_naming_both_sources
    resources = Rook::Ingest.load(
      feed([ patient("pt-sf-5"), encounter("pt-sf-5") ], PRIMARY),
      feed([ beneficiary_fact("pt-sf-5", "01"), community_fact("pt-sf-5", true) ], SUPPLEMENTAL),
      feed([ beneficiary_fact("pt-sf-5", "04", id: "fact-b-pt-sf-5") ], SUPPLEMENTAL_B)
    )
    population = Rook::Crs::Population.new(resources, sources: [ PRIMARY, SUPPLEMENTAL, SUPPLEMENTAL_B ])
    record = population.record("pt-sf-5")

    assert_determination record.fact_determination("beneficiary-class"), :conflict, nil,
                         [ SUPPLEMENTAL.id, SUPPLEMENTAL_B.id ]
    assert record.undetermined?
    refute record.user_population?(PERIOD)
    assert_equal 1, population.undetermined_fact_counts.fetch("beneficiary-class")
  end

  def test_two_facts_that_disagree_in_one_feed_are_a_conflict
    record, = record_for(
      primary: [ patient("pt-sf-5"), encounter("pt-sf-5") ],
      supplemental: [ beneficiary_fact("pt-sf-5", "01"), beneficiary_fact("pt-sf-5", "04", id: "fact-2-pt-sf-5"),
                      community_fact("pt-sf-5", true) ]
    )

    determination = record.fact_determination("beneficiary-class")
    assert_equal :conflict, determination.status
    assert_nil determination.value
    assert_equal [ SUPPLEMENTAL.id ], determination.sources.uniq
    assert record.undetermined?
  end

  def test_two_facts_that_agree_are_used
    record, = record_for(
      primary: [ patient("pt-sf-5"), encounter("pt-sf-5") ],
      supplemental: [ beneficiary_fact("pt-sf-5", "01"), beneficiary_fact("pt-sf-5", "01", id: "fact-2-pt-sf-5"),
                      community_fact("pt-sf-5", true), community_fact("pt-sf-5", true, id: "gpra-2-pt-sf-5") ]
    )

    assert_equal :determined, record.fact_determination("beneficiary-class").status
    assert_equal "01", record.beneficiary_class
    assert record.user_population?(PERIOD)
    refute record.undetermined?
  end

  def test_two_beneficiary_extensions_that_disagree_are_a_conflict
    resource = patient("pt-sf-5", beneficiary: "01", community: true)
    resource["extension"] << { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => "04" }
    record, = record_for(primary: [ resource, encounter("pt-sf-5") ], supplemental: [])

    assert_equal :conflict, record.fact_determination("beneficiary-class").status
    assert record.undetermined?
  end

  # -- unreadable --------------------------------------------------------------

  def test_unreadable_values_are_not_determined
    unreadable_cases.each do |name, (primary, supplemental, fact_name)|
      record, = record_for(primary: primary, supplemental: supplemental)
      determination = record.fact_determination(fact_name)

      assert_equal :unreadable, determination.status, name
      assert_nil determination.value, name
      assert record.undetermined?, name
      refute record.user_population?(PERIOD), name
    end
  end

  def test_an_unreadable_fact_beside_a_readable_value_is_unreadable
    record, population = record_for(
      primary: [ patient("pt-sf-6", beneficiary: "01", community: true), encounter("pt-sf-6") ],
      supplemental: [ beneficiary_fact("pt-sf-6", "01", status: "preliminary") ]
    )

    assert_equal :unreadable, record.fact_determination("beneficiary-class").status
    assert_nil record.beneficiary_class
    assert record.undetermined?
    assert_equal 1, population.undetermined_fact_counts.fetch("beneficiary-class")
  end

  def test_a_fact_with_a_status_outside_the_read_set_is_unreadable
    [ "preliminary", "registered", "unknown", "FINAL", nil ].each do |status|
      fact = beneficiary_fact("pt-sf-6", "01", status: status)
      fact.delete("status") if status.nil?
      record, = record_for(
        primary: [ patient("pt-sf-6"), encounter("pt-sf-6") ],
        supplemental: [ fact, community_fact("pt-sf-6", true) ]
      )

      assert_equal :unreadable, record.fact_determination("beneficiary-class").status, status.inspect
      assert record.undetermined?, status.inspect
    end
  end

  # -- dropped -----------------------------------------------------------------

  def test_entered_in_error_and_cancelled_facts_are_dropped_as_if_absent
    %w[entered-in-error cancelled].each do |status|
      record, population = record_for(
        primary: [ patient("pt-sf-7", beneficiary: "01", community: true), encounter("pt-sf-7") ],
        supplemental: [ beneficiary_fact("pt-sf-7", "04", status: status) ]
      )

      assert_determination record.fact_determination("beneficiary-class"), :determined, "01",
                           [ EXTENSION_SOURCE ]
      refute record.undetermined?, status
      assert record.user_population?(PERIOD), status
      assert_equal 0, population.ignored_supplemental_facts, status
    end
  end

  def test_a_lone_entered_in_error_fact_leaves_the_fact_missing
    record, population = record_for(
      primary: [ patient("pt-sf-7"), encounter("pt-sf-7") ],
      supplemental: [ beneficiary_fact("pt-sf-7", "01", status: "entered-in-error"), community_fact("pt-sf-7", true) ]
    )

    assert_determination record.fact_determination("beneficiary-class"), :missing, nil, []
    assert record.undetermined?
    assert_equal 0, population.ignored_supplemental_facts
  end

  # -- wrong channel ------------------------------------------------------------

  def test_a_fact_on_the_primary_fhir_channel_is_ignored_and_counted
    record, population = record_for(
      primary: [ patient("pt-sf-8"), encounter("pt-sf-8"), beneficiary_fact("pt-sf-8", "01") ],
      supplemental: [ community_fact("pt-sf-8", true) ]
    )

    assert_determination record.fact_determination("beneficiary-class"), :missing, nil, []
    assert record.undetermined?
    assert_equal 1, population.ignored_supplemental_facts
  end

  def test_a_fact_on_the_report_extract_channel_is_ignored_and_counted
    resources = Rook::Ingest.load(
      feed([ patient("pt-sf-8"), encounter("pt-sf-8") ], PRIMARY),
      feed([ community_fact("pt-sf-8", true) ], SUPPLEMENTAL),
      feed([ beneficiary_fact("pt-sf-8", "01") ], EXTRACT)
    )
    population = Rook::Crs::Population.new(resources, sources: [ PRIMARY, SUPPLEMENTAL, EXTRACT ])

    assert_equal :missing, population.record("pt-sf-8").fact_determination("beneficiary-class").status
    assert_equal 1, population.ignored_supplemental_facts
  end

  def test_a_fact_with_no_meta_source_is_ignored_and_counted
    resources = load_feeds(primary: [ patient("pt-sf-8"), encounter("pt-sf-8") ],
                           supplemental: [ community_fact("pt-sf-8", true) ])
    resources << beneficiary_fact("pt-sf-8", "01")
    population = Rook::Crs::Population.new(resources, sources: SOURCES)

    assert_equal :missing, population.record("pt-sf-8").fact_determination("beneficiary-class").status
    assert_equal 1, population.ignored_supplemental_facts
  end

  def test_a_fact_from_a_source_id_not_in_sources_is_ignored_and_counted
    resources = load_feeds(primary: [ patient("pt-sf-8"), encounter("pt-sf-8") ],
                           supplemental: [ community_fact("pt-sf-8", true) ])
    stray = beneficiary_fact("pt-sf-8", "01")
    stray["meta"] = { "source" => "#{Rook::SourceDescriptor::URI_PREFIX}synthetic-unknown-supplemental" }
    resources << stray
    population = Rook::Crs::Population.new(resources, sources: SOURCES)

    assert_equal :missing, population.record("pt-sf-8").fact_determination("beneficiary-class").status
    assert_equal 1, population.ignored_supplemental_facts
  end

  def test_a_supplemental_feed_left_out_of_sources_is_not_read
    resources = load_feeds(
      primary: [ patient("pt-sf-8"), encounter("pt-sf-8") ],
      supplemental: [ beneficiary_fact("pt-sf-8", "01"), community_fact("pt-sf-8", true) ]
    )
    population = Rook::Crs::Population.new(resources, sources: [ PRIMARY ])

    assert population.record("pt-sf-8").undetermined?
    assert_equal 2, population.ignored_supplemental_facts
  end

  def test_a_fact_with_an_unknown_code_is_ignored_and_counted
    unknown = beneficiary_fact("pt-sf-9", "01")
    unknown["code"] = { "coding" => [ { "system" => SUPPLEMENTAL_FACT_SYSTEM, "code" => "housing-status" } ] }
    record, population = record_for(
      primary: [ patient("pt-sf-9", beneficiary: "01", community: true), encounter("pt-sf-9") ],
      supplemental: [ unknown ]
    )

    assert_equal 1, population.ignored_supplemental_facts
    assert_equal "01", record.beneficiary_class
    refute record.undetermined?
  end

  def test_a_report_exposes_the_ignored_count
    report = report_for(
      primary: [ patient("pt-sf-8"), encounter("pt-sf-8"), beneficiary_fact("pt-sf-8", "01") ],
      supplemental: [ community_fact("pt-sf-8", true) ]
    )

    assert_equal 1, report.ignored_supplemental_facts
    assert_equal [ "pt-sf-8" ], report.undetermined_patients
  end

  # -- clinic code ---------------------------------------------------------------

  def test_a_supplemental_clinic_fact_drives_the_bp_clinic_exclusion
    record, = record_for(
      primary: [ patient("pt-sf-10"), encounter("pt-sf-10", id: "enc-pt-sf-10"),
                 bp_observation("pt-sf-10", "enc-pt-sf-10") ],
      supplemental: [ *admitting_facts("pt-sf-10"), clinic_fact("pt-sf-10", "enc-pt-sf-10", "30") ]
    )

    assert_determination record.clinic_code_determination("enc-pt-sf-10"), :determined, "30", [ SUPPLEMENTAL.id ]
    assert_empty record.last_day_bps(PERIOD)
    refute record.undetermined?
  end

  def test_a_supplemental_clinic_fact_outside_the_excluded_clinics_keeps_the_reading
    record, = record_for(
      primary: [ patient("pt-sf-10"), encounter("pt-sf-10", id: "enc-pt-sf-10"),
                 bp_observation("pt-sf-10", "enc-pt-sf-10") ],
      supplemental: [ *admitting_facts("pt-sf-10"), clinic_fact("pt-sf-10", "enc-pt-sf-10", "01") ]
    )

    assert_equal 1, record.last_day_bps(PERIOD).size
  end

  def test_an_encounter_type_and_clinic_fact_that_agree_are_used
    record, = record_for(
      primary: [ patient("pt-sf-10"), encounter("pt-sf-10", id: "enc-pt-sf-10", clinic: "30"),
                 bp_observation("pt-sf-10", "enc-pt-sf-10") ],
      supplemental: [ *admitting_facts("pt-sf-10"), clinic_fact("pt-sf-10", "enc-pt-sf-10", "30") ]
    )

    assert_determination record.clinic_code_determination("enc-pt-sf-10"), :determined, "30",
                         [ ENCOUNTER_TYPE_SOURCE, SUPPLEMENTAL.id ]
    assert_empty record.last_day_bps(PERIOD)
    refute record.undetermined?
  end

  def test_an_encounter_type_and_clinic_fact_that_disagree_are_held_out_and_counted
    report = report_for(
      primary: [ patient("pt-sf-11"), encounter("pt-sf-11", id: "enc-pt-sf-11", clinic: "01") ],
      supplemental: [ *admitting_facts("pt-sf-11"), clinic_fact("pt-sf-11", "enc-pt-sf-11", "30") ]
    )
    record = report.patient_records.find { |r| r.id == "pt-sf-11" }

    assert_determination record.clinic_code_determination("enc-pt-sf-11"), :conflict, nil,
                         [ ENCOUNTER_TYPE_SOURCE, SUPPLEMENTAL.id ]
    assert record.undetermined?
    assert_equal [ "pt-sf-11" ], report.undetermined_patients
    assert_equal({ "beneficiary-class" => 0, "gpra-community" => 0, "clinic-code" => 1 },
                 report.undetermined_fact_counts)
    assert_in_no_population report, "pt-sf-11"
  end

  def test_two_clinic_facts_that_disagree_are_held_out
    record, population = record_for(
      primary: [ patient("pt-sf-11"), encounter("pt-sf-11", id: "enc-pt-sf-11") ],
      supplemental: [ *admitting_facts("pt-sf-11"), clinic_fact("pt-sf-11", "enc-pt-sf-11", "01"),
                      clinic_fact("pt-sf-11", "enc-pt-sf-11", "30", id: "clinic-2-pt-sf-11") ]
    )

    assert_equal :conflict, record.clinic_code_determination("enc-pt-sf-11").status
    assert record.undetermined?
    assert_equal 1, population.undetermined_fact_counts.fetch("clinic-code")
  end

  def test_clinic_conflicts_on_two_encounters_count_the_patient_once
    record, population = record_for(
      primary: [ patient("pt-sf-11"), encounter("pt-sf-11", id: "enc-a-pt-sf-11", clinic: "01"),
                 encounter("pt-sf-11", id: "enc-b-pt-sf-11", clinic: "01") ],
      supplemental: [ *admitting_facts("pt-sf-11"), clinic_fact("pt-sf-11", "enc-a-pt-sf-11", "30"),
                      clinic_fact("pt-sf-11", "enc-b-pt-sf-11", "44", id: "clinic-2-pt-sf-11") ]
    )

    assert record.undetermined?
    assert_equal 1, population.undetermined_fact_counts.fetch("clinic-code")
  end

  def test_an_unreadable_clinic_fact_is_held_out
    fact = clinic_fact("pt-sf-11", "enc-pt-sf-11", "30")
    fact["valueCodeableConcept"] = { "coding" => [ { "system" => OTHER_SYSTEM, "code" => "30" } ] }
    record, population = record_for(
      primary: [ patient("pt-sf-11"), encounter("pt-sf-11", id: "enc-pt-sf-11") ],
      supplemental: [ *admitting_facts("pt-sf-11"), fact ]
    )

    assert_equal :unreadable, record.clinic_code_determination("enc-pt-sf-11").status
    assert record.undetermined?
    assert_equal 1, population.undetermined_fact_counts.fetch("clinic-code")
  end

  def test_a_clinic_fact_naming_another_patients_encounter_is_held_out
    report = report_for(
      primary: [ patient("pt-sf-12"), encounter("pt-sf-12", id: "enc-pt-sf-12"),
                 patient("pt-sf-13"), encounter("pt-sf-13", id: "enc-pt-sf-13") ],
      supplemental: [ *admitting_facts("pt-sf-12"), *admitting_facts("pt-sf-13"),
                      clinic_fact("pt-sf-12", "enc-pt-sf-13", "30") ]
    )

    assert_equal [ "pt-sf-12" ], report.undetermined_patients
    assert_equal 1, report.undetermined_fact_counts.fetch("clinic-code")
    assert report.in_denominator?("pt-sf-13", DEP18)
  end

  def test_a_clinic_fact_naming_no_encounter_is_held_out
    record, = record_for(
      primary: [ patient("pt-sf-12"), encounter("pt-sf-12", id: "enc-pt-sf-12") ],
      supplemental: [ *admitting_facts("pt-sf-12"), clinic_fact("pt-sf-12", "enc-missing", "30") ]
    )

    assert record.undetermined?
  end

  def test_no_clinic_from_any_source_is_unchanged
    record, population = record_for(
      primary: [ patient("pt-sf-14"), encounter("pt-sf-14", id: "enc-pt-sf-14"),
                 bp_observation("pt-sf-14", "enc-pt-sf-14") ],
      supplemental: admitting_facts("pt-sf-14")
    )

    assert_determination record.clinic_code_determination("enc-pt-sf-14"), :missing, nil, []
    assert_equal 1, record.last_day_bps(PERIOD).size
    refute record.undetermined?
    assert_equal 0, population.undetermined_fact_counts.fetch("clinic-code")
  end

  # -- RPMS-style ------------------------------------------------------------------

  def test_an_rpms_style_extension_only_patient_is_unchanged
    record, population = record_for(
      primary: [ patient("pt-sf-15", beneficiary: "01", community: true),
                 encounter("pt-sf-15", id: "enc-pt-sf-15", clinic: "30"),
                 bp_observation("pt-sf-15", "enc-pt-sf-15") ],
      supplemental: []
    )

    assert_determination record.fact_determination("beneficiary-class"), :determined, "01", [ EXTENSION_SOURCE ]
    assert_determination record.fact_determination("gpra-community"), :determined, true, [ EXTENSION_SOURCE ]
    assert_determination record.clinic_code_determination("enc-pt-sf-15"), :determined, "30",
                         [ ENCOUNTER_TYPE_SOURCE ]
    assert record.user_population?(PERIOD)
    assert_empty record.last_day_bps(PERIOD)
    refute record.undetermined?
    assert_equal 0, population.ignored_supplemental_facts
    assert_equal({ "beneficiary-class" => 0, "gpra-community" => 0, "clinic-code" => 0 },
                 population.undetermined_fact_counts)
  end

  private

  def assert_determination(determination, status, value, sources)
    assert_equal status, determination.status, "status"
    if value.nil?
      assert_nil determination.value, "value"
    else
      assert_equal value, determination.value, "value"
    end
    assert_equal sources.sort, determination.sources.sort, "sources"
  end

  def assert_in_no_population(report, patient_id)
    report.memberships.each do |label, sets|
      refute_includes sets.fetch(:denominator), patient_id, "#{label} denominator"
      refute_includes sets.fetch(:numerator), patient_id, "#{label} numerator"
    end
  end

  def unreadable_cases
    {
      "beneficiary extension with an empty valueCode" => [
        [ patient("pt-sf-6", beneficiary: "", community: true), encounter("pt-sf-6") ], [], "beneficiary-class"
      ],
      "beneficiary extension with a non-String valueCode" => [
        [ patient("pt-sf-6", beneficiary: 1, community: true), encounter("pt-sf-6") ], [], "beneficiary-class"
      ],
      "gpra extension with a String valueBoolean" => [
        [ patient("pt-sf-6", beneficiary: "01", community: "true"), encounter("pt-sf-6") ], [], "gpra-community"
      ],
      "beneficiary fact coded in another system" => [
        [ patient("pt-sf-6"), encounter("pt-sf-6") ],
        [ beneficiary_fact("pt-sf-6", "01").merge(
          "valueCodeableConcept" => { "coding" => [ { "system" => OTHER_SYSTEM, "code" => "01" } ] }
        ), community_fact("pt-sf-6", true) ],
        "beneficiary-class"
      ],
      "beneficiary fact with an empty code" => [
        [ patient("pt-sf-6"), encounter("pt-sf-6") ],
        [ beneficiary_fact("pt-sf-6", ""), community_fact("pt-sf-6", true) ], "beneficiary-class"
      ],
      "beneficiary fact with no value" => [
        [ patient("pt-sf-6"), encounter("pt-sf-6") ],
        [ beneficiary_fact("pt-sf-6", "01").except("valueCodeableConcept"), community_fact("pt-sf-6", true) ],
        "beneficiary-class"
      ],
      "gpra fact with a String valueBoolean" => [
        [ patient("pt-sf-6"), encounter("pt-sf-6") ],
        [ beneficiary_fact("pt-sf-6", "01"), community_fact("pt-sf-6", "true") ], "gpra-community"
      ],
      "gpra fact with no valueBoolean" => [
        [ patient("pt-sf-6"), encounter("pt-sf-6") ],
        [ beneficiary_fact("pt-sf-6", "01"), community_fact("pt-sf-6", true).except("valueBoolean") ],
        "gpra-community"
      ],
      "beneficiary fact with status preliminary" => [
        [ patient("pt-sf-6"), encounter("pt-sf-6") ],
        [ beneficiary_fact("pt-sf-6", "01", status: "preliminary"), community_fact("pt-sf-6", true) ],
        "beneficiary-class"
      ]
    }
  end

  # -- builders ------------------------------------------------------------------

  def feed(resources, source)
    Rook::Ingest::ResourceFeed.new(resources: resources, source: source)
  end

  def load_feeds(primary:, supplemental:)
    Rook::Ingest.load(feed(primary, PRIMARY), feed(supplemental, SUPPLEMENTAL))
  end

  def record_for(primary:, supplemental:, sources: SOURCES)
    population = Rook::Crs::Population.new(load_feeds(primary: primary, supplemental: supplemental), sources: sources)
    patient_id = primary.find { |r| r["resourceType"] == "Patient" }.fetch("id")
    [ population.record(patient_id), population ]
  end

  def report_for(primary:, supplemental:)
    REPORT.new(period: PERIOD, resources: load_feeds(primary: primary, supplemental: supplemental), sources: SOURCES)
  end

  # A synthetic adult. Extensions only when +beneficiary+ / +community+ are given.
  def patient(id, beneficiary: nil, community: nil)
    extension = []
    extension << { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => beneficiary } unless beneficiary.nil?
    extension << { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => community } unless community.nil?
    resource = { "resourceType" => "Patient", "id" => id, "gender" => "female", "birthDate" => "1980-05-05" }
    resource["extension"] = extension unless extension.empty?
    resource
  end

  # A finished ambulatory visit in the period. +clinic+ adds an IHS clinic
  # coding on type.
  def encounter(patient_id, id: "enc-#{patient_id}", clinic: nil)
    resource = {
      "resourceType" => "Encounter", "id" => id, "status" => "finished",
      "class" => { "system" => ACT_CODE, "code" => "AMB" },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "period" => { "start" => VISIT_DATE }
    }
    resource["type"] = [ { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => clinic } ] } ] if clinic
    resource
  end

  def bp_observation(patient_id, encounter_id)
    {
      "resourceType" => "Observation", "id" => "bp-#{encounter_id}", "status" => "final",
      "code" => { "coding" => [ { "system" => T::LOINC, "code" => "85354-9" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "encounter" => { "reference" => "Encounter/#{encounter_id}" },
      "effectiveDateTime" => VISIT_DATE,
      "component" => [
        { "code" => { "coding" => [ { "system" => T::LOINC, "code" => "8480-6" } ] },
          "valueQuantity" => { "value" => 128 } },
        { "code" => { "coding" => [ { "system" => T::LOINC, "code" => "8462-4" } ] },
          "valueQuantity" => { "value" => 78 } }
      ]
    }
  end

  def fact(patient_id, code, value, id:, status:)
    {
      "resourceType" => "Observation", "id" => id, "status" => status,
      "category" => [ { "coding" => [ { "system" => OBS_CATEGORY, "code" => "social-history" } ] } ],
      "code" => { "coding" => [ { "system" => SUPPLEMENTAL_FACT_SYSTEM, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" }
    }.merge(value)
  end

  def beneficiary_fact(patient_id, code, id: "beneficiary-#{patient_id}", status: "final")
    value = { "valueCodeableConcept" => { "coding" => [ { "system" => BENEFICIARY_CLASS_SYSTEM, "code" => code } ] } }
    fact(patient_id, "beneficiary-class", value, id: id, status: status)
  end

  def community_fact(patient_id, value, id: "gpra-#{patient_id}", status: "final")
    fact(patient_id, "gpra-community", { "valueBoolean" => value }, id: id, status: status)
  end

  def clinic_fact(patient_id, encounter_id, code, id: "clinic-#{patient_id}", status: "final")
    value = {
      "encounter" => { "reference" => "Encounter/#{encounter_id}" },
      "valueCodeableConcept" => { "coding" => [ { "system" => T::CLINIC_CODE_SYSTEM, "code" => code } ] }
    }
    fact(patient_id, "clinic-code", value, id: id, status: status)
  end

  # Beneficiary 01 and GPRA community facts, so only the clinic code is in question.
  def admitting_facts(patient_id)
    [ beneficiary_fact(patient_id, "01"), community_fact(patient_id, true) ]
  end
end
