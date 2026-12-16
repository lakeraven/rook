# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# definitions/schema/definition-1.json (rook#232): a program-neutral JSON Schema
# (draft 2020-12) that every committed definition file must satisfy. A file that
# breaks it fails naming the file and the JSON pointer.
class DefinitionsSchemaTest < Minitest::Test
  include DefinitionsTestHelpers

  DRAFT_2020_12 = "https://json-schema.org/draft/2020-12/schema"

  def schema_text
    assert File.file?(D::SCHEMA_PATH), "definitions/#{D::SCHEMA_REL} is not committed"
    File.read(D::SCHEMA_PATH, encoding: "UTF-8")
  end

  def schema = JSON.parse(schema_text)

  def test_schema_is_draft_2020_12_with_a_urn_id
    assert_equal DRAFT_2020_12, schema["$schema"]
    id = schema["$id"]
    assert_kind_of String, id
    assert id.start_with?("urn:"), "$id must be a URN, not a hosting path (got #{id.inspect})"
    refute_match(/https?:/, id)
  end

  def test_schema_is_program_neutral
    text = schema_text
    %w[CRS GPRA IHS ihs-crs].each do |word|
      refute_includes text, word, "the schema must not assume a program (found #{word.inspect})"
    end
    marker_enums = []
    walk = lambda do |node|
      case node
      when Hash
        node.each do |key, value|
          marker_enums << value["enum"] if key == "marker" && value.is_a?(Hash) && value.key?("enum")
          walk.call(value)
        end
      when Array then node.each { |value| walk.call(value) }
      end
    end
    walk.call(schema)
    assert_empty marker_enums, "marker must not be an enum of one program's values"
  end

  def test_every_committed_definition_file_validates
    require_json_schemer!
    rels = D.data_rels(D::DEFINITIONS_ROOT)
    [ "ihs-crs/program.yaml", "#{D::RELEASE_REL}/source.yaml", "#{D::RELEASE_REL}/index.yaml",
      "#{D::RELEASE_REL}/populations.yaml", D.topic_rel("diabetes-glycemic-control"), D::RELEASE_JSON_REL ].each do |rel|
      assert_includes rels, rel, "definitions/#{rel} must be committed and schema-checked"
    end
    offenses = D.schema_offenses(D::DEFINITIONS_ROOT)
    assert_empty offenses, "schema offenses:\n#{offenses.first(40).join("\n")}"
  end

  def test_every_data_file_begins_with_schema_version_and_kind
    rels = D.data_rels(D::DEFINITIONS_ROOT)
    refute_empty rels, "definitions/ holds no data files"
    rels.each do |rel|
      data = D.load_data(definitions_path(rel))
      assert_equal %w[schema_version kind], data.keys.first(2), "#{rel} must begin with schema_version, kind"
      assert_equal "1", data["schema_version"], "#{rel} schema_version"
    end
  end

  def test_a_numerator_without_page_fails_naming_the_file_and_field
    require_json_schemer!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      rel = D.topic_rel("diabetes-glycemic-control")
      path = File.join(root, rel)
      topic = D.load_data(path)
      topic["numerators"][1].delete("page")
      File.write(path, JSON.pretty_generate(topic) + "\n") # JSON is YAML; keeps the edit independent of the emitter
      offenses = D.schema_offenses(root)
      refute_empty offenses, "a numerator without page must fail the schema"
      assert offenses.all? { |o| o.start_with?("#{rel}: ") }, "only the broken file fails:\n#{offenses.join("\n")}"
      assert offenses.any? { |o| o.include?("/numerators/1") && o.include?("page") },
             "an offense must name the numerator's pointer and the missing page:\n#{offenses.join("\n")}"
    end
  end

  # Amendment: required lists may not be empty.
  %w[denominators numerators definitions patient_lists].each do |key|
    define_method("test_a_topic_with_empty_#{key}_fails") do
      require_json_schemer!
      with_tmpdir do |tmp|
        root = D.copy_definitions(tmp)
        rel = D.topic_rel("diabetes-glycemic-control")
        path = File.join(root, rel)
        topic = D.load_data(path)
        topic[key] = []
        File.write(path, JSON.pretty_generate(topic) + "\n")
        offenses = D.schema_offenses(root, only: [ rel ])
        assert offenses.any? { |o| o.include?("/#{key}") }, "an empty #{key} list must fail naming it:\n#{offenses.join("\n")}"
      end
    end
  end

  def test_an_empty_notes_list_is_allowed
    require_json_schemer!
    rel = D.topic_rel("diabetes-glycemic-control")
    assert_empty committed(rel)["notes"]
    assert_empty D.schema_offenses(D::DEFINITIONS_ROOT, only: [ rel ])
  end

  def test_a_release_without_topics_fails
    require_json_schemer!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      path = File.join(root, D::RELEASE_JSON_REL)
      release = D.load_data(path)
      release["topics"] = []
      File.write(path, JSON.pretty_generate(release) + "\n")
      offenses = D.schema_offenses(root, only: [ D::RELEASE_JSON_REL ])
      assert offenses.any? { |o| o.include?("/topics") }, "a release with topics: [] must fail:\n#{offenses.join("\n")}"
    end
  end

  def test_an_unknown_kind_fails_closed
    require_json_schemer!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      rel = "#{D::RELEASE_REL}/index.yaml"
      path = File.join(root, rel)
      index = D.load_data(path)
      index["kind"] = "unheard-of"
      File.write(path, JSON.pretty_generate(index) + "\n")
      offenses = D.schema_offenses(root)
      assert offenses.any? { |o| o.start_with?("#{rel}: ") }, "an unknown kind must fail:\n#{offenses.join("\n")}"
    end
  end

  # Amendment, round 2: an index entry names a file beside it, and a code and its label are never blank.
  def test_an_index_entry_file_outside_the_release_fails
    require_json_schemer!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      rel = "#{D::RELEASE_REL}/index.yaml"
      path = File.join(root, rel)
      index = D.load_data(path)
      index["topics"][0]["file"] = "../../etc/x"
      File.write(path, JSON.pretty_generate(index) + "\n")
      offenses = D.schema_offenses(root, only: [ rel ])
      assert offenses.any? { |o| o.include?("/topics/0/file") }, "file ../../etc/x must fail:\n#{offenses.join("\n")}"
    end
  end

  %w[code label].each do |key|
    define_method("test_a_blank_code_#{key}_fails") do
      require_json_schemer!
      with_tmpdir do |tmp|
        root = D.copy_definitions(tmp)
        rel = D.topic_rel("diabetes-glycemic-control")
        path = File.join(root, rel)
        topic = D.load_data(path)
        position = topic["definitions"].index { |c| c["codes"].any? }
        refute_nil position, "no glycemic definition has codes"
        topic["definitions"][position]["codes"][0][key] = " "
        File.write(path, JSON.pretty_generate(topic) + "\n")
        offenses = D.schema_offenses(root, only: [ rel ])
        pointer = "/definitions/#{position}/codes/0/#{key}"
        assert offenses.any? { |o| o.include?(pointer) }, "a blank #{key} must fail at #{pointer}:\n#{offenses.join("\n")}"
      end
    end
  end

  def test_marker_stays_an_open_string_or_null
    require_json_schemer!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      rel = D.topic_rel("diabetes-glycemic-control")
      path = File.join(root, rel)
      topic = D.load_data(path)
      topic["numerators"][0]["marker"] = "OTHER-PROGRAM"
      File.write(path, JSON.pretty_generate(topic) + "\n")
      assert_empty D.schema_offenses(root, only: [ rel ]), "the schema is program-neutral: any marker string is valid"
    end
  end
end
