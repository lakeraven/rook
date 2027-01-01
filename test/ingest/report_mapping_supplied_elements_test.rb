# frozen_string_literal: true

require "test_helper"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each test then fails on the missing constant
end

# rook#158: a report mapping declares, as data beside RESOURCE_KEYS, which
# canonical data elements each resource kind supplies. A kind with no entry
# supplies nothing.
class Rook::Ingest::ReportMappingSuppliedElementsTest < Minitest::Test
  MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)
  MAPPING = Rook::Ingest::ReportMapping
  NEVER_FROM_AN_EXTRACT = %w[patient-demographics ihs-beneficiary-class gpra-community].freeze

  def shipped(name)
    MAPPING.load(File.join(MAPPINGS_DIR, "#{name}.yml"))
  end

  def test_supplied_elements_table_is_the_declared_data
    expected = {
      "encounter" => [ "encounters" ],
      "encounter_diagnosis" => [ "diagnoses" ],
      "lab" => [ "lab-results" ],
      "procedure" => [ "procedures" ],
      "blood_pressure" => [ "vital-signs" ]
    }
    assert_equal expected, MAPPING::SUPPLIED_ELEMENTS
  end

  def test_supplied_elements_table_is_frozen
    assert_predicate MAPPING::SUPPLIED_ELEMENTS, :frozen?
  end

  def test_every_key_is_a_resource_kind
    MAPPING::SUPPLIED_ELEMENTS.each_key do |kind|
      assert_includes MAPPING::RESOURCE_KEYS.keys, kind
    end
  end

  def test_every_declared_element_is_canonical
    MAPPING::SUPPLIED_ELEMENTS.each_value do |elements|
      elements.each { |element| assert_includes Rook::SourceCoverage::ELEMENTS.keys, element }
    end
  end

  def test_labs_mapping_supplies_exactly_lab_results
    assert_equal [ "lab-results" ], shipped("labs").supplied_elements
  end

  def test_encounters_mapping_supplies_encounters_and_diagnoses
    assert_equal %w[encounters diagnoses], shipped("encounters").supplied_elements
  end

  def test_vitals_mapping_supplies_encounters_and_vital_signs
    assert_equal %w[encounters vital-signs], shipped("vitals").supplied_elements
  end

  def test_procedures_mapping_supplies_procedures
    assert_equal [ "procedures" ], shipped("procedures").supplied_elements
  end

  def test_a_report_extract_never_supplies_registration_elements
    %w[encounters labs procedures vitals].each do |name|
      assert_empty shipped(name).supplied_elements & NEVER_FROM_AN_EXTRACT, name
    end
  end

  def test_a_report_extract_never_supplies_allergies_or_pregnancy_status
    never = %w[allergies pregnancy-status]
    assert_empty never - Rook::SourceCoverage::ELEMENTS.keys, "#{never.inspect} must be canonical elements"
    assert_empty MAPPING::SUPPLIED_ELEMENTS.values.flatten & never
    %w[encounters labs procedures vitals].each do |name|
      assert_empty shipped(name).supplied_elements & never, name
    end
  end

  def test_encounter_diagnosis_supplies_visit_diagnoses_and_no_kind_supplies_the_problem_list
    assert_includes Rook::SourceCoverage::ELEMENTS.keys, "problem-list"
    assert_equal [ "diagnoses" ], MAPPING::SUPPLIED_ELEMENTS.fetch("encounter_diagnosis")
    refute_includes MAPPING::SUPPLIED_ELEMENTS.values.flatten, "problem-list"
    %w[encounters labs procedures vitals].each do |name|
      refute_includes shipped(name).supplied_elements, "problem-list", name
    end
  end

  def test_supplied_elements_are_in_elements_order_without_duplicates
    order = Rook::SourceCoverage::ELEMENTS.keys
    %w[encounters labs procedures vitals].each do |name|
      elements = shipped(name).supplied_elements
      assert_equal elements.uniq, elements, name
      assert_equal elements.sort_by { |element| order.index(element) }, elements, name
    end
  end
end
