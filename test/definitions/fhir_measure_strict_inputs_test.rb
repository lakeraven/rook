# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# FHIR Measure projection, round 3 (rook#236): FhirMeasure.project leaves out, by name, a topic
# whose population clause ids do not follow `<slug>#denominator-N` / `<slug>#numerator-N`, whose
# population text, title or section is blank or carries a control character, or that cites a
# page past the PDF's page_count; and it produces no Measure at all when source.yaml's
# page_count or url is not usable. It never raises for these. All edits are synthetic, in memory.
class DefinitionsFhirMeasureStrictInputsTest < Minitest::Test
  include DefinitionsTestHelpers

  PREVALENCE = "diabetes-prevalence"
  PAGE_LISTS = %w[denominators numerators definitions patient_lists notes].freeze
  BLANKS = [ " ", "   ", "\n\t" ].freeze
  CONTROLS = [ "abc\u0001def", "abc\u0000def", "abc\u001Fdef", "abc\u007Fdef", "abc\ndef", "abc\tdef", "abc\rdef" ].freeze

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
  # The edited value survives the YAML round trip, so the projection sees exactly the edit.
  def with_topic_edit(slug)
    documents = committed_documents
    name = "#{slug}.yaml"
    topic = YAML.safe_load(documents.fetch(name))
    yield topic
    dumped = YAML.dump(topic)
    assert_equal topic, YAML.safe_load(dumped), "#{name}: the synthetic edit survives YAML"
    documents.merge(name => dumped)
  end

  # The committed documents with source.yaml replaced by the block's edit of its parsed hash.
  def with_source_edit
    documents = committed_documents
    source = YAML.safe_load(documents.fetch("source.yaml"))
    yield source
    dumped = YAML.dump(source)
    assert_equal source, YAML.safe_load(dumped), "source.yaml: the synthetic edit survives YAML"
    documents.merge("source.yaml" => dumped)
  end

  def skipped_naming(result, prefix)
    Array(result.skipped).select { |entry| entry.start_with?(prefix) }
  end

  # The topic is left out, named in skipped, and every other topic is still projected.
  def assert_left_out(result, slug, why:)
    refute result.files.key?("fhir/#{slug}.json"), "#{why}: #{slug} must not be projected"
    refute_empty skipped_naming(result, "#{slug}: "), "#{why}: skipped must name #{slug}: #{result.skipped.inspect}"
    others = D.topic_slugs - [ slug ]
    assert_equal 25, others.size
    others.each { |other| assert result.files.key?("fhir/#{other}.json"), "#{why}: #{other} is still projected" }
  end

  def assert_every_topic_left_out(result, why)
    assert_empty result.files.keys, "#{why}: no Measure may be produced"
    D.topic_slugs.each do |slug|
      refute_empty skipped_naming(result, "#{slug}: "), "#{why}: skipped must name #{slug}: #{result.skipped.inspect}"
    end
  end

  def assert_all_projected(result, why)
    assert_empty Array(result.skipped), "#{why}: nothing is left out"
    assert_equal 26, result.files.size, "#{why}: every topic is projected"
  end

  def topic(slug) = YAML.safe_load(committed_documents.fetch("#{slug}.yaml"))

  def all_clauses(topic)
    PAGE_LISTS.flat_map { |key| topic.fetch(key) } + [ topic.fetch("national_reporting"), topic["target"] ].compact
  end

  # --- regression: the committed release ------------------------------------

  def test_every_committed_topic_still_projects_unchanged
    result = project(committed_documents)
    assert_all_projected(result, "committed release")
    D.topic_slugs.each do |slug|
      path = File.join(D::DEFINITIONS_ROOT, D.fhir_measure_rel(slug))
      assert File.file?(path), "definitions/#{D.fhir_measure_rel(slug)} is committed"
      assert File.binread(path).force_encoding("UTF-8") == result.files.fetch("fhir/#{slug}.json"),
             "#{slug}: the committed Measure equals a fresh projection byte for byte"
    end
  end

  def test_committed_inputs_meet_the_round_3_rules
    page_count = YAML.safe_load(committed_documents.fetch("source.yaml")).fetch("page_count")
    assert_kind_of Integer, page_count
    D.topic_slugs.each do |slug|
      data = topic(slug)
      %w[title section].each do |key|
        refute_match(/[\u0000-\u001F\u007F]/, data.fetch(key), "#{slug} #{key} has no control character")
        refute_empty data.fetch(key).strip, "#{slug} #{key} is not blank"
      end
      { "denominators" => "denominator", "numerators" => "numerator" }.each do |key, kind|
        data.fetch(key).each do |clause|
          assert_match(/\A#{Regexp.escape(slug)}##{kind}-[1-9][0-9]*\z/, clause.fetch("id"))
          refute_match(/[\u0000-\u001F\u007F]/, clause.fetch("text"), "#{clause['id']} text has no control character")
          refute_empty clause.fetch("text").strip, "#{clause['id']} text is not blank"
        end
      end
      all_clauses(data).each { |clause| assert clause.fetch("page") <= page_count, "#{clause['id']} page <= page_count" }
    end
  end

  # --- 1. population clause id shape -----------------------------------------

  def test_a_population_clause_id_off_the_exact_pattern_is_left_out
    slug = PREVALENCE
    cases = {
      "denominators" => {
        "a space inside" => "#{slug}#denominator 1",
        "a trailing newline" => "#{slug}#denominator-1\n",
        "a bare slug#" => "#{slug}#",
        "a numerator-shaped id" => "#{slug}#numerator-9",
        "a numerator-1 id" => "#{slug}#numerator-1",
        "a leading zero" => "#{slug}#denominator-01",
        "number zero" => "#{slug}#denominator-0",
        "a suffix" => "#{slug}#denominator-1a"
      },
      "numerators" => {
        "a space inside" => "#{slug}#numerator 1",
        "a trailing newline" => "#{slug}#numerator-1\n",
        "a bare slug#" => "#{slug}#",
        "a denominator-shaped id" => "#{slug}#denominator-9",
        "a leading zero" => "#{slug}#numerator-01",
        "number zero" => "#{slug}#numerator-0",
        "a suffix" => "#{slug}#numerator-1a"
      }
    }
    cases.each do |key, ids|
      ids.each do |why, id|
        documents = with_topic_edit(slug) { |data| data[key].first["id"] = id }
        assert_left_out(project(documents), slug, why: "#{key} id #{why} (#{id.inspect})")
      end
    end
  end

  # --- 2. blank or control-character text -------------------------------------

  def test_a_blank_population_clause_text_is_left_out
    %w[denominators numerators].each do |key|
      BLANKS.each do |text|
        documents = with_topic_edit(PREVALENCE) { |data| data[key].first["text"] = text }
        assert_left_out(project(documents), PREVALENCE, why: "#{key} text #{text.inspect}")
      end
    end
  end

  def test_a_population_clause_text_with_a_control_character_is_left_out
    %w[denominators numerators].each do |key|
      CONTROLS.each do |text|
        documents = with_topic_edit(PREVALENCE) { |data| data[key].first["text"] = text }
        assert_left_out(project(documents), PREVALENCE, why: "#{key} text #{text.inspect}")
      end
    end
  end

  def test_a_blank_title_or_section_is_left_out
    %w[title section].each do |key|
      BLANKS.each do |value|
        documents = with_topic_edit(PREVALENCE) { |data| data[key] = value }
        assert_left_out(project(documents), PREVALENCE, why: "#{key} #{value.inspect}")
      end
    end
  end

  def test_a_title_or_section_with_a_control_character_is_left_out
    %w[title section].each do |key|
      CONTROLS.each do |value|
        documents = with_topic_edit(PREVALENCE) { |data| data[key] = value }
        assert_left_out(project(documents), PREVALENCE, why: "#{key} #{value.inspect}")
      end
    end
  end

  # --- 3. pages against source.yaml page_count --------------------------------

  def test_a_clause_page_past_the_page_count_is_left_out
    page_count = YAML.safe_load(committed_documents.fetch("source.yaml")).fetch("page_count")
    (PAGE_LISTS + %w[national_reporting target]).each do |key|
      slug = slug_with_clause(key)
      [ page_count + 1, 9999 ].each do |page|
        documents = with_topic_edit(slug) do |data|
          clause = first_clause(data, key)
          refute_nil clause, "#{slug} has a #{key} clause"
          clause["page"] = page
        end
        assert_left_out(project(documents), slug, why: "#{slug} #{key} page #{page} > page_count #{page_count}")
      end
    end
  end

  # The first clause under `key` of a parsed topic (a list or a single clause), or nil.
  def first_clause(data, key)
    value = data[key]
    value.is_a?(Array) ? value.first : value
  end

  # A committed topic slug that has a clause under `key`; fails loudly when none has one.
  def slug_with_clause(key)
    slug = D.topic_slugs.find { |s| first_clause(topic(s), key) }
    refute_nil slug, "no committed topic has a #{key} clause"
    slug
  end

  def test_a_clause_page_equal_to_the_page_count_still_projects
    page_count = YAML.safe_load(committed_documents.fetch("source.yaml")).fetch("page_count")
    documents = with_topic_edit(PREVALENCE) { |data| data["denominators"].first["page"] = page_count }
    result = project(documents)
    assert_all_projected(result, "page #{page_count} == page_count")
  end

  def test_a_page_count_that_is_not_an_integer_of_at_least_one_produces_no_measure
    { "missing" => :delete, "String \"100\"" => "100", "zero" => 0, "negative" => -1,
      "Float 100.0" => 100.0, "nil" => nil }.each do |why, value|
      documents = with_source_edit do |source|
        value == :delete ? source.delete("page_count") : source["page_count"] = value
      end
      assert_every_topic_left_out(project(documents), "source.yaml page_count #{why}")
    end
  end

  # --- 4. source.yaml url --------------------------------------------------

  def test_a_source_url_that_is_not_an_http_or_https_url_produces_no_measure
    { "ftp scheme" => "ftp://example.org/synthetic.pdf",
      "no scheme" => "www.example.org/synthetic.pdf",
      "HTTPS in capitals" => "HTTPS://example.org/synthetic.pdf",
      "a space inside" => "https://example.org/synthetic file.pdf",
      "a trailing newline" => "https://example.org/synthetic.pdf\n",
      "a tab inside" => "https://example.org/\tsynthetic.pdf",
      "a leading space" => " https://example.org/synthetic.pdf",
      "an Integer" => 42 }.each do |why, url|
      documents = with_source_edit { |source| source["url"] = url }
      assert_every_topic_left_out(project(documents), "source.yaml url #{why}")
    end
  end

  def test_an_http_source_url_still_projects
    documents = with_source_edit { |source| source["url"] = "http://example.org/synthetic.pdf" }
    assert_all_projected(project(documents), "http url")
  end
end
