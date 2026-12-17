# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# The definitions YAML style (rook#232): every string value double-quoted, no
# anchors, aliases or tags, empty lists as [], one trailing newline. Checked on
# the YAML event tree, not by loading, so a style slip cannot hide behind a
# value that happens to load the same.
class DefinitionsYamlStyleTest < Minitest::Test
  include DefinitionsTestHelpers

  def yaml_rels
    rels = D.files_under(D::DEFINITIONS_ROOT).select { |rel| rel.end_with?(".yaml") }
    refute_empty rels, "definitions/ holds no YAML files"
    rels
  end

  def test_every_yaml_file_is_in_the_restricted_style
    offenses = yaml_rels.flat_map { |rel| D.yaml_style_offenses(definitions_path(rel), rel) }
    assert_empty offenses, "YAML style offenses:\n#{offenses.first(40).join("\n")}"
  end

  def test_every_yaml_file_safe_loads_without_aliases_or_classes
    yaml_rels.each do |rel|
      data = Psych.safe_load(File.read(definitions_path(rel), encoding: "UTF-8"))
      assert_kind_of Hash, data, rel
    end
  end

  def test_release_loads_as_a_string
    yaml_rels.each do |rel|
      data = D.load_data(definitions_path(rel))
      next unless data.key?("release")

      assert_equal "26.0", data["release"], "#{rel} release must load as the String \"26.0\""
    end
    assert_equal "26.0", committed_topic("diabetes-glycemic-control")["release"]
  end

  def test_the_style_check_catches_plain_strings_anchors_and_tags
    with_tmpdir do |dir|
      path = File.join(dir, "bad.yaml")
      File.write(path, <<~YAML)
        schema_version: 1.0
        release: 26.0
        title: Plain words
        base: &base
          text: "x"
        copy: *base
        tagged: !custom "y"
        empty:
        - "z"
        none: []
      YAML
      offenses = D.yaml_style_offenses(path, "bad.yaml")
      [ "1.0", "26.0", "Plain words", "anchor base", "alias", "tag !custom" ].each do |needle|
        assert offenses.any? { |o| o.include?(needle) }, "style check must flag #{needle}:\n#{offenses.join("\n")}"
      end
    end
  end
end
