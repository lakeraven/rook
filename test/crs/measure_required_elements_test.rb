# frozen_string_literal: true

require "test_helper"
begin
  require "rook/source_coverage"
rescue LoadError
  nil # each test then fails on the missing constant
end

# rook#158: every CRS measure declares, as data on its class, the canonical
# data elements it reads. The User Population reads registration and visits,
# so every measure needs those. Controlling High Blood Pressure excludes a
# current pregnancy read from the pregnancy-status Observation; influenza
# reads anaphylaxis contraindications from AllergyIntolerance. The diabetes
# denominator (first DM evidence date, DM problem-list entry) and the
# hypertension diagnosis arm read the Condition problem list
# (PatientRecord#problem_list); no other measure does.
class Rook::Crs::MeasureRequiredElementsTest < Minitest::Test
  REPORT = Rook::Crs::NationalGpraReport
  USER_POPULATION = %w[patient-demographics ihs-beneficiary-class gpra-community encounters].freeze
  EXTRA = {
    "Diabetes: Glycemic Control" => %w[diagnoses problem-list lab-results],
    "Poor Glycemic Control" => %w[diagnoses problem-list lab-results],
    "Good Glycemic Control" => %w[diagnoses problem-list lab-results],
    "Controlling High Blood Pressure" => %w[diagnoses problem-list vital-signs pregnancy-status],
    "Depression Screening 12-17" => %w[screenings],
    "Depression Screening 18+" => %w[screenings],
    "Dental Access" => %w[procedures],
    "Dental Sealants" => %w[procedures],
    "Topical Fluoride" => %w[procedures],
    "Influenza 6 months-17" => %w[immunizations allergies],
    "Influenza 18+" => %w[immunizations allergies],
    "Influenza 65+" => %w[immunizations allergies]
  }.freeze

  def all_measures
    REPORT::MEASURES.merge(REPORT::DENTAL_MEASURES).merge(REPORT::INFLUENZA_MEASURES)
  end

  def test_every_report_measure_label_is_specified_here
    assert_equal EXTRA.keys.sort, all_measures.keys.sort
  end

  def test_every_measure_requires_canonical_elements
    elements = Rook::SourceCoverage::ELEMENTS.keys
    all_measures.each do |label, build|
      required = build.call.required_elements
      assert_kind_of Array, required, label
      refute_empty required, label
      assert_empty required - elements, "#{label} requires non-canonical #{(required - elements).inspect}"
      assert_equal required.uniq, required, label
    end
  end

  def test_every_measure_requires_the_user_population_elements
    all_measures.each do |label, build|
      required = build.call.required_elements
      assert_empty USER_POPULATION - required, "#{label} is missing #{(USER_POPULATION - required).inspect}"
    end
  end

  def test_each_measure_requires_its_own_inputs
    all_measures.each do |label, build|
      required = build.call.required_elements
      missing = EXTRA.fetch(label) - required
      assert_empty missing, "#{label} is missing #{missing.inspect}"
    end
  end

  # Exactly the measures reaching PatientRecord#problem_list require it.
  PROBLEM_LIST_READERS = [
    "Diabetes: Glycemic Control", "Poor Glycemic Control", "Good Glycemic Control",
    "Controlling High Blood Pressure"
  ].freeze

  def test_exactly_the_problem_list_readers_require_the_problem_list
    all_measures.each do |label, build|
      required = build.call.required_elements
      if PROBLEM_LIST_READERS.include?(label)
        assert_includes required, "problem-list", label
        assert_includes required, "diagnoses", label
      else
        refute_includes required, "problem-list", label
      end
    end
  end

  def test_required_elements_are_read_from_frozen_class_data
    all_measures.each do |label, build|
      measure = build.call
      required = measure.required_elements
      assert_predicate required, :frozen?, label
      assert_equal required, build.call.required_elements, label
    end
  end
end
