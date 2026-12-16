# frozen_string_literal: true

require "test_helper"
require "rook/ingest"

# rook#157: the published supplemental registration layout and the
# ReportMapping +registration+ kind that reads it. Synthetic data only.
class Rook::Ingest::SupplementalRegistrationMappingTest < Minitest::Test
  ETC = File.expand_path("../../etc", __dir__)
  LAYOUT_PATH = File.join(ETC, "supplemental_layouts", "ihs-registration.yml")
  TEMPLATE_PATH = File.join(ETC, "supplemental_layouts", "ihs-registration-template.csv")
  REPORT_MAPPINGS = Dir[File.join(ETC, "report_mappings", "*.yml")].sort.freeze
  # Rook::Ingest::SupplementalJoin::ELIGIBILITY_SYSTEM, spelled out so these
  # tests fail on the mapping rules rather than on a missing constant.
  ELIGIBILITY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-eligibility-status"
  OTHER_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
  COLUMNS = %w[patient_identifier_system patient_identifier beneficiary_class eligibility_status].freeze
  ELIGIBILITY_CODES = %w[C D I P].freeze

  # -- §1 the published layout -----------------------------------------------

  def test_layout_file_is_published
    assert File.file?(LAYOUT_PATH), "expected the supplemental layout at #{LAYOUT_PATH}"
  end

  def test_layout_name_and_version
    mapping = load_layout
    assert_equal "ihs-registration", mapping.name
    assert_equal "1", mapping.version
  end

  def test_layout_columns_in_order
    assert_equal COLUMNS, load_layout.columns
  end

  def test_layout_columns_are_all_text
    mapping = load_layout
    COLUMNS.each { |name| assert_equal "text", mapping.column_type(name), "column #{name}" }
  end

  def test_layout_eligibility_codes_map_to_the_eligibility_system
    codes = load_layout.column("eligibility_status").codes
    assert_equal ELIGIBILITY_CODES, codes.keys.sort
    codes.each_value { |uri| assert_equal ELIGIBILITY_SYSTEM, uri }
  end

  def test_layout_other_columns_declare_no_codes
    mapping = load_layout
    (COLUMNS - %w[eligibility_status]).each do |name|
      assert_nil mapping.column(name).codes, "column #{name} must declare no codes"
    end
  end

  def test_layout_is_a_registration_mapping
    assert_equal true, load_layout.registration?
  end

  def test_report_mappings_are_not_registration_mappings
    refute_empty REPORT_MAPPINGS
    REPORT_MAPPINGS.each do |path|
      mapping = Rook::Ingest::ReportMapping.load(path)
      assert_equal false, mapping.registration?, "#{File.basename(path)} must not be a registration mapping"
    end
  end

  def test_header_only_template_is_published
    assert File.file?(TEMPLATE_PATH), "expected the header-only template at #{TEMPLATE_PATH}"
    lines = File.read(TEMPLATE_PATH).lines
    assert_equal 1, lines.size, "the template is the header line only"
    assert_equal COLUMNS.join(","), lines.first.chomp
  end

  # -- §2 the registration kind ----------------------------------------------

  def test_registration_mapping_from_a_hash_is_accepted
    mapping = Rook::Ingest::ReportMapping.new(registration_mapping)
    assert_equal true, mapping.registration?
    assert_equal [ "registration" ], mapping.resources.map(&:kind)
  end

  def test_registration_is_a_known_kind
    assert_includes Rook::Ingest::ReportMapping::KINDS, "registration"
  end

  def test_registration_rejects_another_entry_after_it
    assert_rejected do |data|
      data["columns"] << { "name" => "visit_date", "type" => "date", "format" => "%Y-%m-%d" }
      data["resources"] << {
        "kind" => "encounter", "patient" => "patient_identifier", "date" => "visit_date",
        "key" => %w[patient_identifier visit_date], "status" => "finished", "class" => "AMB"
      }
    end
  end

  def test_registration_rejects_another_entry_before_it
    assert_rejected do |data|
      data["columns"] << { "name" => "visit_date", "type" => "date", "format" => "%Y-%m-%d" }
      data["resources"].unshift(
        "kind" => "encounter", "patient" => "patient_identifier", "date" => "visit_date",
        "key" => %w[patient_identifier visit_date], "status" => "finished", "class" => "AMB"
      )
    end
  end

  def test_registration_rejects_a_second_registration_entry
    assert_rejected { |data| data["resources"] << data["resources"].first.dup }
  end

  def test_registration_rejects_an_unknown_entry_key
    assert_rejected { |data| entry(data)["patient"] = "patient_identifier" }
  end

  %w[identifier_system identifier beneficiary_class eligibility].each do |key|
    define_method(:"test_registration_rejects_missing_#{key}") do
      assert_rejected { |data| entry(data).delete(key) }
    end

    define_method(:"test_registration_rejects_undeclared_#{key}_column") do
      assert_rejected { |data| entry(data)[key] = "not_a_declared_column" }
    end
  end

  [
    %w[identifier_system identifier],
    %w[identifier_system beneficiary_class],
    %w[identifier_system eligibility],
    %w[identifier beneficiary_class],
    %w[identifier eligibility],
    %w[beneficiary_class eligibility]
  ].each do |first, second|
    define_method(:"test_registration_rejects_#{first}_and_#{second}_naming_one_column") do
      assert_rejected { |data| entry(data)[second] = entry(data)[first] }
    end
  end

  {
    "identifier_system" => "patient_identifier_system",
    "identifier" => "patient_identifier",
    "beneficiary_class" => "beneficiary_class",
    "eligibility" => "eligibility_status"
  }.each do |key, column_name|
    define_method(:"test_registration_rejects_non_text_#{key}") do
      assert_rejected do |data|
        replace_column(data, column_name, "name" => column_name, "type" => "date", "format" => "%Y-%m-%d")
      end
    end

    define_method(:"test_registration_rejects_decimal_#{key}") do
      assert_rejected { |data| replace_column(data, column_name, "name" => column_name, "type" => "decimal") }
    end
  end

  {
    "identifier_system" => "patient_identifier_system",
    "identifier" => "patient_identifier",
    "beneficiary_class" => "beneficiary_class"
  }.each do |key, column_name|
    define_method(:"test_registration_rejects_codes_on_#{key}") do
      assert_rejected do |data|
        replace_column(data, column_name,
                       "name" => column_name, "type" => "text", "codes" => { "01" => ELIGIBILITY_SYSTEM })
      end
    end
  end

  def test_registration_rejects_eligibility_without_codes
    assert_rejected do |data|
      replace_column(data, "eligibility_status", "name" => "eligibility_status", "type" => "text")
    end
  end

  def test_registration_rejects_eligibility_codes_to_another_system
    assert_rejected do |data|
      codes = ELIGIBILITY_CODES.to_h { |code| [ code, OTHER_SYSTEM ] }
      replace_column(data, "eligibility_status", "name" => "eligibility_status", "type" => "text", "codes" => codes)
    end
  end

  def test_registration_rejects_eligibility_codes_when_one_maps_elsewhere
    assert_rejected do |data|
      codes = ELIGIBILITY_CODES.to_h { |code| [ code, ELIGIBILITY_SYSTEM ] }.merge("P" => OTHER_SYSTEM)
      replace_column(data, "eligibility_status", "name" => "eligibility_status", "type" => "text", "codes" => codes)
    end
  end

  def test_registration_accepts_a_subset_of_eligibility_codes
    data = registration_mapping
    replace_column(data, "eligibility_status",
                   "name" => "eligibility_status", "type" => "text", "codes" => { "C" => ELIGIBILITY_SYSTEM })
    assert_equal true, Rook::Ingest::ReportMapping.new(data).registration?
  end

  def test_registration_predicate_is_false_without_a_registration_entry
    data = {
      "name" => "encounters-only",
      "version" => "1",
      "columns" => [
        { "name" => "patient_id", "type" => "text" },
        { "name" => "visit_date", "type" => "date", "format" => "%Y-%m-%d" }
      ],
      "resources" => [
        {
          "kind" => "encounter", "patient" => "patient_id", "date" => "visit_date",
          "key" => %w[patient_id visit_date], "status" => "finished", "class" => "AMB"
        }
      ]
    }
    assert_equal false, Rook::Ingest::ReportMapping.new(data).registration?
  end

  private

  def load_layout
    Rook::Ingest::ReportMapping.load(LAYOUT_PATH)
  end

  def registration_mapping
    {
      "name" => "ihs-registration",
      "version" => "1",
      "columns" => [
        { "name" => "patient_identifier_system", "type" => "text" },
        { "name" => "patient_identifier", "type" => "text" },
        { "name" => "beneficiary_class", "type" => "text" },
        {
          "name" => "eligibility_status", "type" => "text",
          "codes" => ELIGIBILITY_CODES.to_h { |code| [ code, ELIGIBILITY_SYSTEM ] }
        }
      ],
      "resources" => [
        {
          "kind" => "registration",
          "identifier_system" => "patient_identifier_system",
          "identifier" => "patient_identifier",
          "beneficiary_class" => "beneficiary_class",
          "eligibility" => "eligibility_status"
        }
      ]
    }
  end

  def entry(data)
    data["resources"].find { |resource| resource["kind"] == "registration" }
  end

  def replace_column(data, name, column)
    index = data["columns"].index { |existing| existing["name"] == name }
    data["columns"][index] = column
  end

  # The unchanged mapping must be accepted first, so a rejection is the rule
  # under test and not an unknown kind.
  def assert_rejected
    Rook::Ingest::ReportMapping.new(registration_mapping)
    data = registration_mapping
    yield data
    assert_raises(Rook::Ingest::InvalidMappingError) { Rook::Ingest::ReportMapping.new(data) }
  end
end
