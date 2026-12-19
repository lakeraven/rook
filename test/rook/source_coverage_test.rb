# frozen_string_literal: true

require "test_helper"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each test then fails on the missing constant
end

# rook#158: every source declares the canonical data elements it supplies, a
# run's coverage report names the source of each element or none, and a
# source that failed to load supplies nothing. Synthetic source ids only.
class Rook::SourceCoverageTest < Minitest::Test
  EXPECTED_ELEMENTS = {
    "patient-demographics" => "patient demographics",
    "ihs-beneficiary-class" => "IHS beneficiary classification",
    "gpra-community" => "GPRA community of residence",
    "encounters" => "encounters",
    "diagnoses" => "diagnoses",
    "problem-list" => "problem list",
    "allergies" => "allergies",
    "lab-results" => "lab results",
    "vital-signs" => "vital signs",
    "pregnancy-status" => "pregnancy status",
    "screenings" => "screenings",
    "procedures" => "procedures",
    "immunizations" => "immunizations"
  }.freeze

  BULK = Rook::SourceDescriptor.new(id: "cov-bulk", platform: :epic, channel: :primary_fhir)
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "cov-supplemental", platform: :epic, channel: :supplemental)
  EXTRACT = Rook::SourceDescriptor.new(id: "cov-extract", platform: :epic, channel: :report_extract)

  def source(descriptor = EXTRACT, elements: [ "encounters" ], loaded: true)
    Rook::SourceCoverage::Source.new(descriptor: descriptor, elements: elements, loaded: loaded)
  end

  def coverage(*sources)
    Rook::SourceCoverage.new(sources)
  end

  # --- ELEMENTS -----------------------------------------------------------

  def test_elements_are_the_canonical_ids_and_labels_in_order
    assert_equal EXPECTED_ELEMENTS.to_a, Rook::SourceCoverage::ELEMENTS.to_a
  end

  def test_elements_are_frozen
    assert_predicate Rook::SourceCoverage::ELEMENTS, :frozen?
  end

  # --- Source -------------------------------------------------------------

  def test_a_loaded_source_supplies_what_it_declares
    declared = source(BULK, elements: %w[lab-results encounters])

    assert_predicate declared, :loaded?
    assert_equal %w[lab-results encounters].sort, declared.supplied_elements.sort
  end

  def test_a_source_may_declare_allergies_and_pregnancy_status
    declared = source(BULK, elements: %w[pregnancy-status allergies])

    assert_equal %w[allergies pregnancy-status], Rook::SourceCoverage.ordered(declared.supplied_elements)
    assert_equal [ BULK ], coverage(declared).suppliers("pregnancy-status")
  end

  def test_a_failed_source_supplies_nothing_whatever_it_declared
    failed = source(BULK, elements: %w[lab-results encounters], loaded: false)

    refute_predicate failed, :loaded?
    assert_equal [], failed.supplied_elements
  end

  def test_source_is_frozen
    assert_predicate source, :frozen?
  end

  def test_source_requires_a_source_descriptor
    assert_raises(ArgumentError) { source("cov-extract") }
    assert_raises(ArgumentError) { source(nil) }
  end

  def test_source_rejects_an_unknown_element
    assert_raises(ArgumentError) { source(elements: [ "lab-results", "cov-unknown-element" ]) }
  end

  def test_source_rejects_a_non_string_element
    assert_raises(ArgumentError) { source(elements: [ :"lab-results" ]) }
    assert_raises(ArgumentError) { source(elements: [ nil ]) }
  end

  def test_source_rejects_a_duplicate_element
    assert_raises(ArgumentError) { source(elements: %w[lab-results lab-results]) }
  end

  def test_source_rejects_elements_that_are_not_an_array
    assert_raises(ArgumentError) { source(elements: "lab-results") }
  end

  def test_loaded_nil_raises_it_is_not_false
    assert_raises(ArgumentError) { source(loaded: nil) }
  end

  def test_loaded_must_be_exactly_true_or_false
    assert_raises(ArgumentError) { source(loaded: "true") }
    assert_raises(ArgumentError) { source(loaded: 1) }
  end

  # --- coverage -------------------------------------------------------------

  def test_sources_must_be_an_array_of_source
    assert_raises(ArgumentError) { Rook::SourceCoverage.new(nil) }
    assert_raises(ArgumentError) { Rook::SourceCoverage.new(source) }
    assert_raises(ArgumentError) { Rook::SourceCoverage.new([ BULK ]) }
  end

  def test_two_sources_with_one_descriptor_id_raise
    other = Rook::SourceDescriptor.new(id: "cov-extract", platform: :rpms, channel: :primary_fhir)
    assert_raises(ArgumentError) { coverage(source(EXTRACT), source(other)) }
  end

  def test_no_source_at_all_leaves_every_element_none
    empty = coverage

    Rook::SourceCoverage::ELEMENTS.each_key do |element|
      assert_equal [], empty.suppliers(element), element
      refute empty.supplied?(element), element
    end
    assert_equal EXPECTED_ELEMENTS.keys, empty.uncovered(EXPECTED_ELEMENTS.keys.reverse)
  end

  def test_suppliers_are_the_loaded_descriptors_in_given_order
    report = coverage(
      source(SUPPLEMENTAL, elements: %w[encounters ihs-beneficiary-class]),
      source(BULK, elements: %w[encounters lab-results])
    )

    assert_equal [ SUPPLEMENTAL, BULK ], report.suppliers("encounters")
    assert_equal [ BULK ], report.suppliers("lab-results")
    assert_equal [ SUPPLEMENTAL ], report.suppliers("ihs-beneficiary-class")
    assert_equal [], report.suppliers("immunizations")
  end

  def test_a_failed_source_declaring_lab_results_leaves_lab_results_none
    report = coverage(source(BULK, elements: [ "lab-results" ], loaded: false))

    assert_equal [], report.suppliers("lab-results")
    refute report.supplied?("lab-results")
    assert_equal [ "lab-results" ], report.uncovered([ "lab-results" ])
  end

  def test_supplied_is_a_boolean
    report = coverage(source(BULK, elements: [ "lab-results" ]))

    assert_same true, report.supplied?("lab-results")
    assert_same false, report.supplied?("vital-signs")
  end

  def test_unknown_element_raises_in_every_query
    report = coverage(source)

    assert_raises(ArgumentError) { report.suppliers("cov-unknown-element") }
    assert_raises(ArgumentError) { report.supplied?("cov-unknown-element") }
    assert_raises(ArgumentError) { report.uncovered([ "encounters", "cov-unknown-element" ]) }
  end

  def test_uncovered_lists_the_given_elements_no_loaded_source_supplies_in_elements_order
    report = coverage(source(EXTRACT, elements: %w[encounters diagnoses]))

    assert_equal %w[ihs-beneficiary-class lab-results],
      report.uncovered(%w[lab-results encounters ihs-beneficiary-class diagnoses])
    assert_equal [], report.uncovered(%w[diagnoses encounters])
  end

  def test_failed_sources_are_the_not_loaded_descriptors_in_order
    report = coverage(
      source(SUPPLEMENTAL, elements: [ "ihs-beneficiary-class" ], loaded: false),
      source(BULK, elements: [ "lab-results" ]),
      source(EXTRACT, elements: [ "encounters" ], loaded: false)
    )

    assert_equal [ SUPPLEMENTAL, EXTRACT ], report.failed_sources
  end

  def test_rows_list_every_element_in_order_with_source_ids
    report = coverage(
      source(BULK, elements: %w[lab-results encounters]),
      source(SUPPLEMENTAL, elements: [ "ihs-beneficiary-class" ], loaded: false),
      source(EXTRACT, elements: [ "encounters" ])
    )

    expected = EXPECTED_ELEMENTS.keys.map do |element|
      ids = case element
      when "lab-results" then [ "cov-bulk" ]
      when "encounters" then %w[cov-bulk cov-extract]
      else []
      end
      [ element, ids ]
    end
    assert_equal expected, report.rows
  end

  def test_to_s_names_each_element_source_or_none_then_failed_sources
    report = coverage(
      source(BULK, elements: %w[lab-results encounters]),
      source(SUPPLEMENTAL, elements: [ "ihs-beneficiary-class" ], loaded: false),
      source(EXTRACT, elements: [ "encounters" ])
    )

    expected = [
      "patient demographics: none",
      "IHS beneficiary classification: none",
      "GPRA community of residence: none",
      "encounters: cov-bulk, cov-extract",
      "diagnoses: none",
      "problem list: none",
      "allergies: none",
      "lab results: cov-bulk",
      "vital signs: none",
      "pregnancy status: none",
      "screenings: none",
      "procedures: none",
      "immunizations: none",
      "failed to load: cov-supplemental (supplies nothing)"
    ].join("\n")
    assert_equal expected, report.to_s
  end

  def test_to_s_with_no_failed_source_has_no_failed_line
    text = coverage(source(BULK, elements: [ "lab-results" ])).to_s

    assert_includes text.lines.map(&:chomp), "lab results: cov-bulk"
    refute_includes text, "failed to load"
    assert_equal EXPECTED_ELEMENTS.size, text.lines.size
  end

  def test_coverage_is_frozen
    assert_predicate coverage(source), :frozen?
  end
end
