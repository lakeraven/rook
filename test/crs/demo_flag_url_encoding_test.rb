# frozen_string_literal: true

require "test_helper"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# CRS 26.0 §1.2.1, issue #246. The owner's ruling: "An extension entry whose
# url isn't a readable string makes the DEMO flag unreadable, and an
# unreadable flag never clears a patient." A readable string is a valid UTF-8
# String, or an ASCII-only String in another ASCII-compatible encoding.
class DemoFlagUrlEncodingTest < Minitest::Test
  F = DemoPatientFixture
  OTHER_URL = "https://terminology.lakeraven.com/StructureDefinition/synthetic-other"

  # -- Unreadable url on any extension entry makes the flag unreadable ---------

  def test_unreadable_when_a_true_flag_url_is_utf16_after_a_false_flag
    assert_equal :unreadable, status([ F.demo_extension(false), utf16_flag(true) ])
  end

  def test_unreadable_when_a_true_flag_url_has_an_invalid_byte_after_a_false_flag
    assert_equal :unreadable, status([ F.demo_extension(false), invalid_byte_flag(true) ])
  end

  def test_unreadable_when_a_utf16_true_flag_url_comes_before_a_false_flag
    assert_equal :unreadable, status([ utf16_flag(true), F.demo_extension(false) ])
  end

  def test_unreadable_when_an_invalid_byte_true_flag_url_comes_before_a_false_flag
    assert_equal :unreadable, status([ invalid_byte_flag(true), F.demo_extension(false) ])
  end

  def test_unreadable_when_another_entry_has_a_utf16_url
    other = { "url" => OTHER_URL.encode(Encoding::UTF_16LE), "valueCode" => "x" }

    assert_equal :unreadable, status([ F.demo_extension(false), other ])
  end

  def test_report_keeps_and_counts_a_patient_whose_true_flag_url_is_utf16
    resources = F.qualifying_patient("P-URL-1", demo_extensions: [ F.demo_extension(false), utf16_flag(true) ])
    report = Rook::Crs::NationalGpraReport.new(resources: resources, period: F::PERIOD)

    assert_equal true, report.in_denominator?("P-URL-1", "Poor Glycemic Control")
    assert_equal 1, report.demo_status_unreadable_count
    assert_equal false, report.complete?
  end

  # -- Guards: readable urls keep today's reading -------------------------------

  def test_a_lone_false_flag_reads_not_demo_for_an_ordinary_name
    assert_equal :not_demo, status([ F.demo_extension(false) ])
  end

  def test_a_us_ascii_flag_url_is_readable
    flag = F.demo_extension(false).merge("url" => F::DEMO_EXT_URL.dup.force_encoding(Encoding::US_ASCII))

    assert_equal :not_demo, status([ flag ])
  end

  def test_a_true_flag_with_a_demo_name_reads_demo
    assert_equal :demo, status([ F.demo_extension(true) ], name: F::DEMO_NAME)
  end

  private

  def utf16_flag(value)
    F.demo_extension(value).merge("url" => F::DEMO_EXT_URL.encode(Encoding::UTF_16LE))
  end

  def invalid_byte_flag(value)
    F.demo_extension(value).merge("url" => "#{F::DEMO_EXT_URL}\xFF".dup.force_encoding(Encoding::UTF_8))
  end

  def status(extensions, name: F::ORDINARY_NAME)
    resources = F.qualifying_patient("P-URL-9", name: name, demo_extensions: extensions)
    Rook::Crs::Population.new(resources).record("P-URL-9").demo_status(F::PERIOD.end)
  end
end
