# frozen_string_literal: true

require "test_helper"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# rook#202: an extracted resource counts toward a CRS measure only once a
# person confirms it. A synthetic patient whose ONLY qualifying evidence is an
# unconfirmed extracted resource moves no numerator, denominator or
# exclusion; the confirmed variant does; the same resource on the primary
# FHIR channel counts exactly as before.
class DocumentExtractedPopulationTest < Minitest::Test
  F = DemoPatientFixture
  REPORT = Rook::Crs::NationalGpraReport
  PERIOD = F::PERIOD

  # Literals on purpose: the file must load before the constants exist.
  TAG_SYSTEM = "urn:lakeraven:source-channel"
  EXTRACTED_TAG = { "system" => TAG_SYSTEM, "code" => "document_extracted" }.freeze
  PARTICIPANT_TYPE = "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
  DOCS_SOURCE = "urn:lakeraven:source:site-docs"
  FHIR_SOURCE = "urn:lakeraven:source:site-fhir"
  VERIFIER = "Practitioner/example-clinician"
  PATIENT_NAME = "ZZTEST,ALPHA"

  DEPRESSION = "Depression Screening 18+"
  GLYCEMIC = "Diabetes: Glycemic Control"
  BP = "Controlling High Blood Pressure"

  # -- (a) numerator: CRS Depression Screening ----------------------------------

  def test_fixture_patient_without_screening_is_in_the_depression_denominator_only
    report = report_for(screening_patient)

    assert report.in_denominator?("P-EXT-NUM", DEPRESSION)
    refute report.in_numerator?("P-EXT-NUM", DEPRESSION)
  end

  def test_unconfirmed_extracted_screening_does_not_move_the_numerator
    report = report_for(screening_patient + [ extracted(screening_observation) ])

    assert report.in_denominator?("P-EXT-NUM", DEPRESSION)
    refute report.in_numerator?("P-EXT-NUM", DEPRESSION),
      "an unconfirmed extracted screening put the patient in the numerator"
    assert_equal results_of(report_for(screening_patient)), results_of(report)
  end

  def test_unconfirmed_extracted_screening_is_listed_as_could_not_determine
    report = report_for(screening_patient + [ extracted(screening_observation) ])

    entry = only(report.excluded_unconfirmed)
    assert_equal [ "Observation", "obs-ext-phq9", "site-docs", "could not determine" ],
      [ entry.resource_type, entry.id, entry.source_id, entry.status ]
    assert_empty report.confirmed_extracted
  end

  def test_unconfirmed_extracted_screening_marks_the_run_incomplete
    report = report_for(screening_patient + [ extracted(screening_observation) ])

    refute report.complete?, "the run must be incomplete"
    reasons = report.incomplete_reasons.select { |r| r.include?("could not determine") }
    assert_equal 1, reasons.size, "expected one could-not-determine reason: #{report.incomplete_reasons.inspect}"
    assert_match(/(?<![\d.])1(?!\.?\d)/, reasons.first)
    report.incomplete_reasons.each { |reason| refute_includes reason, "ZZTEST" }
  end

  def test_confirmed_extracted_screening_counts_in_the_numerator
    report = report_for(screening_patient + [ extracted(screening_observation), confirmation("Observation/obs-ext-phq9"), clinician ])

    assert report.in_numerator?("P-EXT-NUM", DEPRESSION)
    assert_empty report.excluded_unconfirmed
    assert report.complete?, "the run must be complete"
  end

  def test_confirmed_extracted_screening_names_channel_and_verifier
    report = report_for(screening_patient + [ extracted(screening_observation), confirmation("Observation/obs-ext-phq9"), clinician ])

    entry = only(report.confirmed_extracted)
    assert_equal [ "Observation", "obs-ext-phq9", "site-docs", "document_extracted", VERIFIER ],
      [ entry.resource_type, entry.id, entry.source_id, entry.channel, entry.verifier ]
  end

  def test_primary_screening_counts_exactly_as_before
    baseline = report_for(untagged(screening_patient + [ screening_observation ]))
    primary = report_for(screening_patient + [ primary(screening_observation) ])

    assert primary.in_numerator?("P-EXT-NUM", DEPRESSION)
    assert_equal baseline.memberships, primary.memberships
    assert_equal results_of(baseline), results_of(primary)
    assert_empty primary.excluded_unconfirmed
    assert_empty primary.confirmed_extracted
    assert primary.complete?, "the primary run must be complete"
    assert_empty primary.incomplete_reasons
  end

  # -- (b) denominator: User Pop Diabetic ------------------------------------------

  def test_fixture_patient_without_diabetes_evidence_is_outside_the_diabetes_denominator
    refute report_for(diabetes_patient).in_denominator?("P-EXT-DEN", GLYCEMIC)
  end

  def test_unconfirmed_extracted_diabetes_diagnosis_does_not_move_the_denominator
    report = report_for(diabetes_patient + [ extracted(diabetes_problem) ])

    refute report.in_denominator?("P-EXT-DEN", GLYCEMIC),
      "an unconfirmed extracted diagnosis put the patient in a denominator"
    assert_equal results_of(report_for(diabetes_patient)), results_of(report)
    assert_equal [ "cond-ext-dm" ], report.excluded_unconfirmed.map(&:id)
    refute report.complete?, "the run must be incomplete"
  end

  def test_confirmed_extracted_diabetes_diagnosis_counts_in_the_denominator
    report = report_for(diabetes_patient + [ extracted(diabetes_problem), confirmation("Condition/cond-ext-dm"), clinician ])

    assert report.in_denominator?("P-EXT-DEN", GLYCEMIC)
    assert_equal [ "cond-ext-dm" ], report.confirmed_extracted.map(&:id)
  end

  def test_primary_diabetes_diagnosis_counts_exactly_as_before
    baseline = report_for(untagged(diabetes_patient + [ diabetes_problem ]))
    primary = report_for(diabetes_patient + [ primary(diabetes_problem) ])

    assert primary.in_denominator?("P-EXT-DEN", GLYCEMIC)
    assert_equal baseline.memberships, primary.memberships
    assert_equal results_of(baseline), results_of(primary)
    assert_empty primary.excluded_unconfirmed
  end

  # -- (c) exclusion: ESRD ever leaves Controlling High Blood Pressure ------------

  def test_fixture_patient_without_esrd_is_in_the_bp_denominator
    assert report_for(bp_patient).in_denominator?("P-EXT-EXC", BP)
  end

  def test_unconfirmed_extracted_esrd_does_not_apply_the_exclusion
    report = report_for(bp_patient + [ extracted(esrd_diagnosis) ])

    assert report.in_denominator?("P-EXT-EXC", BP),
      "an unconfirmed extracted ESRD diagnosis excluded the patient"
    assert_equal results_of(report_for(bp_patient)), results_of(report)
    assert_equal [ "cond-ext-esrd" ], report.excluded_unconfirmed.map(&:id)
    refute report.complete?, "the run must be incomplete"
  end

  def test_confirmed_extracted_esrd_applies_the_exclusion
    report = report_for(bp_patient + [ extracted(esrd_diagnosis), confirmation("Condition/cond-ext-esrd"), clinician ])

    refute report.in_denominator?("P-EXT-EXC", BP)
    assert_equal [ "cond-ext-esrd" ], report.confirmed_extracted.map(&:id)
  end

  def test_primary_esrd_applies_the_exclusion_exactly_as_before
    baseline = report_for(untagged(bp_patient + [ esrd_diagnosis ]))
    primary = report_for(bp_patient + [ primary(esrd_diagnosis) ])

    refute primary.in_denominator?("P-EXT-EXC", BP)
    assert_equal baseline.memberships, primary.memberships
    assert_equal results_of(baseline), results_of(primary)
    assert_empty primary.excluded_unconfirmed
  end

  # -- Population ---------------------------------------------------------------------

  def test_population_builds_records_only_from_counted_resources
    population = Rook::Crs::Population.new(screening_patient + [ extracted(screening_observation) ])

    record = population.record("P-EXT-NUM")
    refute_includes record.observations.map { |o| o["id"] }, "obs-ext-phq9"
    assert_equal [ "obs-ext-phq9" ], population.excluded_unconfirmed.map(&:id)
    assert_empty population.confirmed_extracted
  end

  def test_population_keeps_confirmed_resources
    population = Rook::Crs::Population.new(
      screening_patient + [ extracted(screening_observation), confirmation("Observation/obs-ext-phq9"), clinician ]
    )

    assert_includes population.record("P-EXT-NUM").observations.map { |o| o["id"] }, "obs-ext-phq9"
    assert_empty population.excluded_unconfirmed
    assert_equal [ VERIFIER ], population.confirmed_extracted.map(&:verifier)
  end

  def test_population_without_extracted_resources_lists_nothing
    population = Rook::Crs::Population.new(screening_patient + [ primary(screening_observation) ])

    assert_empty population.excluded_unconfirmed
    assert_empty population.confirmed_extracted
  end

  # -- A confirmation needs the verifier on record --------------------------------

  def test_a_confirmation_whose_verifier_is_not_on_record_does_not_count
    report = report_for(screening_patient + [ extracted(screening_observation), confirmation("Observation/obs-ext-phq9") ])

    refute report.in_numerator?("P-EXT-NUM", DEPRESSION),
      "a verifier with no Practitioner resource confirmed the screening"
    assert_equal [ "obs-ext-phq9" ], report.excluded_unconfirmed.map(&:id)
    refute report.complete?, "the run must be incomplete"
  end

  # -- An excluded Patient holds out the resources that belong to it --------------

  def test_an_unconfirmed_extracted_patient_holds_out_its_resources
    resources = extracted_patient_set
    held_out = belonging_to(resources, "P-EXT-NUM")
    report = report_for(resources)

    assert_operator held_out, :>, 1, "fixture bug: the patient has too few resources to tell the counts apart"
    assert_equal [ "Patient" ], report.excluded_unconfirmed.map(&:resource_type)
    assert_equal held_out, report.held_out_with_unconfirmed_patients
    assert_kind_of Integer, report.held_out_with_unconfirmed_patients
    refute report.in_denominator?("P-EXT-NUM", DEPRESSION)
    refute report.complete?, "the run must be incomplete"
  end

  def test_the_reason_states_the_excluded_and_held_out_counts
    resources = extracted_patient_set
    held_out = belonging_to(resources, "P-EXT-NUM")
    report = report_for(resources)

    reasons = report.incomplete_reasons.select { |r| r.include?("could not determine") }
    assert_equal 1, reasons.size, "expected one could-not-determine reason: #{report.incomplete_reasons.inspect}"
    assert_match(/(?<![\d.])1(?!\.?\d)/, reasons.first, "the reason does not state the excluded count")
    assert_match(/(?<![\d.])#{held_out}(?!\.?\d)/, reasons.first, "the reason does not state the held-out count")
    report.incomplete_reasons.each { |reason| refute_includes reason, "ZZTEST" }
  end

  def test_the_held_out_count_reads_subject_beneficiary_and_patient_references
    resources = extracted_patient_set + [
      primary({ "resourceType" => "Coverage", "id" => "cov-ext", "beneficiary" => { "reference" => "Patient/P-EXT-NUM" } }),
      primary({ "resourceType" => "AllergyIntolerance", "id" => "allergy-ext",
                "patient" => { "reference" => "Patient/P-EXT-NUM" } })
    ]

    report = report_for(resources)

    assert_equal belonging_to(extracted_patient_set, "P-EXT-NUM") + 2, report.held_out_with_unconfirmed_patients
  end

  def test_resources_of_other_patients_are_not_held_out
    report = report_for(extracted_patient_set + bp_patient)

    assert_equal belonging_to(extracted_patient_set, "P-EXT-NUM"), report.held_out_with_unconfirmed_patients
    assert report.in_denominator?("P-EXT-EXC", BP)
  end

  def test_nothing_is_held_out_without_an_excluded_patient
    assert_equal 0, report_for(screening_patient + [ extracted(screening_observation) ]).held_out_with_unconfirmed_patients
    assert_equal 0, report_for(screening_patient).held_out_with_unconfirmed_patients
  end

  # -- Through the ingest seam ------------------------------------------------------

  def test_unconfirmed_screening_loaded_through_a_document_extracted_feed_does_not_count
    primary_source = Rook::SourceDescriptor.new(id: "site-fhir", platform: :rpms, channel: :primary_fhir)
    docs_source = Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)
    resources = Rook::Ingest.load(
      Rook::Ingest::ResourceFeed.new(resources: untagged(screening_patient), source: primary_source),
      Rook::Ingest::ResourceFeed.new(resources: [ screening_observation ], source: docs_source)
    )

    report = report_for(resources)

    refute report.in_numerator?("P-EXT-NUM", DEPRESSION)
    assert_equal [ "site-docs" ], report.excluded_unconfirmed.map(&:source_id)
  end

  def test_confirmed_screening_loaded_through_a_document_extracted_feed_counts
    primary_source = Rook::SourceDescriptor.new(id: "site-fhir", platform: :rpms, channel: :primary_fhir)
    docs_source = Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)
    resources = Rook::Ingest.load(
      Rook::Ingest::ResourceFeed.new(resources: untagged(screening_patient) + [ untagged_one(confirmation("Observation/obs-ext-phq9")),
                                                                 untagged_one(clinician) ],
        source: primary_source),
      Rook::Ingest::ResourceFeed.new(resources: [ screening_observation ], source: docs_source)
    )

    report = report_for(resources)

    assert report.in_numerator?("P-EXT-NUM", DEPRESSION)
    assert_equal [ "document_extracted" ], report.confirmed_extracted.map(&:channel)
  end

  # -- Round 2: an excluded resource is not also held out ---------------------------

  def test_an_excluded_resource_of_an_unconfirmed_patient_is_not_also_held_out
    resources = extracted_patient_set + [ extracted(screening_observation) ]
    untagged_children = resources.count { |r| !tagged?(r) && belonging_to([ r ], "P-EXT-NUM") == 1 }
    report = report_for(resources)

    assert_equal 5, untagged_children, "fixture bug: expected five untagged resources of the patient"
    assert_equal %w[Observation Patient], report.excluded_unconfirmed.map(&:resource_type).sort
    assert_equal 5, report.held_out_with_unconfirmed_patients
    assert_equal 5, Rook::Crs::Population.new(resources).held_out_with_unconfirmed_patients
    reasons = report.incomplete_reasons.select { |r| r.include?("could not determine") }
    assert_match(/(?<![\d.])2(?!\.?\d)/, reasons.first, "the reason does not state the excluded count")
    assert_match(/(?<![\d.])5(?!\.?\d)/, reasons.first, "the reason does not state the held-out count")
  end

  # -- Round 2: the extractor's own Provenance is lineage, not evidence --------------

  def test_population_exposes_the_extraction_lineage
    population = Rook::Crs::Population.new(confirmed_with_lineage)

    entry = only(population.extraction_lineage)
    assert_equal [ "Provenance", "prov-extract-obs-ext-phq9", "site-docs" ], [ entry.resource_type, entry.id, entry.source_id ]
    assert_empty population.excluded_unconfirmed
    assert_equal [ "obs-ext-phq9" ], population.confirmed_extracted.map(&:id)
  end

  def test_a_run_whose_only_tagged_resources_are_confirmed_evidence_and_its_lineage_is_complete
    report = report_for(confirmed_with_lineage)

    assert report.complete?, "the run must be complete: #{report.incomplete_reasons.inspect}"
    assert_empty report.incomplete_reasons
    assert_empty report.excluded_unconfirmed
    assert report.in_numerator?("P-EXT-NUM", DEPRESSION)
    assert_equal [ "prov-extract-obs-ext-phq9" ], report.extraction_lineage.map(&:id)
  end

  def test_lineage_is_empty_without_extracted_resources
    report = report_for(screening_patient + [ primary(screening_observation) ])

    assert_empty report.extraction_lineage
    assert_empty Rook::Crs::Population.new(screening_patient).extraction_lineage
  end

  def test_an_unconfirmed_screening_beside_its_lineage_counts_once_in_the_reason
    report = report_for(screening_patient + [ extracted(screening_observation), extraction_lineage_for("Observation/obs-ext-phq9") ])

    assert_equal [ "obs-ext-phq9" ], report.excluded_unconfirmed.map(&:id)
    assert_equal [ "prov-extract-obs-ext-phq9" ], report.extraction_lineage.map(&:id)
    reasons = report.incomplete_reasons.select { |r| r.include?("could not determine") }
    assert_match(/(?<![\d.])1(?!\.?\d)/, reasons.first)
  end

  def test_confirmed_screening_and_its_lineage_loaded_through_ingest_make_a_complete_run
    primary_source = Rook::SourceDescriptor.new(id: "site-fhir", platform: :rpms, channel: :primary_fhir)
    docs_source = Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)
    resources = Rook::Ingest.load(
      Rook::Ingest::ResourceFeed.new(
        resources: untagged(screening_patient) + [ untagged_one(clinician), untagged_one(confirmation("Observation/obs-ext-phq9")) ],
        source: primary_source
      ),
      Rook::Ingest::ResourceFeed.new(
        resources: [ screening_observation, untagged_one(extraction_lineage_for("Observation/obs-ext-phq9")) ],
        source: docs_source
      )
    )

    report = report_for(resources)

    assert report.in_numerator?("P-EXT-NUM", DEPRESSION)
    assert report.complete?, "the run must be complete: #{report.incomplete_reasons.inspect}"
    assert_empty report.excluded_unconfirmed
    assert_equal [ [ "obs-ext-phq9", VERIFIER ] ], report.confirmed_extracted.map { |e| [ e.id, e.verifier ] }
    assert_equal [ [ "Provenance", "prov-extract-obs-ext-phq9", "site-docs" ] ],
      report.extraction_lineage.map { |e| [ e.resource_type, e.id, e.source_id ] }
  end

  # -- Round 3: an extractor named by a urn:uuid cannot be ruled out ------------------

  def test_an_extraction_named_by_urn_uuid_loaded_through_ingest_blocks_the_confirmation
    resources = urn_uuid_extraction_through_ingest

    report = report_for(resources)

    refute report.in_numerator?("P-EXT-NUM", DEPRESSION),
      "a confirmation counted although the extractor could not be compared with the verifier"
    assert_equal [ [ "Observation", "obs-ext-phq9", "site-docs" ] ],
      report.excluded_unconfirmed.map { |e| [ e.resource_type, e.id, e.source_id ] }
    assert_empty report.confirmed_extracted
    refute report.complete?, "the run must be incomplete"
    assert_equal [ "prov-extract-obs-ext-phq9" ], report.extraction_lineage.map(&:id)
  end

  def test_population_over_a_urn_uuid_extraction_loaded_through_ingest_holds_the_screening_out
    population = Rook::Crs::Population.new(urn_uuid_extraction_through_ingest)

    refute_includes population.record("P-EXT-NUM").observations.map { |o| o["id"] }, "obs-ext-phq9"
    assert_equal [ "obs-ext-phq9" ], population.excluded_unconfirmed.map(&:id)
    assert_empty population.confirmed_extracted
  end

  private

  # A documents feed carrying the screening and its extraction Provenance,
  # whose only agent is named by a urn:uuid; a primary feed carrying the
  # patient, the verifier and a confirmation that would otherwise count.
  def urn_uuid_extraction_through_ingest
    lineage = untagged_one(extraction_lineage_for("Observation/obs-ext-phq9"))
    lineage["agent"].first["who"] = { "reference" => "urn:uuid:0f3c2a7e-0000-4000-8000-000000000010" }
    primary_source = Rook::SourceDescriptor.new(id: "site-fhir", platform: :rpms, channel: :primary_fhir)
    docs_source = Rook::SourceDescriptor.new(id: "site-docs", platform: :rpms, channel: :document_extracted)
    Rook::Ingest.load(
      Rook::Ingest::ResourceFeed.new(
        resources: untagged(screening_patient) + [ untagged_one(clinician), untagged_one(confirmation("Observation/obs-ext-phq9")) ],
        source: primary_source
      ),
      Rook::Ingest::ResourceFeed.new(resources: [ screening_observation, lineage ], source: docs_source)
    )
  end

  def report_for(resources)
    REPORT.new(resources: resources, period: PERIOD)
  end

  def results_of(report)
    report.results.map { |r| [ report.parity_label(r), r.denominator, r.numerator ] }
  end

  def only(list)
    assert_equal 1, list.size, "expected exactly one entry, got #{list.inspect}"
    list.first
  end

  # Meets the 18+ Depression Screening denominator; no screening.
  def screening_patient
    primary_all(F.qualifying_patient("P-EXT-NUM", name: PATIENT_NAME, demo: false))
  end

  # Two visits in the period and User Population, but no diabetes POV or
  # problem-list entry: the extracted problem entry is the only diabetes
  # evidence.
  def diabetes_patient
    primary_all(F.qualifying_patient("P-EXT-DEN", name: PATIENT_NAME, demo: false)
                 .reject { |r| r["id"].to_s.start_with?("pov-P-EXT-DEN-dm-") })
  end

  # Meets the Controlling High Blood Pressure denominator (I10 in the period).
  def bp_patient
    primary_all(F.qualifying_patient("P-EXT-EXC", name: PATIENT_NAME, demo: false))
  end

  def screening_observation
    {
      "resourceType" => "Observation",
      "id" => "obs-ext-phq9",
      "status" => "final",
      "code" => { "coding" => [ { "system" => "http://loinc.org", "code" => "44261-6" } ] },
      "valueQuantity" => { "value" => 4 },
      "subject" => { "reference" => "Patient/P-EXT-NUM" },
      "effectiveDateTime" => "2025-04-01"
    }
  end

  def diabetes_problem
    {
      "resourceType" => "Condition",
      "id" => "cond-ext-dm",
      "category" => [ { "coding" => [ { "system" => F::CONDITION_CATEGORY, "code" => "problem-list-item" } ] } ],
      "clinicalStatus" => { "coding" => [ { "code" => "active" } ] },
      "code" => { "coding" => [ { "system" => F::ICD10, "code" => "E11.9" } ] },
      "subject" => { "reference" => "Patient/P-EXT-DEN" },
      "onsetDateTime" => "2024-06-01"
    }
  end

  def esrd_diagnosis
    {
      "resourceType" => "Condition",
      "id" => "cond-ext-esrd",
      "category" => [ { "coding" => [ { "system" => F::CONDITION_CATEGORY, "code" => "encounter-diagnosis" } ] } ],
      "code" => { "coding" => [ { "system" => F::ICD10, "code" => "N18.6" } ] },
      "subject" => { "reference" => "Patient/P-EXT-EXC" },
      "recordedDate" => "2024-02-01"
    }
  end

  # The verifier on record: a Practitioner from the primary feed.
  def clinician
    primary({ "resourceType" => "Practitioner", "id" => "example-clinician", "name" => [ { "text" => "EXAMPLE,CLINICIAN" } ] })
  end

  # The screening patient with its Patient resource extracted from a document
  # and unconfirmed; everything else from the primary feed.
  def extracted_patient_set
    screening_patient.map { |r| r["resourceType"] == "Patient" ? extracted(r) : r }
  end

  def belonging_to(resources, patient_id)
    reference = "Patient/#{patient_id}"
    resources.count do |resource|
      %w[subject beneficiary patient].any? { |key| resource[key].is_a?(Hash) && resource[key]["reference"] == reference }
    end
  end

  def confirmation(target)
    {
      "resourceType" => "Provenance",
      "id" => "prov-#{target.tr('/', '-')}",
      "target" => [ { "reference" => target } ],
      "recorded" => "2025-04-02T10:00:00Z",
      "agent" => [
        { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => "verifier" } ] },
          "who" => { "reference" => VERIFIER } },
        { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => "assembler" } ] },
          "who" => { "reference" => "Device/synthetic-extractor" } }
      ],
      "meta" => { "source" => FHIR_SOURCE }
    }
  end

  # The extractor's own Provenance: tagged, from the documents source, with
  # the assembler Device as its only agent.
  def extraction_lineage_for(target)
    extracted({
      "resourceType" => "Provenance",
      "id" => "prov-extract-#{target.split('/').last}",
      "target" => [ { "reference" => target } ],
      "recorded" => "2025-04-01T12:00:00Z",
      "agent" => [ { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => "assembler" } ] },
                     "who" => { "reference" => "Device/synthetic-extractor" } } ]
    })
  end

  def confirmed_with_lineage
    screening_patient + [ extracted(screening_observation), extraction_lineage_for("Observation/obs-ext-phq9"),
                          confirmation("Observation/obs-ext-phq9"), clinician ]
  end

  def tagged?(resource)
    Array(resource.dig("meta", "tag")).include?(EXTRACTED_TAG)
  end

  def primary(resource)
    resource.merge("meta" => { "source" => FHIR_SOURCE })
  end

  def primary_all(resources)
    resources.map { |r| primary(r) }
  end

  def extracted(resource)
    resource.merge("meta" => { "source" => DOCS_SOURCE, "tag" => [ EXTRACTED_TAG.dup ] })
  end

  def untagged_one(resource)
    resource.except("meta")
  end

  def untagged(resources)
    resources.map { |r| untagged_one(r) }
  end
end
