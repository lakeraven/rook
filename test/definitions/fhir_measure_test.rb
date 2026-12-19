# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# FHIR Measure projection (rook#236, ADR 0004): one FHIR R4 Measure per CRS topic and release,
# generated from the definitions YAML only, committed under definitions/ihs-crs/26.0/fhir/ and
# pinned by the release lock. No CQL Library exists, so no criteria expression is ever written:
# each population's criteria is plain text that references its clause. All data is synthetic or
# read from the committed definitions.
class DefinitionsFhirMeasureTest < Minitest::Test
  include DefinitionsTestHelpers

  FHIR_DIR = File.join(D::RELEASE_DIR, "fhir").freeze
  MEASURE_KEYS = %w[resourceType url version title status scoring relatedArtifact group].freeze
  POPULATION_KEYS = %w[extension code description criteria].freeze
  RELATED_ARTIFACT_KEYS = %w[type label display citation url].freeze
  SCORING_SYSTEM = "http://terminology.hl7.org/CodeSystem/measure-scoring"
  POPULATION_SYSTEM = "http://terminology.hl7.org/CodeSystem/measure-population"
  CLAUSE_ID_EXTENSION = "https://rook.lakeraven.com/fhir/StructureDefinition/definition-clause-id"
  CLAUSE_ID_SYSTEM = "https://rook.lakeraven.com/fhir/CodeSystem/definition-clause-id"
  GROUP_KEYS = %w[code population].freeze
  CANONICAL_BASE = "https://rook.lakeraven.com/fhir/Measure"
  GLYCEMIC = "diabetes-glycemic-control"
  PREVALENCE = "diabetes-prevalence"

  # --- helpers ------------------------------------------------------------

  def fhir_measure
    require_definitions_api!
    unless Rook::Definitions.const_defined?(:FhirMeasure, false)
      flunk "Rook::Definitions::FhirMeasure is not defined (rook#236 not built yet)"
    end
    Rook::Definitions::FhirMeasure
  end

  # Every YAML file of the committed release, as file name under <program>/<release>/ => text.
  def committed_documents
    names = D.files_under(D::RELEASE_DIR).select { |rel| rel.end_with?(".yaml") && !rel.include?("/") }
    assert names.size > 26, "definitions/#{D::RELEASE_REL}/ holds too few YAML files"
    names.to_h { |name| [ name, File.read(File.join(D::RELEASE_DIR, name), encoding: "UTF-8") ] }
  end

  def project(documents = committed_documents, status: "active")
    fhir_measure.project(program: D::PROGRAM, release: D::RELEASE, status: status, documents: documents)
  end

  def source = committed("#{D::RELEASE_REL}/source.yaml")

  def committed_measure_rels
    rels = D.files_under(FHIR_DIR)
    refute_empty rels, "definitions/#{D::RELEASE_REL}/fhir/ is not committed"
    rels
  end

  def committed_measure_bytes(slug)
    path = definitions_path(D.fhir_measure_rel(slug))
    assert File.file?(path), "definitions/#{D.fhir_measure_rel(slug)} is not committed"
    File.read(path, encoding: "UTF-8")
  end

  def committed_measure(slug) = JSON.parse(committed_measure_bytes(slug))

  def each_committed_measure
    slugs = D.topic_slugs
    assert_equal 26, slugs.size
    slugs.each { |slug| yield slug, committed_topic(slug), committed_measure(slug) }
  end

  # Every clause of a topic whose printed page counts for the citation.
  def page_clauses(topic)
    topic.fetch("denominators") + topic.fetch("numerators") + topic.fetch("definitions") +
      [ topic.fetch("national_reporting") ] + [ topic.fetch("target") ].compact +
      topic.fetch("patient_lists") + topic.fetch("notes")
  end

  def page_text(topic)
    pages = page_clauses(topic).map { |clause| clause.fetch("page") }
    assert pages.size.positive?, "#{topic['slug']} has no clauses"
    pages.min == pages.max ? "page #{pages.min}" : "pages #{pages.min}-#{pages.max}"
  end

  def clause_id(population)
    extension = Array(population["extension"]).find { |e| e["url"] == CLAUSE_ID_EXTENSION }
    assert extension, "population has no #{CLAUSE_ID_EXTENSION} extension: #{population.inspect}"
    extension.fetch("valueString")
  end

  def population_code(population) = population.dig("code", "coding", 0, "code")

  # Every key, at any depth, of a parsed JSON value.
  def deep_keys(node)
    case node
    when Hash then node.keys + node.values.flat_map { |value| deep_keys(value) }
    when Array then node.flat_map { |value| deep_keys(value) }
    else []
    end
  end

  def with_source(documents, text)
    documents.merge("source.yaml" => text)
  end

  def source_with_sha(sha)
    text = committed_documents.fetch("source.yaml")
    replaced = text.sub(/^pdf_sha256: "[^"]*"$/, "pdf_sha256: \"#{sha}\"")
    refute_equal text, replaced, "source.yaml has no pdf_sha256 line to replace"
    replaced
  end

  def assert_fails_closed(result, why)
    assert_empty result.files, "#{why}: no Measure may be produced without provenance"
    skipped = Array(result.skipped)
    D.topic_slugs.each do |slug|
      assert skipped.any? { |entry| entry.start_with?(slug) }, "#{why}: skipped must name #{slug}: #{skipped.inspect}"
    end
  end

  # --- committed files ----------------------------------------------------

  def test_one_committed_measure_per_topic_and_nothing_else
    rels = committed_measure_rels
    expected = D.topic_slugs.map { |slug| "#{slug}.json" }
    assert_equal 26, expected.size
    assert_equal expected.sort, rels.sort, "definitions/#{D::RELEASE_REL}/fhir/ holds exactly one Measure per topic"
  end

  def test_committed_measures_equal_a_fresh_projection_byte_for_byte
    result = project
    assert_equal D.topic_slugs.map { |slug| "fhir/#{slug}.json" }.sort, result.files.keys
    assert_equal result.files.keys.sort, result.files.keys, "files are sorted by key"
    assert_empty result.skipped, "the committed release projects every topic"
    D.topic_slugs.each do |slug|
      assert committed_measure_bytes(slug) == result.files.fetch("fhir/#{slug}.json"),
             "definitions/#{D.fhir_measure_rel(slug)} differs from a fresh projection: re-run bin/measure-definitions extract"
    end
  end

  def test_two_projections_give_identical_bytes
    first = project.files
    second = project.files
    assert_equal 26, first.size
    assert_equal first.keys, second.keys
    first.each { |rel, bytes| assert bytes == second.fetch(rel), "#{rel} differs between two projections" }
  end

  def test_each_file_is_pretty_json_with_a_trailing_newline
    D.topic_slugs.each do |slug|
      bytes = committed_measure_bytes(slug)
      assert_equal "#{JSON.pretty_generate(JSON.parse(bytes))}\n", bytes, "#{slug}.json is JSON.pretty_generate + newline"
    end
  end

  # --- what each Measure says ---------------------------------------------

  def test_measure_identity_version_title_status_and_scoring
    each_committed_measure do |slug, topic, measure|
      assert_equal MEASURE_KEYS, measure.keys, "#{slug}.json keys in order (no id, no library)"
      assert_equal "Measure", measure["resourceType"]
      assert_equal "#{CANONICAL_BASE}/#{D::PROGRAM}-#{slug}", measure["url"], "#{slug} canonical"
      assert_equal D::RELEASE, measure["version"], "#{slug} version"
      assert_equal topic.fetch("title"), measure["title"], "#{slug} title"
      assert_equal "active", measure["status"], "#{slug}: 26.0 is the newest pinned release"
      assert_equal({ "coding" => [ { "system" => SCORING_SYSTEM, "code" => "proportion" } ] }, measure["scoring"])
    end
  end

  def test_related_artifact_cites_the_pdf_with_its_sha256_section_and_pages
    src = source
    assert_match(/\A[0-9a-f]{64}\z/, src.fetch("pdf_sha256"))
    each_committed_measure do |slug, topic, measure|
      artifacts = measure.fetch("relatedArtifact")
      assert_equal 1, artifacts.size, "#{slug} cites exactly one artifact"
      artifact = artifacts.first
      assert_equal RELATED_ARTIFACT_KEYS, artifact.keys, "#{slug} relatedArtifact keys in order"
      assert_equal "citation", artifact["type"]
      assert_equal "#{D::PROGRAM} #{D::RELEASE} §#{topic.fetch('section')}", artifact["label"]
      assert_equal src.fetch("title"), artifact["display"]
      assert_equal src.fetch("url"), artifact["url"]
      citation = artifact.fetch("citation")
      [ src.fetch("title"), topic.fetch("section"), page_text(topic), "PDF sha256 #{src.fetch('pdf_sha256')}" ].each do |needle|
        assert_includes citation, needle, "#{slug} citation"
      end
    end
  end

  def test_citation_pages_for_known_topics
    glycemic = committed_measure(GLYCEMIC).fetch("relatedArtifact").first
    assert_equal "ihs-crs 26.0 §2.1.2", glycemic["label"]
    assert_includes glycemic["citation"], "pages 10-11"
    prevalence = committed_measure(PREVALENCE).fetch("relatedArtifact").first
    assert_includes prevalence["citation"], "page 9"
    refute_includes prevalence["citation"], "pages ", "a topic printed on one page cites a single page"
  end

  def test_one_group_per_numerator_with_every_denominator_and_that_numerator
    each_committed_measure do |slug, topic, measure|
      denominators = topic.fetch("denominators")
      numerators = topic.fetch("numerators")
      assert numerators.size.positive?, "#{slug} has no numerators"
      groups = measure.fetch("group")
      assert_equal numerators.size, groups.size, "#{slug}: one group per numerator"
      numerators.each_with_index do |numerator, i|
        assert_equal GROUP_KEYS, groups[i].keys, "#{slug} group #{i + 1} keys in order (code first)"
        assert_equal({ "coding" => [ { "system" => CLAUSE_ID_SYSTEM, "code" => numerator.fetch("id") } ] },
                     groups[i]["code"], "#{slug} group #{i + 1} code is its numerator clause id")
        populations = groups[i].fetch("population")
        expected = denominators + [ numerator ]
        assert_equal expected.map { |c| c.fetch("id") }, populations.map { |p| clause_id(p) }, "#{slug} group #{i + 1} clause ids"
        assert_equal ([ "denominator" ] * denominators.size) + [ "numerator" ], populations.map { |p| population_code(p) },
                     "#{slug} group #{i + 1} population codes"
        populations.zip(expected).each do |population, clause|
          assert_equal POPULATION_KEYS, population.keys, "#{clause['id']} population keys in order"
          assert_equal POPULATION_SYSTEM, population.dig("code", "coding", 0, "system")
          assert_equal clause.fetch("text"), population["description"], "#{clause['id']} description is the clause text"
          assert_equal({ "language" => "text/plain",
                         "reference" => "urn:rook:definitions:#{D::PROGRAM}:#{D::RELEASE}:#{clause.fetch('id')}" },
                       population["criteria"], "#{clause['id']} criteria")
        end
      end
    end
  end

  def test_no_invented_logic_no_expression_and_no_library
    each_committed_measure do |slug, _topic, measure|
      keys = deep_keys(measure)
      refute_includes keys, "expression", "#{slug}: no CQL Library exists, so no criteria expression"
      refute_includes keys, "library", "#{slug}: no Library is referenced"
    end
  end

  def test_each_measure_validates_against_fhir_r4
    require "fhir_models"
    each_committed_measure do |slug, _topic, measure|
      errors = FHIR::Measure.new(measure).validate
      assert_equal({}, errors, "#{slug}.json does not validate as an R4 Measure")
      criteria = measure.fetch("group").flat_map { |g| g.fetch("population") }.map { |p| p.fetch("criteria") }
      refute_empty criteria
      criteria.each do |c|
        assert c["expression"] || c["reference"], "#{slug}: exp-1, criteria needs an expression or a reference"
      end
    end
  end

  # --- generated from the YAML only --------------------------------------

  def test_altering_a_numerator_in_the_yaml_changes_only_that_description
    documents = committed_documents
    original_text = "Poor control: A1c greater (>) than 9."
    altered_text = "Synthetic altered numerator wording."
    yaml = documents.fetch("#{GLYCEMIC}.yaml")
    assert_includes yaml, "text: \"#{original_text}\""
    altered = documents.merge("#{GLYCEMIC}.yaml" => yaml.sub("text: \"#{original_text}\"", "text: \"#{altered_text}\""))

    before = project(documents).files
    after = project(altered).files
    assert_equal before.keys, after.keys
    rel = "fhir/#{GLYCEMIC}.json"
    (before.keys - [ rel ]).each { |other| assert before[other] == after[other], "#{other} must not change" }

    old_measure = JSON.parse(before.fetch(rel))
    new_measure = JSON.parse(after.fetch(rel))
    changed = []
    old_measure.fetch("group").each_with_index do |group, g|
      group.fetch("population").each_with_index do |population, p|
        other = new_measure.dig("group", g, "population", p)
        next if population == other

        changed << clause_id(population)
        assert_equal original_text, population["description"]
        assert_equal altered_text, other["description"]
        assert_equal population.except("description"), other.except("description")
      end
    end
    assert_equal [ "#{GLYCEMIC}#numerator-2" ], changed, "exactly the altered numerator's description changes"
    assert_equal old_measure.except("group"), new_measure.except("group")
  end

  def test_files_that_are_not_topics_are_ignored
    documents = committed_documents
    result = project(documents.except("populations.yaml", "index.yaml"))
    assert_equal project(documents).files, result.files, "populations.yaml and index.yaml do not shape a Measure"
  end

  # --- fail closed --------------------------------------------------------

  def test_without_source_yaml_no_measure_is_produced
    assert_fails_closed(project(committed_documents.except("source.yaml")), "no source.yaml")
  end

  def test_an_unparsable_source_yaml_produces_no_measure
    assert_fails_closed(project(with_source(committed_documents, "pdf_sha256: [unclosed\n")), "unparsable source.yaml")
  end

  def test_an_empty_pdf_sha256_produces_no_measure
    assert_fails_closed(project(with_source(committed_documents, source_with_sha(""))), "empty pdf_sha256")
  end

  def test_a_short_pdf_sha256_produces_no_measure
    assert_fails_closed(project(with_source(committed_documents, source_with_sha("a" * 63))), "63-character pdf_sha256")
  end

  def test_an_uppercase_pdf_sha256_produces_no_measure
    assert_fails_closed(project(with_source(committed_documents, source_with_sha("A" * 64))), "uppercase pdf_sha256")
  end

  # --- status, canonical, constants ---------------------------------------

  def test_status_for_the_newest_pinned_release_is_active
    assert_equal "active", fhir_measure.status_for("26.0", [ "26.0" ])
  end

  def test_status_for_an_older_release_is_retired
    assert_equal "retired", fhir_measure.status_for("25.0", [ "25.0", "26.0" ])
  end

  def test_status_for_a_release_newer_than_every_pinned_one_is_draft
    assert_equal "draft", fhir_measure.status_for("27.0", [ "26.0" ])
  end

  def test_status_with_nothing_pinned_is_draft
    assert_equal "draft", fhir_measure.status_for("26.0", [])
  end

  def test_status_compares_versions_not_strings
    assert_equal "retired", fhir_measure.status_for("9.0", [ "9.0", "10.0" ])
    assert_equal "active", fhir_measure.status_for("10.0", [ "9.0", "10.0" ])
  end

  def test_canonical_and_clause_id_extension
    assert_equal "#{CANONICAL_BASE}/ihs-crs-diabetes-glycemic-control", fhir_measure.canonical("ihs-crs", GLYCEMIC)
    require "rook/measure_result"
    assert_equal "#{Rook::MeasureResult::MEASURE_CANONICAL_BASE}/hrsa-uds-x", fhir_measure.canonical("hrsa-uds", "x")
    assert_equal CLAUSE_ID_EXTENSION, fhir_measure::CLAUSE_ID_EXTENSION
  end

  def test_clause_id_system
    assert fhir_measure.const_defined?(:CLAUSE_ID_SYSTEM, false), "FhirMeasure::CLAUSE_ID_SYSTEM is not defined"
    assert_equal CLAUSE_ID_SYSTEM, fhir_measure::CLAUSE_ID_SYSTEM
  end

  def test_glycemic_control_group_codes_name_its_numerators
    codes = committed_measure(GLYCEMIC).fetch("group").map { |group| group.dig("code", "coding", 0, "code") }
    assert_includes codes, "#{GLYCEMIC}#numerator-2"
    assert_includes codes, "#{GLYCEMIC}#numerator-4"
  end

  # --- wired into extract, the lock and check ------------------------------

  def test_a_fresh_build_includes_every_measure_and_the_lock_pins_them
    fhir_measure
    files = Rook::Definitions::Extract.build(program: D::PROGRAM, release: D::RELEASE)
    measure_rels = D.topic_slugs.map { |slug| D.fhir_measure_rel(slug) }
    assert_equal 26, measure_rels.size
    measure_rels.each do |rel|
      assert files.key?(rel), "Extract.build must include #{rel}"
      assert files.fetch(rel) == File.binread(definitions_path(rel)).force_encoding(Encoding::UTF_8),
             "#{rel} differs from the committed file"
    end
    built_lock = JSON.parse(files.fetch(D::LOCK_REL))
    committed_lock = committed(D::LOCK_REL)
    D.topic_slugs.each do |slug|
      key = "#{D::RELEASE}/fhir/#{slug}.json"
      assert built_lock["files"].key?(key), "the built lock must pin #{key}"
      assert_equal Digest::SHA256.hexdigest(files.fetch(D.fhir_measure_rel(slug)).b), built_lock["files"][key]
      assert_equal built_lock["files"][key], committed_lock["files"][key], "the committed lock must pin #{key}"
    end
  end

  def test_check_names_a_hand_edited_measure
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      rel = D.fhir_measure_rel(GLYCEMIC)
      path = File.join(root, rel)
      assert File.file?(path), "definitions/#{rel} is not committed"
      File.write(path, File.read(path, encoding: "UTF-8").sub("\"status\": \"active\"", "\"status\": \"draft\""))
      stdout, stderr, status = D.run_cli("check", D::PROGRAM, D::RELEASE, "--root", root)
      refute status.success?, "check must refuse a hand-edited Measure"
      assert_includes stdout + stderr, "fhir/#{GLYCEMIC}.json"
    end
  end
end
