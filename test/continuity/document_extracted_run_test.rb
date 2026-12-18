# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "date"
require_relative "gpra_resources"

# rook#202 on the continuity path: a Run built from a National GPRA evaluation
# that held out unconfirmed document-extracted evidence cannot say who stayed
# or left, so it is unreadable ("could not determine"), never a silent drop
# and never a raise. Synthetic patients only.
class Rook::Continuity::DocumentExtractedRunTest < Minitest::Test
  include ContinuityGpraResources

  # Literals on purpose: the file must load before the constants exist.
  TAG_SYSTEM = "urn:lakeraven:source-channel"
  EXTRACTED_TAG = { "system" => TAG_SYSTEM, "code" => "document_extracted" }.freeze
  PARTICIPANT_TYPE = "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
  DOCS_SOURCE = "urn:lakeraven:source:site-docs"
  FHIR_SOURCE = "urn:lakeraven:source:site-fhir"

  def test_an_unconfirmed_extracted_observation_makes_the_run_unreadable
    run = build(primary_all(diabetic("pt-001", a1c: 6.5).reject { |r| r["resourceType"] == "Observation" }),
      extracted(lab("pt-001", value: 6.5)))

    assert_unreadable run
    assert_includes run.reason, "could not determine"
    assert_match(/(?<![\d.])1(?!\.?\d)/, run.reason, "the reason does not state the count")
  end

  def test_the_count_in_the_reason_is_the_number_of_excluded_resources
    run = build(primary(patient("pt-001")), primary(encounter("pt-001")),
      extracted(screening_procedure("pt-001")), extracted(condition("pt-001", code: "I10")))

    assert_unreadable run
    assert_includes run.reason, "could not determine"
    assert_match(/(?<![\d.])2(?!\.?\d)/, run.reason, "the reason does not state the count")
  end

  def test_an_unconfirmed_extracted_patient_makes_the_run_unreadable_without_raising
    resources = [ extracted(patient("pt-001")), primary(encounter("pt-001")), primary(screening_procedure("pt-001")) ]

    run = nil
    begin
      run = build(resources)
    rescue StandardError => error
      flunk "an unconfirmed extracted Patient raised #{error.class}: #{error.message}"
    end

    assert_unreadable run
    assert_includes run.reason, "could not determine"
    assert_match(/(?<![\d.])1(?!\.?\d)/, run.reason, "the reason does not state the count")
  end

  def test_an_unconfirmed_extracted_patient_beside_a_readable_one_still_makes_the_run_unreadable
    resources = [ primary(patient("pt-001")), primary(encounter("pt-001")),
                  extracted(patient("pt-002")), primary(encounter("pt-002")) ]

    run = build(resources)

    assert_unreadable run
    assert_includes run.reason, "could not determine"
  end

  def test_a_run_with_no_extracted_resources_is_unchanged
    resources = [ patient("pt-001"), encounter("pt-001"), screening_procedure("pt-001"), *diabetic("pt-002", a1c: 9.5) ]

    plain = build(resources)
    on_primary = build(primary_all(resources))

    assert plain.readable?, plain.reason
    assert on_primary.readable?, on_primary.reason
    assert_equal plain.to_h, on_primary.to_h
  end

  def test_a_confirmed_extracted_observation_keeps_the_run_readable
    resources = primary_all(diabetic("pt-001", a1c: 6.5).reject { |r| r["resourceType"] == "Observation" }) + [
      extracted(lab("pt-001", value: 6.5)), confirmation("Observation/lab-pt-001"), clinician
    ]

    run = build(resources)

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(GOOD, "numerator")
  end

  # rook#202 round 2: the extractor's own tagged Provenance is lineage, not
  # evidence, so it neither counts nor makes the run unreadable.
  def test_confirmed_evidence_beside_its_extraction_lineage_keeps_the_run_readable
    resources = primary_all(diabetic("pt-001", a1c: 6.5).reject { |r| r["resourceType"] == "Observation" }) + [
      extracted(lab("pt-001", value: 6.5)), extraction_lineage_for("Observation/lab-pt-001"),
      confirmation("Observation/lab-pt-001"), clinician
    ]

    run = build(resources)

    assert run.readable?, run.reason
    assert_equal %w[pt-001], run.population(GOOD, "numerator")
  end

  def test_an_unconfirmed_observation_beside_its_lineage_counts_once
    run = build(primary_all(diabetic("pt-001", a1c: 6.5).reject { |r| r["resourceType"] == "Observation" }),
      extracted(lab("pt-001", value: 6.5)), extraction_lineage_for("Observation/lab-pt-001"))

    assert_unreadable run
    assert_includes run.reason, "could not determine"
    assert_match(/(?<![\d.])1(?!\.?\d)/, run.reason, "the lineage Provenance was counted as excluded evidence")
  end

  private

  def primary(resource)
    resource.merge("meta" => { "source" => FHIR_SOURCE })
  end

  def primary_all(resources)
    resources.map { |r| primary(r) }
  end

  def extracted(resource)
    resource.merge("meta" => { "source" => DOCS_SOURCE, "tag" => [ EXTRACTED_TAG.dup ] })
  end

  def extraction_lineage_for(target)
    extracted({
      "resourceType" => "Provenance",
      "id" => "prov-extract-#{target.split('/').last}",
      "target" => [ { "reference" => target } ],
      "recorded" => "2025-10-01T12:00:00Z",
      "agent" => [ { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => "assembler" } ] },
                     "who" => { "reference" => "Device/synthetic-extractor" } } ]
    })
  end

  def clinician
    primary({ "resourceType" => "Practitioner", "id" => "example-clinician", "name" => [ { "text" => "EXAMPLE,CLINICIAN" } ] })
  end

  def confirmation(target)
    primary({
      "resourceType" => "Provenance",
      "id" => "prov-#{target.tr('/', '-')}",
      "target" => [ { "reference" => target } ],
      "recorded" => "2025-10-02T10:00:00Z",
      "agent" => [
        { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => "verifier" } ] },
          "who" => { "reference" => "Practitioner/example-clinician" } },
        { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => "assembler" } ] },
          "who" => { "reference" => "Device/synthetic-extractor" } }
      ]
    })
  end
end
