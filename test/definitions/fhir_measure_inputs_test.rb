# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# FHIR Measure projection, round 1 (rook#236): the generator checks its inputs and leaves out,
# by name, every topic it cannot project faithfully; `check` and `extract` fail closed when a
# topic is left out; and the status Extract writes comes from FhirMeasure.status_for over the
# program's committed releases. All edits are synthetic, in memory or in a tmp copy.
class DefinitionsFhirMeasureInputsTest < Minitest::Test
  include DefinitionsTestHelpers

  PREVALENCE = "diabetes-prevalence"
  PAGE_LISTS = %w[denominators numerators definitions patient_lists notes].freeze

  # --- helpers ------------------------------------------------------------

  def fhir_measure
    require_definitions_api!
    unless Rook::Definitions.const_defined?(:FhirMeasure, false)
      flunk "Rook::Definitions::FhirMeasure is not defined (rook#236 not built yet)"
    end
    Rook::Definitions::FhirMeasure
  end

  def committed_documents
    names = D.files_under(D::RELEASE_DIR).select { |rel| rel.end_with?(".yaml") && !rel.include?("/") }
    assert names.size > 26, "definitions/#{D::RELEASE_REL}/ holds too few YAML files"
    names.to_h { |name| [ name, File.read(File.join(D::RELEASE_DIR, name), encoding: "UTF-8") ] }
  end

  # Projects, turning an exception into a failure: a bad input must be skipped by name, not raise.
  def project(documents)
    fhir_measure.project(program: D::PROGRAM, release: D::RELEASE, status: "active", documents: documents)
  rescue StandardError => e
    flunk "project raised #{e.class}: #{e.message}; a bad input must be named in skipped instead"
  end

  # The committed documents with one topic's YAML replaced by the block's edit of its parsed hash.
  def with_topic_edit(slug)
    documents = committed_documents
    name = "#{slug}.yaml"
    topic = YAML.safe_load(documents.fetch(name))
    yield topic
    documents.merge(name => YAML.dump(topic))
  end

  def skipped_naming(result, prefix)
    Array(result.skipped).select { |entry| entry.start_with?(prefix) }
  end

  # The topic is left out, named in skipped by `prefix`, and every other topic is still projected.
  def assert_left_out(result, slug, prefix: "#{slug}: ", why: nil)
    refute result.files.key?("fhir/#{slug}.json"), "#{why}: #{slug} must not be projected"
    refute_empty skipped_naming(result, prefix), "#{why}: skipped must name #{prefix.inspect}: #{result.skipped.inspect}"
    others = D.topic_slugs - [ slug ]
    assert_equal 25, others.size
    others.each { |other| assert result.files.key?("fhir/#{other}.json"), "#{why}: #{other} is still projected" }
  end

  def assert_every_topic_left_out(result, why)
    assert_empty result.files, "#{why}: no Measure may be produced"
    D.topic_slugs.each do |slug|
      refute_empty skipped_naming(result, "#{slug}: "), "#{why}: skipped must name #{slug}: #{result.skipped.inspect}"
    end
  end

  def strip_pages(topic)
    clauses = PAGE_LISTS.flat_map { |key| topic.fetch(key) } + [ topic.fetch("national_reporting"), topic["target"] ].compact
    assert clauses.size.positive?
    clauses.each { |clause| clause.delete("page") }
  end

  def source_with(key, value)
    text = committed_documents.fetch("source.yaml")
    replaced = text.sub(/^#{key}: "[^"]*"$/, "#{key}: \"#{value}\"")
    refute_equal text, replaced, "source.yaml has no #{key} line to replace"
    replaced
  end

  # --- 3. generator input checks ------------------------------------------

  def test_a_topic_yaml_that_does_not_parse_is_named_by_file
    documents = committed_documents.merge("#{PREVALENCE}.yaml" => "kind: \"topic\"\nslug: [unclosed\n")
    assert_left_out(project(documents), PREVALENCE, prefix: "#{PREVALENCE}.yaml: ", why: "unparsable topic")
  end

  def test_a_mapping_with_an_unknown_kind_is_named
    documents = with_topic_edit(PREVALENCE) { |topic| topic["kind"] = "topik" }
    result = project(documents)
    refute result.files.key?("fhir/#{PREVALENCE}.json"), "a document of unknown kind is not projected"
    named = skipped_naming(result, "#{PREVALENCE}: ") + skipped_naming(result, "#{PREVALENCE}.yaml: ")
    refute_empty named, "a document of kind topik is named, not silently ignored: #{result.skipped.inspect}"
    assert_equal 25, result.files.size
  end

  def test_a_topic_of_another_program_is_left_out
    documents = with_topic_edit(PREVALENCE) { |topic| topic["program"] = "synthetic-program" }
    assert_left_out(project(documents), PREVALENCE, why: "program mismatch")
  end

  def test_a_topic_of_another_release_is_left_out
    documents = with_topic_edit(PREVALENCE) { |topic| topic["release"] = "99.0" }
    assert_left_out(project(documents), PREVALENCE, why: "release mismatch")
  end

  def test_a_topic_without_numerators_is_left_out
    documents = with_topic_edit(PREVALENCE) { |topic| topic["numerators"] = [] }
    assert_left_out(project(documents), PREVALENCE, why: "no numerators")
  end

  def test_a_topic_without_denominators_is_left_out
    documents = with_topic_edit(PREVALENCE) { |topic| topic["denominators"] = [] }
    assert_left_out(project(documents), PREVALENCE, why: "no denominators")
  end

  def test_a_topic_without_any_page_is_left_out
    documents = with_topic_edit(PREVALENCE) { |topic| strip_pages(topic) }
    assert_left_out(project(documents), PREVALENCE, why: "no page")
  end

  def test_two_documents_with_one_slug_are_both_named_and_neither_projected
    documents = committed_documents
    copy = "#{PREVALENCE}-synthetic-copy.yaml"
    result = project(documents.merge(copy => documents.fetch("#{PREVALENCE}.yaml")))
    assert_left_out(result, PREVALENCE, why: "duplicate slug")
    named = Array(result.skipped).join("\n")
    assert_includes named, "#{PREVALENCE}.yaml", "both documents are named"
    assert_includes named, copy, "both documents are named"
  end

  def test_a_source_of_another_program_produces_no_measure
    documents = committed_documents.merge("source.yaml" => source_with("program", "synthetic-program"))
    assert_every_topic_left_out(project(documents), "source.yaml program mismatch")
  end

  def test_a_source_of_another_release_produces_no_measure
    documents = committed_documents.merge("source.yaml" => source_with("release", "99.0"))
    assert_every_topic_left_out(project(documents), "source.yaml release mismatch")
  end

  # --- 2. check and extract fail closed on skipped topics ------------------

  def write_invalid_sha(root)
    path = File.join(root, D::RELEASE_REL, "source.yaml")
    text = File.read(path, encoding: "UTF-8")
    replaced = text.sub(/^pdf_sha256: "[^"]*"$/, "pdf_sha256: \"#{'a' * 63}\"")
    refute_equal text, replaced, "source.yaml has no pdf_sha256 line to replace"
    File.write(path, replaced)
  end

  def assert_not_generated_lines(stderr)
    D.topic_slugs.each do |slug|
      assert_match(/^not generated: #{Regexp.escape(slug)}: /, stderr, "stderr must name #{slug}")
    end
  end

  def test_check_fails_and_names_every_topic_left_out
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      write_invalid_sha(root)
      _stdout, stderr, status = D.run_cli("check", D::PROGRAM, D::RELEASE, "--root", root)
      refute status.success?, "check must fail when a topic is left out of the projection"
      assert_not_generated_lines(stderr)
    end
  end

  def test_extract_writes_the_rest_names_every_topic_left_out_and_exits_1
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      write_invalid_sha(root)
      FileUtils.rm_rf(File.join(root, D::RELEASE_REL, "fhir"))
      topic_path = File.join(root, D.topic_rel(PREVALENCE))
      FileUtils.rm(topic_path)
      _stdout, stderr, status = D.run_cli("extract", D::PROGRAM, D::RELEASE, "--root", root)
      assert_equal 1, status.exitstatus, "extract exits 1 when a topic is left out: #{stderr}"
      assert_not_generated_lines(stderr)
      assert File.file?(topic_path), "extract still writes the rest"
      assert_empty Dir.glob(File.join(root, D::RELEASE_REL, "fhir", "*.json")), "no Measure without provenance"
    end
  end

  # --- 4. status wiring through Extract -------------------------------------

  def test_extract_status_comes_from_the_programs_committed_releases
    fhir_measure
    extract = Rook::Definitions::Extract
    layouts = extract.instance_variable_get(:@layouts)
    refute_nil layouts, "Extract keeps its registry in @layouts"
    saved = layouts.dup
    begin
      extract.register(program: D::PROGRAM, release: "99.0", layout: extract.layout_for(D::PROGRAM, D::RELEASE))
      assert_equal "retired", fhir_measure.status_for(D::RELEASE, extract.committed.select { |p, _| p == D::PROGRAM }.map(&:last))
      files = extract.build(program: D::PROGRAM, release: D::RELEASE)
      measures = D.topic_slugs.map { |slug| JSON.parse(files.fetch(D.fhir_measure_rel(slug))) }
      assert_equal 26, measures.size
      measures.each { |m| assert_equal "retired", m["status"], "#{m['url']}: 26.0 is no longer the newest committed release" }
    ensure
      layouts.replace(saved)
    end
    assert_equal "active", JSON.parse(extract.build(program: D::PROGRAM, release: D::RELEASE)
                                             .fetch(D.fhir_measure_rel(PREVALENCE)))["status"]
  end
end
