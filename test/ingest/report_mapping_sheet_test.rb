# frozen_string_literal: true

require "test_helper"
require "rook/ingest/report_mapping"
require "tmpdir"
require "yaml"

# The optional top-level +sheet+ key (#194): the workbook sheet an xlsx
# extract is read from. Absent, +#sheet+ is nil and the first sheet in
# workbook order is read. Present, it is a non-empty String of at most 31
# characters with no edge whitespace and no +\p{C}+, frozen and not aliased.
class Rook::Ingest::ReportMappingSheetTest < Minitest::Test
  Mapping = Rook::Ingest::ReportMapping
  Invalid = Rook::Ingest::InvalidMappingError
  MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)

  def test_sheet_is_nil_when_absent
    assert_nil Mapping.new(base).sheet
  end

  def test_reference_mappings_declare_no_sheet
    %w[encounters labs procedures vitals].each do |name|
      assert_nil Mapping.load(File.join(MAPPINGS_DIR, "#{name}.yml")).sheet, name
    end
  end

  def test_sheet_reader_returns_the_named_sheet
    assert_equal "Encounters", Mapping.new(base.merge("sheet" => "Encounters")).sheet
  end

  def test_sheet_may_hold_inner_spaces_and_punctuation
    assert_equal "Visit report (Q1)", Mapping.new(base.merge("sheet" => "Visit report (Q1)")).sheet
  end

  def test_sheet_is_frozen_and_not_the_callers_string
    name = +"Encounters"
    mapping = Mapping.new(base.merge("sheet" => name))
    assert_predicate mapping.sheet, :frozen?
    refute_same name, mapping.sheet
    refute_predicate name, :frozen?
  end

  def test_sheet_of_31_characters_is_accepted
    name = "S" * 31
    assert_equal name, Mapping.new(base.merge("sheet" => name)).sheet
  end

  def test_sheet_of_32_characters_is_rejected
    assert_invalid_sheet("S" * 32)
  end

  def test_sheet_must_be_a_string
    [ 1, 1.5, true, [ "Encounters" ], { "name" => "Encounters" }, nil ].each do |value|
      assert_invalid_sheet(value)
    end
  end

  def test_sheet_must_not_be_empty
    assert_invalid_sheet("")
  end

  def test_sheet_must_not_have_leading_whitespace
    assert_invalid_sheet(" Encounters")
  end

  def test_sheet_must_not_have_trailing_whitespace
    assert_invalid_sheet("Encounters\t")
  end

  def test_sheet_must_not_contain_an_invisible_character
    [ "Enc\u200Bounters", "Enc\u0000ounters", "Enc\e[31mounters", "Enc\u00ADounters" ].each do |value|
      assert_invalid_sheet(value)
    end
  end

  def test_load_reads_sheet_from_yaml
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.yml")
      File.write(path, YAML.dump(base.merge("sheet" => "Encounters")))
      assert_equal "Encounters", Mapping.load(path).sheet
    end
  end

  def test_load_names_the_file_when_sheet_is_invalid
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.yml")
      File.write(path, YAML.dump(base.merge("sheet" => "")))
      error = assert_raises(Invalid) { Mapping.load(path) }
      assert_includes error.message, "encounters.yml"
      assert_includes error.message, "sheet"
      refute_includes error.message, "unknown"
    end
  end

  def test_unknown_top_level_keys_are_still_rejected
    assert_raises(Invalid) { Mapping.new(base.merge("sheets" => "Encounters")) }
  end

  private

  def base
    YAML.safe_load(File.read(File.join(MAPPINGS_DIR, "encounters.yml")), permitted_classes: [], aliases: false)
  end

  def assert_invalid_sheet(value)
    error = assert_raises(Invalid, "sheet #{value.inspect} should be rejected") do
      Mapping.new(base.merge("sheet" => value))
    end
    assert_includes error.message, "sheet"
    # +sheet+ is a known key: the value is what is wrong.
    refute_includes error.message, "unknown"
  end
end
