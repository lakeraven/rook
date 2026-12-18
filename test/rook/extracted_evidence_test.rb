# frozen_string_literal: true

require "test_helper"

# rook#202: evidence extracted from a document counts only once a person
# confirms it through a FHIR Provenance verifier. Anything else fails closed:
# the resource is excluded and listed as "could not determine".
class Rook::ExtractedEvidenceTest < Minitest::Test
  # Literals on purpose: the file must load before the constants exist.
  TAG_SYSTEM = "urn:lakeraven:source-channel"
  EXTRACTED_TAG = { "system" => TAG_SYSTEM, "code" => "document_extracted" }.freeze
  PARTICIPANT_TYPE = "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
  DOCS_SOURCE = "urn:lakeraven:source:site-docs"
  FHIR_SOURCE = "urn:lakeraven:source:site-fhir"
  OTHER_DOCS_SOURCE = "urn:lakeraven:source:site-docs-archive"
  VERIFIER = "Practitioner/example-clinician"
  EXTRACTOR = "Device/synthetic-extractor"
  PATIENT_NAME = "ZZTEST,ALPHA"

  # -- document_extracted? ----------------------------------------------------

  def test_document_extracted_when_meta_tag_array_carries_the_coding
    assert evidence.document_extracted?(extracted(screening("obs-1")))
  end

  def test_document_extracted_reads_a_lone_hash_tag
    resource = screening("obs-1").merge("meta" => { "source" => DOCS_SOURCE, "tag" => EXTRACTED_TAG.dup })

    assert evidence.document_extracted?(resource)
  end

  def test_document_extracted_finds_the_coding_among_other_tags
    other = { "system" => "https://tags.example.test/workflow", "code" => "batch-7" }
    resource = screening("obs-1").merge("meta" => { "tag" => [ other, EXTRACTED_TAG.dup ] })

    assert evidence.document_extracted?(resource)
  end

  def test_not_document_extracted_without_the_coding
    refute evidence.document_extracted?(screening("obs-1"))
    refute evidence.document_extracted?(primary(screening("obs-2")))
    refute evidence.document_extracted?(screening("obs-3").merge("meta" => { "tag" => [] }))
    refute evidence.document_extracted?(
      screening("obs-4").merge("meta" => { "tag" => [ { "system" => TAG_SYSTEM, "code" => "primary_fhir" } ] })
    )
    refute evidence.document_extracted?(
      screening("obs-5").merge("meta" => { "tag" => [ { "system" => "urn:other", "code" => "document_extracted" } ] })
    )
  end

  def test_document_extracted_never_raises_on_malformed_meta
    [ nil, "meta", [], { "tag" => nil }, { "tag" => "document_extracted" }, { "tag" => [ nil, 1, "x" ] } ].each do |meta|
      resource = screening("obs-1").merge("meta" => meta)

      refute evidence.document_extracted?(resource), "malformed meta #{meta.inspect} read as extracted"
    end
  end

  # -- partition: identity ----------------------------------------------------

  def test_partition_with_no_tagged_resource_is_the_identity
    resources = [ patient, primary(screening("obs-1")), provenance(target: "Observation/obs-1"), screening("obs-2") ]

    result = evidence.partition(resources)

    assert_equal resources, result.counted
    resources.zip(result.counted).each { |given, counted| assert_same given, counted }
    assert_empty result.excluded
    assert_empty result.confirmed
  end

  def test_partition_of_an_empty_set
    result = evidence.partition([])

    assert_empty result.counted
    assert_empty result.excluded
    assert_empty result.confirmed
  end

  # -- partition: unconfirmed -------------------------------------------------

  def test_unconfirmed_extracted_resource_is_excluded_in_order
    before = primary(screening("obs-0"))
    tagged = extracted(screening("obs-1"))
    after = primary(screening("obs-2"))

    result = evidence.partition([ before, tagged, after ])

    assert_equal [ before, after ], result.counted
    assert_same before, result.counted.first
    assert_same after, result.counted.last
    assert_equal 1, result.excluded.size
    assert_empty result.confirmed
  end

  def test_excluded_entry_fields
    result = evidence.partition([ patient, extracted(screening("obs-1")) ])
    entry = result.excluded.first

    assert_equal "Observation", entry.resource_type
    assert_equal "obs-1", entry.id
    assert_equal "site-docs", entry.source_id
    assert_equal "could not determine", entry.status
    assert_kind_of String, entry.reason
    refute_empty entry.reason.strip
  end

  def test_excluded_entry_carries_no_demographics
    tagged_patient = extracted(patient)
    result = evidence.partition([ tagged_patient, extracted(screening("obs-1")) ])

    assert_equal %w[Patient Observation], result.excluded.map(&:resource_type)
    result.excluded.each do |entry|
      refute_includes entry.inspect, "ZZTEST"
      refute_includes entry.inspect, "1970-01-15"
      refute_includes entry.reason, "ZZTEST"
      refute entry.respond_to?(:name), "an excluded entry must not expose a name"
      refute entry.respond_to?(:birth_date), "an excluded entry must not expose a birth date"
    end
  end

  # -- partition: confirmed ---------------------------------------------------

  def test_confirmed_by_a_practitioner_verifier
    person = patient
    tagged = extracted(screening("obs-1"))
    confirmation = provenance(target: "Observation/obs-1")
    clinician = practitioner

    result = evidence.partition([ person, tagged, confirmation, clinician ])

    assert_equal [ person, tagged, confirmation, clinician ], result.counted
    assert_same tagged, result.counted[1]
    assert_empty result.excluded
    assert_equal 1, result.confirmed.size
  end

  def test_confirmed_entry_fields
    result = evidence.partition([ extracted(screening("obs-1")), provenance(target: "Observation/obs-1"), practitioner ])
    entry = result.confirmed.first

    assert_equal "Observation", entry.resource_type
    assert_equal "obs-1", entry.id
    assert_equal "site-docs", entry.source_id
    assert_equal "document_extracted", entry.channel
    assert_equal VERIFIER, entry.verifier
  end

  def test_confirmed_by_a_related_person_verifier
    result = evidence.partition([
      extracted(screening("obs-1")),
      provenance(target: "Observation/obs-1", verifier: { "reference" => "RelatedPerson/example-caregiver" }),
      related_person
    ])

    assert_empty result.excluded
    assert_equal "RelatedPerson/example-caregiver", result.confirmed.first.verifier
  end

  def test_confirmed_when_who_type_matches_the_reference
    result = evidence.partition([
      extracted(screening("obs-1")),
      provenance(target: "Observation/obs-1", verifier: { "reference" => VERIFIER, "type" => "Practitioner" }),
      practitioner
    ])

    assert_empty result.excluded
    assert_equal 1, result.confirmed.size
  end

  def test_confirmed_without_an_assembler_agent
    result = evidence.partition([ extracted(screening("obs-1")), provenance(target: "Observation/obs-1", assembler: nil),
                                  practitioner ])

    assert_empty result.excluded
    assert_equal 1, result.confirmed.size
  end

  def test_confirmed_when_one_of_several_targets_matches
    confirmation = provenance(target: "Observation/obs-1")
    confirmation["target"].unshift({ "reference" => "Observation/obs-other" })

    result = evidence.partition([ extracted(screening("obs-1")), confirmation, practitioner ])

    assert_empty result.excluded
  end

  def test_a_good_provenance_beside_a_bad_one_confirms
    bad = provenance(target: "Observation/obs-1", verifier: { "reference" => "Device/scanner-1" }, id: "prov-bad")
    good = provenance(target: "Observation/obs-1", id: "prov-good")

    result = evidence.partition([ extracted(screening("obs-1")), bad, good, practitioner ])

    assert_empty result.excluded
    assert_equal VERIFIER, result.confirmed.first.verifier
  end

  def test_each_tagged_resource_is_judged_on_its_own
    result = evidence.partition([
      extracted(screening("obs-1")), extracted(screening("obs-2")),
      provenance(target: "Observation/obs-1", id: "prov-1"), practitioner
    ])

    assert_equal [ "obs-1" ], result.confirmed.map(&:id)
    assert_equal [ "obs-2" ], result.excluded.map(&:id)
    assert_equal %w[obs-1 prov-1 example-clinician], result.counted.map { |r| r["id"] }
  end

  def test_untagged_resources_never_appear_in_confirmed
    result = evidence.partition([ primary(screening("obs-1")), provenance(target: "Observation/obs-1") ])

    assert_empty result.confirmed
  end

  # -- partition: everything else excludes -----------------------------------

  def test_excluded_without_any_provenance
    assert_excluded [ extracted(screening("obs-1")) ]
  end

  def test_excluded_when_the_provenance_has_no_verifier
    confirmation = provenance(target: "Observation/obs-1")
    confirmation["agent"] = [ agent("author", { "reference" => VERIFIER }) ]

    assert_excluded [ extracted(screening("obs-1")), confirmation ]
  end

  def test_excluded_when_the_verifier_is_not_a_person
    [ "Device/scanner-1", "Organization/example-org", "Patient/zztest-alpha", "Location/example-site" ].each do |who|
      assert_excluded [ extracted(screening("obs-1")),
                        provenance(target: "Observation/obs-1", verifier: { "reference" => who }) ], who
    end
  end

  def test_excluded_when_the_verifier_reference_is_blank_or_missing
    [ { "reference" => "" }, { "reference" => "   " }, { "reference" => nil }, {}, nil,
      { "display" => "EXAMPLE,CLINICIAN" } ].each do |who|
      assert_excluded [ extracted(screening("obs-1")),
                        provenance(target: "Observation/obs-1", verifier: who) ], who.inspect
    end
  end

  def test_excluded_when_the_verifier_reference_is_not_a_relative_person_reference
    [ "https://fhir.example.test/r4/Practitioner/example-clinician", "#verifier-1", "Practitioner/",
      "Practitioner", "Practitioner/bad id", "Practitioner/#{'a' * 65}", "practitioner/example-clinician",
      "Practitioner/example-clinician/_history/1", " Practitioner/example-clinician" ].each do |reference|
      assert_excluded [ extracted(screening("obs-1")),
                        provenance(target: "Observation/obs-1", verifier: { "reference" => reference }) ], reference
    end
  end

  def test_a_sixty_four_character_id_is_still_a_fhir_id
    reference = "Practitioner/#{'a' * 64}"
    result = evidence.partition([ extracted(screening("obs-1")),
                                  provenance(target: "Observation/obs-1", verifier: { "reference" => reference }),
                                  practitioner("a" * 64) ])

    assert_empty result.excluded
  end

  def test_excluded_when_who_type_disagrees_with_the_reference
    [ "Device", "RelatedPerson", "Patient", "" ].each do |type|
      assert_excluded [ extracted(screening("obs-1")),
                        provenance(target: "Observation/obs-1",
                          verifier: { "reference" => VERIFIER, "type" => type }) ], type
    end
  end

  def test_excluded_when_the_verifier_is_the_assembler
    assert_excluded [ extracted(screening("obs-1")),
                      provenance(target: "Observation/obs-1", assembler: { "reference" => VERIFIER }) ]
  end

  def test_excluded_when_the_provenance_is_itself_extracted
    assert_excluded [ extracted(screening("obs-1")), extracted(provenance(target: "Observation/obs-1")) ]
  end

  def test_an_extracted_provenance_is_lineage_and_cannot_confirm
    result = evidence.partition([ extracted(screening("obs-1")), extracted(provenance(target: "Observation/obs-1")) ])

    assert_equal %w[Observation], result.excluded.map(&:resource_type)
    assert_equal [ [ "Provenance", "prov-Observation-obs-1", "site-docs" ] ],
      result.lineage.map { |e| [ e.resource_type, e.id, e.source_id ] }
    assert_empty result.counted
  end

  def test_excluded_when_the_target_names_another_resource
    [ "Observation/obs-2", "Condition/obs-1", "Observation/obs-1-extra", "Observation/obs-",
      "https://fhir.example.test/r4/Observation/obs-1", "#obs-1", "obs-1", "Observation/obs-1/_history/1" ].each do |target|
      assert_excluded [ extracted(screening("obs-1")), provenance(target: target) ], target
    end
  end

  def test_excluded_when_the_verifier_type_coding_has_another_system
    confirmation = provenance(target: "Observation/obs-1")
    confirmation["agent"].first["type"]["coding"].first["system"] = "urn:other"

    assert_excluded [ extracted(screening("obs-1")), confirmation ]
  end

  # -- tightened rule (a): absence of data never verifies -------------------

  def test_excluded_when_the_verifier_names_a_practitioner_not_in_the_set
    assert_excluded [ extracted(screening("obs-1")),
                      provenance(target: "Observation/obs-1", verifier: { "reference" => "Practitioner/nobody" }) ]
  end

  def test_excluded_when_no_practitioner_resource_is_present_at_all
    assert_excluded [ extracted(screening("obs-1")), provenance(target: "Observation/obs-1") ], people: false
  end

  def test_excluded_when_the_related_person_is_not_in_the_set
    assert_excluded [ extracted(screening("obs-1")),
                      provenance(target: "Observation/obs-1", verifier: { "reference" => "RelatedPerson/nobody" }) ]
  end

  def test_excluded_when_the_verifier_resource_is_itself_extracted
    tagged_clinician = extracted(practitioner)
    result = evidence.partition([ extracted(screening("obs-1")), provenance(target: "Observation/obs-1"), tagged_clinician ])

    assert_equal %w[Observation Practitioner].sort, result.excluded.map(&:resource_type).sort
    assert_empty result.confirmed
    refute(result.counted.any? { |r| r["resourceType"] == "Observation" })
  end

  def test_excluded_when_the_resource_with_that_id_has_another_type
    caregiver_as_clinician = related_person("example-clinician")
    clinician_as_caregiver = practitioner("example-caregiver")

    assert_excluded [ extracted(screening("obs-1")), provenance(target: "Observation/obs-1"),
                      caregiver_as_clinician ], people: false
    assert_excluded [ extracted(screening("obs-1")),
                      provenance(target: "Observation/obs-1", verifier: { "reference" => "RelatedPerson/example-caregiver" }),
                      clinician_as_caregiver ], people: false
  end

  def test_excluded_when_only_a_patient_carries_the_verifier_id
    assert_excluded [ extracted(screening("obs-1")), provenance(target: "Observation/obs-1"),
                      patient.merge("id" => "example-clinician") ], people: false
  end

  def test_confirmed_when_the_verifier_resource_is_present_and_untagged
    result = evidence.partition([ extracted(screening("obs-1")), provenance(target: "Observation/obs-1"), primary(practitioner) ])

    assert_empty result.excluded
    assert_equal [ VERIFIER ], result.confirmed.map(&:verifier)
  end

  # -- tightened rule (b): the verifier is not the extractor -----------------

  def test_excluded_when_the_verifier_is_also_the_author
    confirmation = provenance(target: "Observation/obs-1")
    confirmation["agent"] << agent("author", { "reference" => VERIFIER })

    assert_excluded [ extracted(screening("obs-1")), confirmation ]
  end

  def test_excluded_when_the_verifier_is_any_other_agent_of_the_provenance
    [ "informant", "performer", "custodian", "enterer" ].each do |code|
      confirmation = provenance(target: "Observation/obs-1")
      confirmation["agent"] << agent(code, { "reference" => VERIFIER })

      assert_excluded [ extracted(screening("obs-1")), confirmation ], code
    end
  end

  def test_excluded_when_the_verifier_is_an_untyped_other_agent
    confirmation = provenance(target: "Observation/obs-1")
    confirmation["agent"] << { "who" => { "reference" => VERIFIER } }

    assert_excluded [ extracted(screening("obs-1")), confirmation ]
  end

  def test_excluded_when_the_assembler_reference_is_absolute_or_versioned
    [ "https://example.test/fhir/Practitioner/example-clinician",
      "Practitioner/example-clinician/_history/2",
      "https://example.test/fhir/Practitioner/example-clinician/_history/2" ].each do |reference|
      assert_excluded [ extracted(screening("obs-1")),
                        provenance(target: "Observation/obs-1", assembler: { "reference" => reference }) ], reference
    end
  end

  def test_excluded_when_the_author_reference_is_absolute_or_versioned
    [ "https://example.test/fhir/Practitioner/example-clinician",
      "Practitioner/example-clinician/_history/2" ].each do |reference|
      confirmation = provenance(target: "Observation/obs-1")
      confirmation["agent"] << agent("author", { "reference" => reference })

      assert_excluded [ extracted(screening("obs-1")), confirmation ], reference
    end
  end

  def test_an_absolute_reference_to_another_practitioner_does_not_block
    result = evidence.partition([
      extracted(screening("obs-1")), practitioner,
      provenance(target: "Observation/obs-1",
        assembler: { "reference" => "https://example.test/fhir/Practitioner/example-scribe/_history/2" })
    ])

    assert_empty result.excluded
    assert_equal 1, result.confirmed.size
  end

  def test_excluded_when_the_verifier_authored_the_extracting_provenance
    extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => VERIFIER }))
    confirmation = provenance(target: "Observation/obs-1", id: "prov-confirm")

    assert_excluded [ extracted(screening("obs-1")), confirmation, extraction ]
  end

  def test_excluded_when_the_extracting_provenance_names_the_verifier_as_author_by_absolute_reference
    extraction = extraction_provenance("Observation/obs-1",
      agent("author", { "reference" => "https://example.test/fhir/Practitioner/example-clinician" }))
    confirmation = provenance(target: "Observation/obs-1", id: "prov-confirm")

    assert_excluded [ extracted(screening("obs-1")), confirmation, extraction ]
  end

  def test_an_extracting_provenance_by_another_agent_does_not_block
    extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => EXTRACTOR }))
    confirmation = provenance(target: "Observation/obs-1", id: "prov-confirm")

    result = evidence.partition([ extracted(screening("obs-1")), confirmation, extraction, practitioner ])

    assert_equal [ "obs-1" ], result.confirmed.map(&:id)
    assert_empty result.excluded
    assert_equal [ "prov-extraction" ], result.lineage.map(&:id)
  end

  # Out of scope only when it neither targets the resource nor shares its
  # source, and every target is a well-formed reference to a resource in the
  # set (rook#202 round 2): then even the verifier as its operator does not block.
  def test_an_extracting_provenance_for_another_resource_does_not_block
    extraction = other_source_extraction([ { "reference" => "Observation/obs-2" } ],
      agent("assembler", { "reference" => VERIFIER }))
    confirmation = provenance(target: "Observation/obs-1", id: "prov-confirm")

    result = evidence.partition([ extracted(screening("obs-1")), primary(screening("obs-2")), confirmation, extraction,
                                  practitioner ])

    assert_equal [ "obs-1" ], result.confirmed.map(&:id)
  end

  # -- tightened rule (c): ambiguity -------------------------------------------

  def test_excluded_when_an_untagged_resource_shares_the_type_and_id
    tagged = extracted(screening("obs-1"))
    twin = primary(screening("obs-1"))

    result = evidence.partition([ tagged, twin, provenance(target: "Observation/obs-1"), practitioner ])

    assert_equal [ "obs-1" ], result.excluded.map(&:id)
    assert_empty result.confirmed
    refute(result.counted.any? { |r| r.equal?(tagged) }, "the ambiguous tagged resource is still counted")
    assert(result.counted.any? { |r| r.equal?(twin) }, "the untagged resource must still count")
  end

  def test_excluded_when_two_tagged_resources_share_the_type_and_id
    first = extracted(screening("obs-1"))
    second = extracted(screening("obs-1").merge("valueQuantity" => { "value" => 9 }))

    result = evidence.partition([ first, second, provenance(target: "Observation/obs-1"), practitioner ])

    assert_equal %w[obs-1 obs-1], result.excluded.map(&:id)
    assert_empty result.confirmed
    refute(result.counted.any? { |r| r.equal?(first) || r.equal?(second) })
  end

  def test_the_same_id_on_another_type_is_not_ambiguous
    result = evidence.partition([
      extracted(screening("obs-1")), primary(screening("obs-1").merge("resourceType" => "Condition")),
      provenance(target: "Observation/obs-1"), practitioner
    ])

    assert_empty result.excluded
    assert_equal [ "obs-1" ], result.confirmed.map(&:id)
  end

  # -- tightened rule (d): the document source cannot vouch for itself -------

  def test_excluded_when_the_provenance_shares_the_documents_source
    confirmation = provenance(target: "Observation/obs-1")
    confirmation["meta"] = { "source" => DOCS_SOURCE }

    assert_excluded [ extracted(screening("obs-1")), confirmation ]
  end

  def test_a_same_source_provenance_beside_a_good_one_still_confirms
    same_source = provenance(target: "Observation/obs-1", id: "prov-same")
    same_source["meta"] = { "source" => DOCS_SOURCE }

    result = evidence.partition([ extracted(screening("obs-1")), same_source,
                                  provenance(target: "Observation/obs-1", id: "prov-good"), practitioner ])

    assert_equal [ "obs-1" ], result.confirmed.map(&:id)
  end

  # -- the identity holds whatever untagged data looks like -----------------

  def test_partition_with_no_tagged_resource_is_the_identity_even_with_twins_and_shared_sources
    same_source = provenance(target: "Observation/obs-1", assembler: { "reference" => VERIFIER })
    same_source["meta"] = { "source" => DOCS_SOURCE }
    resources = [ primary(screening("obs-1")), primary(screening("obs-1")), same_source,
                  provenance(target: "Observation/obs-1", verifier: { "reference" => "Practitioner/nobody" }) ]

    result = evidence.partition(resources)

    resources.zip(result.counted).each { |given, counted| assert_same given, counted }
    assert_equal resources.size, result.counted.size
    assert_empty result.excluded
    assert_empty result.confirmed
  end

  # -- round 2, rule 1: the extractor cannot confirm, whatever its lineage shape --

  def test_excluded_when_the_extraction_target_is_a_lone_hash
    extraction = other_source_extraction({ "reference" => "Observation/obs-1" }, operator)

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_the_extraction_target_is_a_urn_uuid
    extraction = other_source_extraction([ { "reference" => "urn:uuid:0f3c2a7e-0000-4000-8000-000000000001" } ], operator)

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_the_extraction_target_has_only_an_identifier
    target = [ { "identifier" => { "system" => "https://example.test/synthetic/obs", "value" => "obs-1" } } ]
    extraction = other_source_extraction(target, operator)

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_one_extraction_target_is_not_a_literal_reference
    target = [ { "reference" => "Observation/obs-2" }, { "display" => "a screening" } ]
    extraction = other_source_extraction(target, operator)

    assert_excluded [ extracted(screening("obs-1")), primary(screening("obs-2")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_the_extraction_target_names_no_resource_in_the_set
    extraction = other_source_extraction([ { "reference" => "Observation/obs-missing" } ], operator)

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_the_extraction_target_reference_has_a_trailing_space
    extraction = other_source_extraction([ { "reference" => "Observation/obs-1 " } ], operator)

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_the_extraction_targets_the_source_document_from_the_same_source
    extraction = extraction_provenance("DocumentReference/d1", operator)

    assert_excluded [ extracted(screening("obs-1")), primary(document_reference("d1")), confirmation_by_verifier,
                      extraction ]
  end

  def test_excluded_when_the_operator_is_named_on_behalf_of_a_device_agent
    device = agent("assembler", { "reference" => EXTRACTOR }).merge("onBehalfOf" => { "reference" => VERIFIER })
    extraction = extraction_provenance("Observation/obs-1", device)

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_the_operator_is_named_on_behalf_of_by_absolute_reference
    device = agent("assembler", { "reference" => EXTRACTOR })
      .merge("onBehalfOf" => { "reference" => "https://example.test/fhir/Practitioner/example-clinician/_history/3" })
    extraction = other_source_extraction([ { "reference" => "Observation/obs-1" } ], device)

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_an_extraction_agent_has_no_reference_it_could_be_compared_by
    [ { "identifier" => { "system" => "https://example.test/synthetic/staff", "value" => "op-1" } },
      { "display" => "EXAMPLE,OPERATOR" }, {}, nil ].each do |who|
      extraction = extraction_provenance("Observation/obs-1", agent("assembler", who))

      assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ], who.inspect
    end
  end

  def test_excluded_when_an_out_of_scope_shaped_extraction_has_an_unnamed_agent_and_shares_the_source
    extraction = extraction_provenance("Observation/obs-2",
      agent("assembler", { "identifier" => { "system" => "https://example.test/synthetic/staff", "value" => "op-1" } }))

    assert_excluded [ extracted(screening("obs-1")), primary(screening("obs-2")), confirmation_by_verifier, extraction ]
  end

  def test_an_extraction_from_another_source_naming_other_resources_does_not_block
    extraction = other_source_extraction([ { "reference" => "Observation/obs-2" } ],
      agent("assembler", { "reference" => "Practitioner/example-scribe" }))

    result = evidence.partition([ extracted(screening("obs-1")), primary(screening("obs-2")), confirmation_by_verifier,
                                  extraction, practitioner ])

    assert_equal [ "obs-1" ], result.confirmed.map(&:id)
    assert_empty result.excluded
  end

  # -- round 2, rule 1: the verifier's own onBehalfOf ---------------------------

  def test_excluded_when_the_verifier_acts_on_behalf_of_a_device_or_organization
    [ "Device/scanner-1", "Organization/example-org", "Patient/zztest-alpha", "Location/example-site" ].each do |reference|
      assert_excluded [ extracted(screening("obs-1")), confirmation_on_behalf_of({ "reference" => reference }) ], reference
    end
  end

  def test_excluded_when_the_verifier_acts_on_behalf_of_the_extractor
    extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => "Practitioner/example-scribe" }))

    assert_excluded [ extracted(screening("obs-1")), practitioner("example-scribe"),
                      confirmation_on_behalf_of({ "reference" => "Practitioner/example-scribe" }), extraction ]
  end

  def test_excluded_when_the_verifier_acts_on_behalf_of_the_extractor_by_absolute_reference
    extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => "Practitioner/example-scribe" }))
    on_behalf_of = { "reference" => "https://example.test/fhir/Practitioner/example-scribe/_history/1" }

    assert_excluded [ extracted(screening("obs-1")), practitioner("example-scribe"),
                      confirmation_on_behalf_of(on_behalf_of), extraction ]
  end

  def test_confirmed_when_the_verifier_acts_on_behalf_of_another_practitioner
    result = evidence.partition([ extracted(screening("obs-1")), practitioner, practitioner("example-supervisor"),
                                  confirmation_on_behalf_of({ "reference" => "Practitioner/example-supervisor" }) ])

    assert_empty result.excluded
    assert_equal [ VERIFIER ], result.confirmed.map(&:verifier)
  end

  # -- round 2, rule 2: an ambiguous verifier does not confirm ------------------

  def test_excluded_when_a_tagged_and_an_untagged_resource_share_the_verifier_reference
    result = evidence.partition([ extracted(screening("obs-1")), confirmation_by_verifier, practitioner,
                                  extracted(practitioner) ])

    assert_includes result.excluded.map(&:resource_type), "Observation"
    assert_empty result.confirmed.select { |e| e.resource_type == "Observation" }
  end

  def test_excluded_when_two_untagged_resources_share_the_verifier_reference
    twin = practitioner.merge("name" => [ { "text" => "EXAMPLE,OTHER" } ])

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, twin ]
  end

  # -- round 2, rule 3: extraction Provenance is lineage, not evidence ---------

  def test_lineage_lists_each_tagged_provenance_and_nothing_else
    extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => EXTRACTOR }))
    result = evidence.partition([ extracted(screening("obs-1")), extracted(screening("obs-2")), extraction,
                                  confirmation_by_verifier, practitioner ])

    assert_equal 1, result.lineage.size
    entry = result.lineage.first
    assert_equal [ "Provenance", "prov-extraction", "site-docs" ], [ entry.resource_type, entry.id, entry.source_id ]
    refute(result.counted.any? { |r| r.equal?(extraction) }, "an extraction Provenance was counted")
    refute_includes result.excluded.map(&:resource_type), "Provenance"
    assert_equal [ "obs-2" ], result.excluded.map(&:id)
  end

  def test_lineage_entries_carry_only_type_id_and_source
    entry = evidence.partition([ extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => EXTRACTOR })) ])
      .lineage.first

    assert_equal %i[resource_type id source_id], entry.members
    assert_predicate entry, :frozen?
  end

  def test_an_unconfirmed_tagged_provenance_alone_is_lineage_only
    result = evidence.partition([ patient, extraction_provenance("Observation/obs-9", agent("assembler", { "reference" => EXTRACTOR })) ])

    assert_equal [ patient ], result.counted
    assert_empty result.excluded
    assert_empty result.confirmed
    assert_equal [ "prov-extraction" ], result.lineage.map(&:id)
  end

  def test_a_confirmed_tagged_provenance_is_still_lineage_not_counted
    extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => EXTRACTOR }))
    confirm_lineage = provenance(target: "Provenance/prov-extraction", id: "prov-confirm-lineage")

    result = evidence.partition([ extraction, confirm_lineage, practitioner ])

    refute(result.counted.any? { |r| r.equal?(extraction) })
    assert_empty result.excluded
    assert_equal [ "prov-extraction" ], result.lineage.map(&:id)
  end

  def test_lineage_is_a_frozen_array_and_empty_without_tags
    [ [], [ patient, primary(screening("obs-1")) ], [ extracted(screening("obs-1")) ] ].each do |resources|
      lineage = evidence.partition(resources).lineage

      assert_kind_of Array, lineage
      assert_predicate lineage, :frozen?
      assert_empty lineage
    end
  end

  # -- round 3, rule 1: an uncomparable extractor identity blocks confirmation ---

  def test_excluded_when_an_extraction_agent_acts_on_behalf_of_an_identifier_only
    device = agent("assembler", { "reference" => EXTRACTOR })
      .merge("onBehalfOf" => { "identifier" => { "system" => "https://example.test/synthetic/staff", "value" => "op-1" } })

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction_provenance("Observation/obs-1", device) ]
  end

  def test_excluded_when_an_extraction_agent_acts_on_behalf_of_a_urn_uuid
    device = agent("assembler", { "reference" => EXTRACTOR })
      .merge("onBehalfOf" => { "reference" => "urn:uuid:0f3c2a7e-0000-4000-8000-000000000002" })

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction_provenance("Observation/obs-1", device) ]
  end

  def test_excluded_when_an_extraction_agent_who_is_a_urn_uuid
    extraction = extraction_provenance("Observation/obs-1",
      agent("assembler", { "reference" => "urn:uuid:0f3c2a7e-0000-4000-8000-000000000003" }))

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_an_extraction_agent_who_is_a_contained_reference
    extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => "#op" }))

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_an_extraction_agent_who_has_a_trailing_slash
    extraction = extraction_provenance("Observation/obs-1",
      agent("assembler", { "reference" => "https://example.test/fhir/Practitioner/a/" }))

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_an_extraction_agent_who_carries_a_query_string
    extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => "Practitioner/a?_format=json" }))

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_excluded_when_an_extraction_agent_who_is_not_a_fhir_type_and_id
    [ "practitioner/example-scribe", "Practitioner/bad id", "Practitioner/#{'a' * 65}", "Practitioner/",
      "https://example.test/fhir/Practitioner/example-scribe/_history/" ].each do |reference|
      extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => reference }))

      assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ], reference
    end
  end

  def test_an_extraction_by_another_practitioner_named_absolutely_does_not_block
    [ "https://example.test/fhir/Practitioner/example-scribe",
      "https://example.test/fhir/Practitioner/example-scribe/_history/4" ].each do |reference|
      extraction = extraction_provenance("Observation/obs-1", agent("assembler", { "reference" => reference }))

      result = evidence.partition([ extracted(screening("obs-1")), confirmation_by_verifier, extraction, practitioner ])

      assert_equal [ "obs-1" ], result.confirmed.map(&:id), reference
      assert_empty result.excluded, reference
    end
  end

  # -- round 3, rule 2: the confirming Provenance's own agents ------------------

  def test_excluded_when_another_agent_of_the_confirmation_acts_on_behalf_of_the_verifier
    [ VERIFIER, "https://example.test/fhir/Practitioner/example-clinician/_history/2" ].each do |reference|
      confirmation = confirmation_by_verifier
      confirmation["agent"] << agent("author", { "reference" => EXTRACTOR }).merge("onBehalfOf" => { "reference" => reference })

      assert_excluded [ extracted(screening("obs-1")), confirmation ], reference
    end
  end

  def test_excluded_when_another_agent_of_the_confirmation_has_an_uncomparable_who
    [ { "identifier" => { "system" => "https://example.test/synthetic/staff", "value" => "op-1" } },
      { "display" => "EXAMPLE,OPERATOR" }, { "reference" => "urn:uuid:0f3c2a7e-0000-4000-8000-000000000004" },
      { "reference" => "#op" }, { "reference" => "https://example.test/fhir/Practitioner/a/" },
      { "reference" => "Practitioner/a?_format=json" } ].each do |who|
      confirmation = confirmation_by_verifier
      confirmation["agent"] << agent("author", who)

      assert_excluded [ extracted(screening("obs-1")), confirmation ], who.inspect
    end
  end

  def test_excluded_when_another_agent_of_the_confirmation_has_an_uncomparable_on_behalf_of
    [ { "identifier" => { "system" => "https://example.test/synthetic/staff", "value" => "op-1" } },
      { "display" => "EXAMPLE,OPERATOR" }, { "reference" => "urn:uuid:0f3c2a7e-0000-4000-8000-000000000005" },
      { "reference" => "#op" } ].each do |on_behalf_of|
      confirmation = confirmation_by_verifier
      confirmation["agent"].last["onBehalfOf"] = on_behalf_of

      assert_excluded [ extracted(screening("obs-1")), confirmation ], on_behalf_of.inspect
    end
  end

  def test_excluded_when_the_verifier_agent_is_also_coded_as_another_participant
    [ "author", "assembler" ].each do |code|
      confirmation = confirmation_by_verifier
      confirmation["agent"].first["type"]["coding"] << { "system" => PARTICIPANT_TYPE, "code" => code }

      assert_excluded [ extracted(screening("obs-1")), confirmation ], code
    end
  end

  def test_excluded_when_an_extraction_with_an_empty_target_list_names_the_verifier
    extraction = other_source_extraction([], operator)

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  def test_an_empty_target_extraction_with_an_uncomparable_agent_blocks
    extraction = other_source_extraction([], agent("assembler", { "display" => "EXAMPLE,OPERATOR" }))

    assert_excluded [ extracted(screening("obs-1")), confirmation_by_verifier, extraction ]
  end

  # -- round 3, rule 3: the verifier's onBehalfOf names a person on record -------

  def test_excluded_when_the_verifier_acts_on_behalf_of_a_practitioner_not_in_the_set
    assert_excluded [ extracted(screening("obs-1")), confirmation_on_behalf_of({ "reference" => "Practitioner/ghost" }) ]
  end

  def test_excluded_when_the_verifier_acts_on_behalf_of_a_related_person_not_in_the_set
    assert_excluded [ extracted(screening("obs-1")), confirmation_on_behalf_of({ "reference" => "RelatedPerson/ghost" }) ]
  end

  def test_excluded_when_the_verifier_acts_on_behalf_of_a_tagged_practitioner
    assert_excluded [ extracted(screening("obs-1")), extracted(practitioner("example-supervisor")),
                      confirmation_on_behalf_of({ "reference" => "Practitioner/example-supervisor" }) ]
  end

  def test_excluded_when_the_verifier_acts_on_behalf_of_an_ambiguous_practitioner
    twin = practitioner("example-supervisor").merge("name" => [ { "text" => "EXAMPLE,OTHER" } ])

    assert_excluded [ extracted(screening("obs-1")), practitioner("example-supervisor"), twin,
                      confirmation_on_behalf_of({ "reference" => "Practitioner/example-supervisor" }) ]
  end

  def test_confirmed_when_the_verifier_acts_on_behalf_of_a_related_person_on_record
    result = evidence.partition([ extracted(screening("obs-1")), practitioner, related_person,
                                  confirmation_on_behalf_of({ "reference" => "RelatedPerson/example-caregiver" }) ])

    assert_empty result.excluded
    assert_equal [ VERIFIER ], result.confirmed.map(&:verifier)
  end

  # -- partition: never raises -------------------------------------------------

  def test_malformed_provenance_shapes_do_not_confirm_and_do_not_raise
    malformed_provenances.each_with_index do |confirmation, index|
      result = evidence.partition([ extracted(screening("obs-1")), confirmation, practitioner ])

      assert_equal [ "obs-1" ], result.excluded.map(&:id), "malformed shape #{index} confirmed: #{confirmation.inspect}"
      assert_empty result.confirmed
    end
  end

  def test_malformed_tagged_resource_does_not_raise
    tagged = { "resourceType" => "Observation", "meta" => { "tag" => [ EXTRACTED_TAG.dup ] } }

    result = evidence.partition([ tagged ])

    assert_equal 1, result.excluded.size
    assert_nil result.excluded.first.source_id
    assert_equal "could not determine", result.excluded.first.status
  end

  private

  def evidence
    Rook::ExtractedEvidence
  end

  # The verifying people are present, so only the shape under test excludes.
  def assert_excluded(resources, label = nil, people: true)
    resources += [ practitioner, related_person ] if people
    result = evidence.partition(resources)
    tagged = resources.first

    assert_equal [ tagged["id"] ], result.excluded.select { |e| e.resource_type == "Observation" }.map(&:id),
      "expected the extracted resource to be excluded#{" (#{label})" if label}"
    refute(result.counted.any? { |r| r.equal?(tagged) }, "the excluded resource is still counted#{" (#{label})" if label}")
    assert_empty result.confirmed.select { |e| e.resource_type == "Observation" }
  end

  def practitioner(id = "example-clinician")
    { "resourceType" => "Practitioner", "id" => id, "name" => [ { "text" => "EXAMPLE,CLINICIAN" } ],
      "meta" => { "source" => FHIR_SOURCE } }
  end

  def related_person(id = "example-caregiver")
    { "resourceType" => "RelatedPerson", "id" => id, "patient" => { "reference" => "Patient/zztest-alpha" },
      "meta" => { "source" => FHIR_SOURCE } }
  end

  def patient
    {
      "resourceType" => "Patient",
      "id" => "zztest-alpha",
      "name" => [ { "text" => PATIENT_NAME } ],
      "birthDate" => "1970-01-15",
      "meta" => { "source" => FHIR_SOURCE }
    }
  end

  def screening(id)
    {
      "resourceType" => "Observation",
      "id" => id,
      "status" => "final",
      "code" => { "coding" => [ { "system" => "http://loinc.org", "code" => "44261-6" } ] },
      "subject" => { "reference" => "Patient/zztest-alpha" },
      "effectiveDateTime" => "2025-04-01"
    }
  end

  def primary(resource)
    resource.merge("meta" => { "source" => FHIR_SOURCE })
  end

  def extracted(resource)
    resource.merge("meta" => { "source" => DOCS_SOURCE, "tag" => [ EXTRACTED_TAG.dup ] })
  end

  def agent(code, who)
    entry = { "type" => { "coding" => [ { "system" => PARTICIPANT_TYPE, "code" => code } ] } }
    entry["who"] = who unless who.nil?
    entry
  end

  def provenance(target:, verifier: { "reference" => VERIFIER }, assembler: { "reference" => EXTRACTOR },
                 id: "prov-#{target.to_s.tr('/#:', '---')}")
    agents = [ agent("verifier", verifier) ]
    agents << agent("assembler", assembler) if assembler
    {
      "resourceType" => "Provenance",
      "id" => id,
      "target" => [ { "reference" => target } ],
      "recorded" => "2025-04-02T10:00:00Z",
      "agent" => agents,
      "meta" => { "source" => FHIR_SOURCE }
    }
  end

  # The document_extracted-tagged Provenance an extractor writes for +target+.
  def extraction_provenance(target, *agents)
    extracted(provenance(target: target, id: "prov-extraction").merge("agent" => agents))
  end

  # The Practitioner who both ran the extractor and signs the confirmation.
  def operator
    agent("assembler", { "reference" => VERIFIER })
  end

  def confirmation_by_verifier
    provenance(target: "Observation/obs-1", id: "prov-confirm")
  end

  def confirmation_on_behalf_of(on_behalf_of)
    confirmation = confirmation_by_verifier
    confirmation["agent"].first["onBehalfOf"] = on_behalf_of
    confirmation
  end

  # A tagged extraction Provenance from a documents source other than the
  # extracted resource's own, with +target+ as given (any shape).
  def other_source_extraction(target, *agents)
    extraction_provenance("Observation/obs-1", *agents).merge(
      "target" => target, "meta" => { "source" => OTHER_DOCS_SOURCE, "tag" => [ EXTRACTED_TAG.dup ] }
    )
  end

  def document_reference(id)
    { "resourceType" => "DocumentReference", "id" => id, "status" => "current",
      "subject" => { "reference" => "Patient/zztest-alpha" } }
  end

  def malformed_provenances
    base = -> { provenance(target: "Observation/obs-1") }
    [
      base.call.merge("agent" => nil),
      base.call.merge("agent" => "verifier"),
      base.call.merge("agent" => [ nil, 7, "verifier", [] ]),
      base.call.merge("agent" => [ { "type" => nil, "who" => { "reference" => VERIFIER } } ]),
      base.call.merge("agent" => [ { "type" => "verifier", "who" => { "reference" => VERIFIER } } ]),
      base.call.merge("agent" => [ { "type" => { "coding" => "verifier" }, "who" => { "reference" => VERIFIER } } ]),
      base.call.merge("agent" => [ { "type" => { "coding" => [ nil, "x" ] }, "who" => { "reference" => VERIFIER } } ]),
      base.call.merge("agent" => [ agent("verifier", VERIFIER) ]),
      base.call.merge("agent" => [ agent("verifier", { "reference" => 42 }) ]),
      base.call.merge("target" => nil),
      base.call.merge("target" => "Observation/obs-1"),
      base.call.merge("target" => [ nil, "Observation/obs-1", { "reference" => nil } ])
    ]
  end
end
