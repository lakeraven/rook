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
  # demo_status reads name periods as of the end of the report period.
  AS_OF = PERIOD.end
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

  # How BGP matches the DEMO name is unverified, so a name that reads as
  # DEMO PATIENT without being exactly DEMO,PATIENT fails closed: never
  # :not_demo.
  def test_unreadable_when_a_name_only_starts_with_demo_patient
    [ "DEMO,PATIENTS", "DEMO,PATIENT A", "DEMO,PATIENT TWO", "demo, patients" ].each do |text|
      assert_equal :unreadable, status(name_text: text, extension: [ demo_ext(false) ]), "name #{text.inspect}"
    end
  end

  def test_unreadable_when_name_parts_only_start_with_demo_patient
    names = [ { "family" => "DEMO", "given" => [ "PATIENT", "A" ] } ]
    assert_equal :unreadable, name_status(names)
    assert_equal :unreadable, name_status([ { "family" => "Demo", "given" => [ "Patients" ] } ])
  end

  def test_unreadable_when_a_second_name_entry_only_starts_with_demo_patient
    names = [ { "use" => "official", "text" => F::ORDINARY_NAME }, { "use" => "usual", "text" => "DEMO,PATIENT TWO" } ]
    assert_equal :unreadable, name_status(names)
  end

  # Loose form: NFKC, format and control characters removed, full upcase,
  # letters only. A candidate whose loose form contains DEMOPATIENT or
  # PATIENTDEMO, without being a strict DEMO,PATIENT on the chosen entry, is
  # unreadable.
  LOOSE_DEMO_TEXTS = [
    "ZZDEMO,PATIENT", "TEST DEMO,PATIENT", "DEMO,PATIENT A", "DEMO PATIENT", "DEMO;PATIENT",
    "​DEMO,PATIENT", "﻿DEMO,PATIENT", "DEMO,​PATIENT", "DEMO，PATIENT",
    "Patient Demo", "demo,patıent", "\u0000DEMO,PATIENT", "DEMO,PATIENT\u0000",
    "ＤＥＭＯ,ＰＡＴＩＥＮＴ"
  ].freeze

  def test_unreadable_when_a_name_text_loosely_reads_demo_patient
    LOOSE_DEMO_TEXTS.each do |text|
      assert_equal :unreadable, status(name_text: text, extension: [ demo_ext(false) ]), "name #{text.inspect}"
    end
  end

  def test_unreadable_when_name_parts_loosely_read_demo_patient
    assert_equal :unreadable, name_status([ { "family" => "DEMO,", "given" => [ "PATIENT" ] } ])
    assert_equal :unreadable, name_status([ { "family" => "ZZDEMO", "given" => [ "PATIENT" ] } ])
  end

  def test_unreadable_when_an_entry_other_than_the_chosen_one_loosely_reads_demo_patient
    [ "ZZDEMO,PATIENT", "DEMO PATIENT", "Patient Demo", "​DEMO,PATIENT" ].each do |text|
      names = [ { "use" => "official", "text" => F::ORDINARY_NAME }, { "use" => "usual", "text" => text } ]
      assert_equal :unreadable, name_status(names), "second entry #{text.inspect}"
    end
  end

  def test_demo_flag_true_wins_over_a_loose_demo_name
    LOOSE_DEMO_TEXTS.each do |text|
      assert_equal :demo, status(name_text: text, extension: [ demo_ext(true) ]), "name #{text.inspect}"
    end
  end

  def test_not_demo_when_a_name_does_not_loosely_read_demo_patient
    [ "TESTFAMILY,ALPHA", "DEMOLITION,PATRICK" ].each do |text|
      assert_equal :not_demo, status(name_text: text, extension: [ demo_ext(false) ]), "name #{text.inspect}"
    end
  end

  # Strict form: ASCII-only upcase, so a dotless i is not an I.
  def test_strict_demo_name_upcases_ascii_letters_only
    assert_equal :demo, status(name_text: "demo,patient", extension: [ demo_ext(false) ])
    assert_equal :unreadable, status(name_text: "demo,patıent", extension: [ demo_ext(false) ])
    assert_equal :unreadable, name_status([ { "family" => "demo", "given" => [ "patıent" ] } ])
  end

  # Strict form strips ASCII spaces only: a NUL at either end is kept.
  def test_strict_demo_name_does_not_strip_a_nul
    assert_equal :demo, status(name_text: " DEMO,PATIENT ", extension: [ demo_ext(false) ])
    [ "\u0000DEMO,PATIENT", "DEMO,PATIENT\u0000", "DEMO,PATIENT \u0000" ].each do |text|
      assert_equal :unreadable, status(name_text: text, extension: [ demo_ext(false) ]), "name #{text.inspect}"
    end
    assert_equal :unreadable, name_status([ { "family" => "DEMO", "given" => [ "PATIENT\u0000" ] } ])
  end

  def test_demo_name_match_ignores_case_and_whitespace
    [
      "demo,patient", "Demo,Patient", "DEMO, PATIENT", "DEMO ,PATIENT", "DEMO,PATIENT ", "  demo ,  patient  ",
      "DEMO, PATIENT", " DEMO,PATIENT ", "DEMO,\tPATIENT", "DEMO, PATIENT"
    ].each do |text|
      assert_equal :demo, status(name_text: text, extension: [ demo_ext(false) ]), "name #{text.inspect}"
    end
  end

  def test_demo_when_name_parts_match_in_any_case
    assert_equal :demo, name_status([ { "family" => "Demo", "given" => [ "Patient" ] } ])
    assert_equal :demo, name_status([ { "family" => " demo ", "given" => [ " patient " ] } ])
  end

  # Every candidate of the chosen entry (text, and FAMILY,GIVEN parts, those
  # present) must be strictly DEMO,PATIENT: an entry that disagrees with
  # itself fails closed.
  def test_unreadable_when_name_parts_match_although_text_differs
    [ "PATIENT DEMO", "ROE,JANE", "Alva Test" ].each do |text|
      names = [ { "text" => text, "family" => "DEMO", "given" => [ "PATIENT" ] } ]
      assert_equal :unreadable, name_status(names), "text #{text.inspect}"
    end
  end

  def test_demo_when_text_and_name_parts_both_read_demo_patient
    names = [ { "text" => "DEMO, PATIENT", "family" => "DEMO", "given" => [ "PATIENT" ] } ]
    assert_equal :demo, name_status(names)
    assert_equal :demo, name_status([ { "use" => "official" }.merge(names.first) ])
  end

  def test_demo_flag_true_wins_over_a_chosen_entry_that_disagrees_with_itself
    [
      { "text" => "ROE,JANE", "family" => "DEMO", "given" => [ "PATIENT" ] },
      { "text" => "DEMO,PATIENT", "family" => "TESTFAMILY", "given" => [ "ALPHA" ] }
    ].each do |entry|
      record = record_for("name" => [ entry ], "extension" => [ demo_ext(true) ])
      assert_equal :demo, demo_status_of(record), "name entry #{entry.inspect}"
    end
  end

  def test_unreadable_when_only_a_reversed_text_reads_patient_demo
    assert_equal :unreadable, name_status([ { "text" => "Patient Demo" } ])
    assert_equal :unreadable, name_status([ { "text" => "PATIENT,DEMO" } ])
  end

  def test_unreadable_when_text_matches_although_name_parts_differ
    names = [ { "text" => "DEMO,PATIENT", "family" => "TESTFAMILY", "given" => [ "ALPHA" ] } ]
    assert_equal :unreadable, name_status(names)
    assert_equal :unreadable, name_status([ { "text" => "DEMO,PATIENT", "family" => "DEMO" } ])
    assert_equal :unreadable, name_status([ { "text" => "DEMO,PATIENT", "given" => [ "PATIENT" ] } ])
  end

  # The deciding entry makes the patient DEMO only while it is current at the
  # end of the report period: its use is not "old" and its period covers that
  # day. A DEMO,PATIENT name on an entry that is not current fails closed.
  def test_unreadable_when_the_chosen_demo_entry_has_use_old
    names = [ { "use" => "old", "text" => "DEMO,PATIENT" }, { "use" => "usual", "text" => "ROE,JANE" } ]
    assert_equal :unreadable, name_status(names)
    assert_equal :unreadable, name_status([ { "use" => "old", "text" => "demo, patient" } ])
    assert_equal :unreadable, name_status([ { "use" => "old", "family" => "DEMO", "given" => [ "PATIENT" ] } ])
  end

  def test_unreadable_when_the_demo_entry_ended_before_the_period_end_or_its_end_cannot_be_read
    [ "2001-01-01", "not a date" ].each do |ended|
      official = { "use" => "official", "text" => "DEMO,PATIENT", "period" => { "end" => ended } }
      assert_equal :unreadable, name_status([ official ]), "official entry, period.end #{ended.inspect}"
      first = { "family" => "DEMO", "given" => [ "PATIENT" ], "period" => { "start" => "1990-01-01", "end" => ended } }
      assert_equal :unreadable, name_status([ first ]), "first entry, period.end #{ended.inspect}"
    end
  end

  # An end after the report period end leaves the entry current (issue #246,
  # decision 4): a period.end no longer makes an entry not current by itself.
  def test_demo_when_the_demo_entry_ends_after_the_period_end
    official = { "use" => "official", "text" => "DEMO,PATIENT", "period" => { "end" => "2999-01-01" } }
    assert_equal :demo, name_status([ official ]), "official entry, period.end 2999-01-01"
    first = { "family" => "DEMO", "given" => [ "PATIENT" ], "period" => { "start" => "1990-01-01", "end" => "2999-01-01" } }
    assert_equal :demo, name_status([ first ]), "first entry, period.end 2999-01-01"
  end

  def test_demo_when_the_chosen_demo_entry_has_a_period_without_an_end
    official = { "use" => "official", "text" => "DEMO,PATIENT", "period" => { "start" => "1990-01-01" } }
    assert_equal :demo, name_status([ official ])
  end

  def test_demo_flag_true_wins_over_a_chosen_demo_entry_that_is_not_current
    [
      { "use" => "old", "text" => "DEMO,PATIENT" },
      { "use" => "official", "text" => "DEMO,PATIENT", "period" => { "end" => "2001-01-01" } }
    ].each do |entry|
      record = record_for("name" => [ entry ], "extension" => [ demo_ext(true) ])
      assert_equal :demo, demo_status_of(record), "name entry #{entry.inspect}"
    end
  end

  # Only the chosen entry (the one #name uses) can make the patient DEMO. A
  # strict DEMO,PATIENT on any other entry fails closed.
  def test_unreadable_when_a_usual_entry_matches_beside_an_official_ordinary_one
    names = [
      { "use" => "official", "family" => "TESTFAMILY", "given" => [ "ALPHA" ] },
      { "use" => "usual", "family" => "DEMO", "given" => [ "PATIENT" ] }
    ]
    assert_equal :unreadable, name_status(names)
    assert_equal :unreadable, name_status(names.reverse)
  end

  def test_unreadable_when_only_a_later_entry_that_is_not_chosen_matches
    names = [ { "text" => F::ORDINARY_NAME }, { "use" => "old", "text" => "demo, patient" } ]
    assert_equal :unreadable, name_status(names)
    official = [ { "use" => "official", "text" => F::ORDINARY_NAME }, { "use" => "old", "text" => "DEMO,PATIENT" } ]
    assert_equal :unreadable, name_status(official)
    assert_equal :unreadable, name_status(official.reverse)
  end

  def test_unreadable_when_a_second_official_entry_matches
    names = [ { "use" => "official", "text" => F::ORDINARY_NAME }, { "use" => "official", "text" => "DEMO,PATIENT" } ]
    assert_equal :unreadable, name_status(names)
    assert_equal :unreadable, name_status(names.reverse)
  end

  def test_demo_flag_true_wins_over_a_demo_name_on_an_entry_that_is_not_chosen
    names = [ { "use" => "official", "text" => F::ORDINARY_NAME }, { "use" => "usual", "text" => "DEMO,PATIENT" } ]
    record = record_for("name" => names, "extension" => [ demo_ext(true) ])
    assert_equal :demo, demo_status_of(record)
  end

  def test_demo_when_the_official_entry_matches_beside_an_ordinary_one
    names = [
      { "use" => "usual", "text" => F::ORDINARY_NAME },
      { "use" => "official", "family" => "DEMO", "given" => [ "PATIENT" ] }
    ]
    assert_equal :demo, name_status(names)
    assert_equal :demo, name_status(names.reverse)
  end

  # With no official entry the current entries whose use is absent or usual
  # decide together, wherever they sit in the array (issue #246, decision 2).
  def test_demo_when_the_only_usual_entry_matches_and_no_entry_is_official
    assert_equal :demo, name_status([ { "use" => "usual", "family" => "DEMO", "given" => [ "PATIENT" ] } ])
    names = [ { "use" => "usual", "text" => "DEMO,PATIENT" }, { "use" => "old", "text" => F::ORDINARY_NAME } ]
    assert_equal :demo, name_status(names)
    assert_equal :demo, name_status(names.reverse), "array order must not decide"
  end

  def test_unreadable_when_a_first_entry_with_use_nickname_matches
    assert_equal :unreadable, name_status([ { "use" => "nickname", "text" => "demo, patient" } ])
  end

  # Array order never decides (issue #246, decision 2): an unlabelled DEMO
  # entry before an unlabelled near match, or before a malformed entry, reads
  # the same as the reverse order below.
  def test_unreadable_when_the_demo_name_precedes_a_near_match_or_malformed_entry
    near = [ { "text" => "DEMO,PATIENT" }, { "text" => "DEMO,PATIENT TWO" } ]
    assert_equal :unreadable, name_status(near)
    malformed = [ { "text" => "DEMO,PATIENT" }, { "family" => "TESTFAMILY", "given" => "ALPHA" } ]
    assert_equal :unreadable, name_status(malformed)
  end

  def test_unreadable_when_the_demo_name_follows_a_chosen_near_match_or_malformed_entry
    near = [ { "text" => "DEMO,PATIENT TWO" }, { "text" => "DEMO,PATIENT" } ]
    assert_equal :unreadable, name_status(near)
    malformed = [ { "family" => "TESTFAMILY", "given" => "ALPHA" }, { "text" => "DEMO,PATIENT" } ]
    assert_equal :unreadable, name_status(malformed)
  end

  def test_not_demo_when_every_name_entry_is_ordinary
    names = [
      { "use" => "official", "family" => "TESTFAMILY", "given" => [ "ALPHA", "BETA" ] },
      { "use" => "usual", "text" => "TESTFAMILY,AL" }
    ]
    assert_equal :not_demo, name_status(names)
  end

  def test_unreadable_when_name_is_not_an_array
    [ { "text" => F::ORDINARY_NAME }, F::ORDINARY_NAME, 7 ].each do |name|
      assert_equal :unreadable, name_status(name), "name #{name.inspect}"
    end
  end

  def test_unreadable_when_a_name_entry_is_malformed
    malformed_name_entries.each do |entry|
      assert_equal :unreadable, name_status([ entry ]), "name entry #{entry.inspect}"
    end
  end

  def test_unreadable_when_a_name_entry_other_than_the_chosen_one_is_malformed
    malformed_name_entries.each do |entry|
      names = [ { "use" => "official", "text" => F::ORDINARY_NAME }, entry.merge("use" => "usual") ]
      assert_equal :unreadable, name_status(names), "second name entry #{entry.inspect}"
    end
  end

  def test_unreadable_when_no_name_entry_gives_a_candidate
    [ [], [ {} ], [ { "use" => "official" } ], [ { "text" => "   " } ], [ { "given" => [] } ] ].each do |names|
      assert_equal :unreadable, name_status(names), "name #{names.inspect}"
    end
  end

  def test_invalid_utf8_in_a_name_is_unreadable_and_does_not_raise
    [ "DEMO,PATIENT\xFF", "TESTFAMILY,\xFFALPHA", "\xC3" ].each do |text|
      assert_equal :unreadable, name_status([ { "text" => text } ]), "text #{text.inspect}"
    end
    assert_equal :unreadable, name_status([ { "family" => "TEST\xFFFAMILY", "given" => [ "ALPHA" ] } ])
    assert_equal :unreadable, name_status([ { "family" => "TESTFAMILY", "given" => [ "AL\xFFPHA" ] } ])
  end

  # Array order never decides (issue #246, decision 2): same answer as the
  # reverse order below.
  def test_demo_name_before_an_invalid_utf8_entry_is_unreadable
    names = [ { "family" => "DEMO", "given" => [ "PATIENT" ] }, { "text" => "TESTFAMILY,\xFFALPHA" } ]
    assert_equal :unreadable, name_status(names)
  end

  def test_demo_name_after_a_chosen_invalid_utf8_entry_is_unreadable
    names = [ { "text" => "TESTFAMILY,\xFFALPHA" }, { "family" => "DEMO", "given" => [ "PATIENT" ] } ]
    assert_equal :unreadable, name_status(names)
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

  # The flag entry carries valueBoolean and no other value[x].
  def test_unreadable_when_the_flag_entry_also_carries_another_value_key
    [ false, true ].each do |flag|
      { "valueString" => "false", "valueCode" => "N", "valueInteger" => 0, "valueDateTime" => nil }.each do |key, value|
        entry = demo_ext(flag).merge(key => value)
        assert_equal :unreadable, status(extension: [ entry ]), "flag #{flag} beside #{key}"
      end
    end
  end

  def test_demo_name_wins_over_a_flag_entry_with_another_value_key
    entry = demo_ext(false).merge("valueString" => "false")
    assert_equal :demo, status(name_text: "DEMO,PATIENT", extension: [ entry ])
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
    assert_includes reason, "DEMO status"
    assert_includes reason, "§1.2.1"
    assert_match(/(?<![\d.])2(?!\.?\d)/, reason, "reason must state the affected patient count")
    assert_includes reason, "DEMO status"
    assert_includes reason, "§1.2.1"
    refute_includes reason, "must supply", "reason must not claim the extension is missing"

    glycemic = report.results.find { |result| report.parity_label(result) == "Poor Glycemic Control" }
    assert_equal 3, glycemic.denominator, "unreadable patients are not silently excluded"
  end

  # The count is the patients the unread status can affect: an unreadable
  # patient in no denominator changes no count.
  def test_unreadable_patient_outside_every_denominator_neither_counts_nor_marks_the_run_incomplete
    report = report_for([ bare_patient("P-DEMO-6") ] + F.qualifying_patient("P-DEMO-10", demo: false))

    assert_in_no_denominator(report, "P-DEMO-6")
    assert_equal true, report.complete?
    assert_equal 0, report.demo_status_unreadable_count
    assert_equal [], report.incomplete_reasons
  end

  def test_unreadable_count_leaves_out_patients_outside_every_denominator
    report = report_for([ bare_patient("P-DEMO-6") ] + F.qualifying_patient("P-DEMO-2"))

    assert_in_no_denominator(report, "P-DEMO-6")
    assert_equal false, report.complete?
    assert_equal 1, report.demo_status_unreadable_count
    assert_equal 1, report.incomplete_reasons.size
    reason = report.incomplete_reasons.first
    assert_match(/(?<![\d.])1(?!\.?\d)/, reason)
    assert_includes reason, "DEMO status"
    assert_includes reason, "§1.2.1"
    refute_includes reason, "must supply", "reason must not claim the extension is missing"
  end

  # A patient whose flag is present and false, unreadable by name alone, is
  # counted: the reason cannot say the extension must be supplied.
  def test_reason_for_a_name_only_unreadable_patient_does_not_claim_a_missing_extension
    names = [ { "use" => "old", "text" => "DEMO,PATIENT" }, { "use" => "usual", "text" => "ROE,JANE" } ]
    resources = F.qualifying_patient("P-DEMO-7", demo: false).map do |resource|
      resource["resourceType"] == "Patient" ? resource.merge("name" => names) : resource
    end
    report = report_for(resources)

    assert report.in_denominator?("P-DEMO-7", GLYCEMIC), "unreadable patient was dropped"
    assert_equal false, report.complete?
    assert_equal 1, report.demo_status_unreadable_count
    reason = report.incomplete_reasons.first
    assert_match(/(?<![\d.])1(?!\.?\d)/, reason)
    assert_includes reason, "DEMO status"
    assert_includes reason, "§1.2.1"
    refute_includes reason, "must supply"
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

  # DEMO status for a raw Patient.name value beside a readable false flag,
  # so only the name decides.
  def name_status(name)
    demo_status_of(record_for("name" => name, "extension" => [ demo_ext(false) ]))
  end

  def malformed_name_entries
    [
      { "text" => 9, "family" => "TESTFAMILY", "given" => [ "ALPHA" ] },
      { "text" => [ F::ORDINARY_NAME ] },
      { "text" => F::ORDINARY_NAME, "family" => 7 },
      { "family" => [ "TESTFAMILY" ], "given" => [ "ALPHA" ] },
      { "family" => "TESTFAMILY", "given" => "ALPHA" },
      { "family" => "DEMO", "given" => "PATIENT" },
      { "family" => "TESTFAMILY", "given" => [ "ALPHA", 3 ] },
      { "text" => F::ORDINARY_NAME, "given" => { "0" => "ALPHA" } }
    ]
  end

  def bare_patient(id)
    { "resourceType" => "Patient", "id" => id, "birthDate" => "1970-01-15" }
  end

  def assert_in_no_denominator(report, id)
    REPORT::MEASURES.each_key do |label|
      refute report.in_denominator?(id, label), "fixture bug: #{id} is in the #{label} denominator"
    end
  end

  def demo_status_of(record)
    flunk("missing Rook::Crs::PatientRecord#demo_status") unless record.respond_to?(:demo_status)

    record.demo_status(AS_OF)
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
