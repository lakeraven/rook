# frozen_string_literal: true

require "test_helper"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# CRS 26.0 §1.2.1 (docs/measures/evidence/crs-v26/spec/populations.txt): "All
# patients with name "DEMO,PATIENT" or who are included in the RPMS Demo/Test
# Patient Search Template ... will be excluded automatically for all
# denominators." Unknown DEMO status fails closed: the run is incomplete.
class DemoPatientExclusionTest < Minitest::Test
  F = DemoPatientFixture
  REPORT = Rook::Crs::NationalGpraReport
  PERIOD = F::PERIOD
  DEMO_URL = F::DEMO_EXT_URL
  GLYCEMIC = "Diabetes: Glycemic Control"
  NO_A1C = "diabetic patients without a documented A1c"
  QUALIFYING_LABELS = [
    GLYCEMIC, "Poor Glycemic Control", "Good Glycemic Control",
    "Controlling High Blood Pressure", "Depression Screening 18+"
  ].freeze

  # -- 1. Terminology ---------------------------------------------------------

  def test_demo_patient_extension_url_constant
    assert Rook::Crs::Terminology.const_defined?(:DEMO_PATIENT_EXT),
      "missing Rook::Crs::Terminology::DEMO_PATIENT_EXT"
    assert_equal DEMO_URL, Rook::Crs::Terminology::DEMO_PATIENT_EXT
  end

  # -- 2. PatientRecord#demo_status -------------------------------------------

  def test_demo_when_name_is_demo_patient_without_extension
    assert_equal :demo, status(name_text: "DEMO,PATIENT")
  end

  def test_demo_when_name_is_demo_patient_even_if_extension_says_false
    assert_equal :demo, status(name_text: "DEMO,PATIENT", extension: [ demo_ext(false) ])
  end

  def test_demo_when_name_is_demo_patient_even_if_extension_is_ambiguous
    assert_equal :demo, status(name_text: "DEMO,PATIENT", extension: [ demo_ext(false), demo_ext(false) ])
    assert_equal :demo, status(name_text: "DEMO,PATIENT", extension: "not an array")
  end

  def test_demo_when_name_built_from_family_and_given_is_demo_patient
    record = record_for("name" => [ { "family" => "DEMO", "given" => [ "PATIENT" ] } ],
                        "extension" => [ demo_ext(false) ])
    assert_equal "DEMO,PATIENT", record.name
    assert_equal :demo, demo_status_of(record)
  end

  def test_demo_when_extension_is_true_with_ordinary_name
    assert_equal :demo, status(extension: [ demo_ext(true) ])
  end

  def test_demo_when_extension_is_true_and_name_is_nil
    assert_equal :demo, status(name_text: nil, extension: [ demo_ext(true) ])
  end

  def test_not_demo_when_ordinary_name_and_extension_is_false
    assert_equal :not_demo, status(extension: [ demo_ext(false) ])
  end

  def test_not_demo_requires_the_exact_demo_name_to_be_demo
    assert_equal :not_demo, status(name_text: "DEMO,PATIENTS", extension: [ demo_ext(false) ])
    assert_equal :not_demo, status(name_text: "demo,patient", extension: [ demo_ext(false) ])
  end

  def test_not_demo_ignores_other_extensions_and_non_hash_entries
    extension = [ nil, "stray", 7, { "url" => F::GPRA_COMMUNITY_EXT_URL, "valueBoolean" => true }, demo_ext(false) ]
    assert_equal :not_demo, status(extension: extension)
  end

  def test_unreadable_when_extension_is_absent
    assert_equal :unreadable, status(extension: [])
    assert_equal :unreadable, demo_status_of(record_for("name" => [ { "text" => F::ORDINARY_NAME } ]))
  end

  def test_unreadable_when_only_other_extensions_are_present
    assert_equal :unreadable, status(extension: [ { "url" => F::GPRA_COMMUNITY_EXT_URL, "valueBoolean" => false } ])
  end

  def test_unreadable_when_value_boolean_is_missing
    assert_equal :unreadable, status(extension: [ { "url" => DEMO_URL } ])
  end

  def test_unreadable_when_value_boolean_is_nil
    assert_equal :unreadable, status(extension: [ demo_ext(nil) ])
  end

  def test_unreadable_when_value_boolean_is_the_string_false
    assert_equal :unreadable, status(extension: [ demo_ext("false") ])
  end

  def test_unreadable_when_value_boolean_is_the_string_true
    assert_equal :unreadable, status(extension: [ demo_ext("true") ])
  end

  def test_unreadable_when_value_boolean_is_zero
    assert_equal :unreadable, status(extension: [ demo_ext(0) ])
  end

  def test_unreadable_when_value_is_carried_under_another_key
    assert_equal :unreadable, status(extension: [ { "url" => DEMO_URL, "valueString" => "false" } ])
  end

  def test_unreadable_when_two_entries_agree_on_false
    assert_equal :unreadable, status(extension: [ demo_ext(false), demo_ext(false) ])
  end

  def test_unreadable_when_two_entries_agree_on_true
    assert_equal :unreadable, status(extension: [ demo_ext(true), demo_ext(true) ])
  end

  def test_unreadable_when_two_entries_disagree
    assert_equal :unreadable, status(extension: [ demo_ext(true), demo_ext(false) ])
    assert_equal :unreadable, status(extension: [ demo_ext(false), demo_ext(true) ])
  end

  def test_unreadable_when_extension_is_not_an_array
    [ demo_ext(false), demo_ext(true), "not an array", 42, nil ].each do |extension|
      assert_equal :unreadable, status(extension: extension), "extension #{extension.inspect}"
    end
  end

  def test_unreadable_when_name_is_nil_and_extension_is_false
    assert_equal :unreadable, status(name_text: nil, extension: [ demo_ext(false) ])
  end

  def test_unreadable_when_name_is_nil_and_extension_is_absent
    assert_equal :unreadable, status(name_text: nil, extension: [])
  end

  def test_unreadable_when_name_is_unusable_and_extension_is_false
    record = record_for("name" => "DEMO,PATIENT", "extension" => [ demo_ext(false) ])
    assert_nil record.name
    assert_equal :unreadable, demo_status_of(record)
  end

  # -- 3. NationalGpraReport ---------------------------------------------------

  def test_control_patient_not_flagged_is_in_every_qualifying_denominator
    report = report_for(F.qualifying_patient("P-DEMO-10", demo: false))

    QUALIFYING_LABELS.each do |label|
      assert report.in_denominator?("P-DEMO-10", label), "fixture should meet #{label}"
    end
    assert report.on_patient_list?("P-DEMO-10", NO_A1C)
  end

  def test_patient_flagged_by_extension_is_in_no_denominator
    assert_excluded_everywhere(F.qualifying_patient("P-DEMO-1", demo: true), "P-DEMO-1")
  end

  def test_patient_named_demo_patient_is_in_no_denominator
    resources = F.qualifying_patient("P-DEMO-3", name: F::DEMO_NAME, demo: false)
    assert_excluded_everywhere(resources, "P-DEMO-3")
  end

  def test_patient_named_demo_patient_without_extension_is_in_no_denominator
    assert_excluded_everywhere(F.qualifying_patient("P-DEMO-4", name: F::DEMO_NAME), "P-DEMO-4")
  end

  def test_demo_patient_is_left_out_of_result_counts_beside_a_counted_patient
    report = report_for(
      F.qualifying_patient("P-DEMO-1", demo: true) +
      F.qualifying_patient("P-DEMO-10", demo: false)
    )

    QUALIFYING_LABELS.each do |label|
      refute report.in_denominator?("P-DEMO-1", label), "DEMO patient is in the #{label} denominator"
      assert report.in_denominator?("P-DEMO-10", label)
    end
    report.results.each do |result|
      expected = report.parity_label(result) == "Depression Screening 12-17" ? 0 : 1
      assert_equal expected, result.denominator, "denominator count for #{report.parity_label(result)}"
    end
    assert_equal [ "P-DEMO-10" ], report.patient_list(NO_A1C).map(&:id)
  end

  def test_run_with_only_readable_statuses_is_complete
    report = report_for(
      F.qualifying_patient("P-DEMO-1", demo: true) +
      F.qualifying_patient("P-DEMO-3", name: F::DEMO_NAME) +
      F.qualifying_patient("P-DEMO-10", demo: false)
    )

    assert_equal true, report.complete?
    assert_equal 0, report.demo_status_unreadable_count
    assert_equal [], report.incomplete_reasons
  end

  def test_empty_run_is_complete
    report = report_for([])

    assert_equal true, report.complete?
    assert_equal 0, report.demo_status_unreadable_count
    assert_equal [], report.incomplete_reasons
  end

  def test_unreadable_patient_is_evaluated_as_before_and_marks_the_run_incomplete
    report = report_for(F.qualifying_patient("P-DEMO-2"))

    QUALIFYING_LABELS.each do |label|
      assert report.in_denominator?("P-DEMO-2", label), "unreadable patient was dropped from #{label}"
    end
    assert report.on_patient_list?("P-DEMO-2", NO_A1C)
    assert_equal false, report.complete?
    assert_equal 1, report.demo_status_unreadable_count
  end

  def test_two_unreadable_and_one_readable_patient_report_a_count_of_two
    report = report_for(
      F.qualifying_patient("P-DEMO-2") +
      F.qualifying_patient("P-DEMO-5", demo_extensions: [ F.demo_extension(false), F.demo_extension(false) ]) +
      F.qualifying_patient("P-DEMO-10", demo: false)
    )

    assert_equal false, report.complete?
    count = report.demo_status_unreadable_count
    assert_kind_of Integer, count
    assert_equal 2, count

    reasons = report.incomplete_reasons
    assert_kind_of Array, reasons
    assert_equal 1, reasons.size
    reason = reasons.first
    assert_kind_of String, reason
    assert_match(/(?<![\d.])2(?!\.?\d)/, reason, "reason must state the affected patient count")
    assert_includes reason, "DEMO status"
    assert_includes reason, "§1.2.1"

    glycemic = report.results.find { |result| report.parity_label(result) == "Poor Glycemic Control" }
    assert_equal 3, glycemic.denominator, "unreadable patients are not silently excluded"
  end

  def test_unreadable_count_covers_patients_outside_every_denominator
    bare = { "resourceType" => "Patient", "id" => "P-DEMO-6", "birthDate" => "1970-01-15" }
    report = report_for([ bare ] + F.qualifying_patient("P-DEMO-10", demo: false))

    assert_equal false, report.complete?
    assert_equal 1, report.demo_status_unreadable_count
    assert_match(/(?<![\d.])1(?!\.?\d)/, report.incomplete_reasons.first)
  end

  private

  def demo_ext(value) = F.demo_extension(value)

  def report_for(resources)
    REPORT.new(resources: resources, period: PERIOD)
  end

  def record_for(**attrs)
    patient = { "resourceType" => "Patient", "id" => "P-DEMO-9", "birthDate" => "1970-01-15" }.merge(attrs)
    Rook::Crs::Population.new([ patient ]).record("P-DEMO-9")
  end

  def status(extension: F::ABSENT, name_text: F::ORDINARY_NAME)
    attrs = {}
    attrs["extension"] = extension unless extension.equal?(F::ABSENT)
    attrs["name"] = [ { "text" => name_text } ] if name_text
    demo_status_of(record_for(**attrs))
  end

  def demo_status_of(record)
    flunk("missing Rook::Crs::PatientRecord#demo_status") unless record.respond_to?(:demo_status)

    record.demo_status
  end

  def assert_excluded_everywhere(resources, id)
    report = report_for(resources)

    REPORT::MEASURES.each_key do |label|
      refute report.in_denominator?(id, label), "DEMO patient is in the #{label} denominator"
      refute report.in_numerator?(id, label), "DEMO patient is in the #{label} numerator"
    end
    report.results.each do |result|
      assert_equal 0, result.denominator, "denominator count for #{report.parity_label(result)}"
      assert_equal 0, result.numerator, "numerator count for #{report.parity_label(result)}"
    end
    assert_empty report.patient_list(NO_A1C)
    refute report.on_patient_list?(id, NO_A1C)
  end
end
