# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# CRS 26.0 §1.2.1 (docs/measures/populations.md): a DEMO,PATIENT name decides
# DEMO only on a Patient.name entry that is an unambiguous official (or usual,
# or unlabelled) name, current at the end of the report period. Anything else
# fails closed: the patient reads :unreadable, stays in its denominators and
# the run is not complete.
class DemoNameEntryCurrencyTest < Minitest::Test
  F = DemoPatientFixture
  DEMO = F::DEMO_NAME
  # demo_status reads name periods as of the end of the report period.
  AS_OF = F::PERIOD.end
  OTHER = "ROE,JANE"
  QUALIFYING_LABELS = [
    "Diabetes: Glycemic Control", "Poor Glycemic Control", "Good Glycemic Control",
    "Controlling High Blood Pressure", "Depression Screening 18+"
  ].freeze

  NON_DECIDING_USES = %w[maiden nickname temp anonymous].freeze
  INVALID_USES = [ "OLD", "Official", [ "old" ], [ "official" ], 7, "" ].freeze

  # -- 1. A use that is not official or usual does not decide ------------------

  def test_unreadable_when_the_chosen_demo_entry_has_a_use_that_is_not_official_or_usual
    NON_DECIDING_USES.each do |use|
      assert_equal :unreadable, name_status([ demo_entry("use" => use) ]), "use #{use.inspect}, single entry"
    end
  end

  def test_unreadable_when_the_chosen_demo_entry_has_such_a_use_beside_a_usual_ordinary_entry
    NON_DECIDING_USES.each do |use|
      names = [ demo_entry("use" => use), { "use" => "usual", "text" => OTHER } ]
      assert_equal :unreadable, name_status(names), "use #{use.inspect} beside a usual #{OTHER} entry"
    end
  end

  # -- 2. An invalid use does not decide ---------------------------------------

  def test_unreadable_when_the_chosen_demo_entry_has_an_invalid_use
    INVALID_USES.each do |use|
      assert_equal :unreadable, name_status([ demo_entry("use" => use) ]), "invalid use #{use.inspect}"
    end
  end

  # -- 3. A period that has not started, or cannot be read, does not decide ----

  def test_unreadable_when_the_chosen_demo_entry_starts_in_the_far_future
    names = [ demo_entry("period" => { "start" => "2999-01-01" }) ]
    assert_equal :unreadable, name_status(names), "period.start 2999-01-01"
  end

  def test_unreadable_when_the_chosen_demo_entry_has_an_unparseable_start
    names = [ demo_entry("period" => { "start" => "not a date" }) ]
    assert_equal :unreadable, name_status(names), "period.start \"not a date\""
  end

  def test_unreadable_when_the_chosen_demo_entry_starts_three_days_after_the_period_end
    start = (AS_OF + 3).iso8601
    names = [ demo_entry("period" => { "start" => start }) ]
    assert_equal :unreadable, name_status(names), "period.start #{start} (period end + 3)"
  end

  # -- 4. Two official entries are ambiguous -----------------------------------

  def test_unreadable_when_a_second_official_entry_is_ordinary
    names = [ demo_entry("use" => "official"), { "use" => "official", "text" => OTHER } ]
    assert_equal :unreadable, name_status(names), "official #{DEMO} then official #{OTHER}"
  end

  def test_unreadable_when_two_official_entries_both_read_demo_patient
    names = [ demo_entry("use" => "official"), demo_entry("use" => "official") ]
    assert_equal :unreadable, name_status(names), "two official #{DEMO} entries"
  end

  # -- 5. Regression guards: these still decide DEMO ---------------------------

  def test_demo_when_use_is_absent
    assert_equal :demo, name_status([ demo_entry ]), "use absent"
  end

  def test_demo_when_use_is_official
    assert_equal :demo, name_status([ demo_entry("use" => "official") ]), "use official, only official entry"
  end

  # Array order never decides (issue #246, decision 2): a nickname entry is
  # not a candidate, so the usual entry decides wherever it sits.
  def test_demo_when_the_only_usual_entry_reads_demo_and_no_entry_is_official
    assert_equal :demo, name_status([ demo_entry("use" => "usual") ]), "use usual, single entry"
    names = [ demo_entry("use" => "usual"), { "use" => "nickname", "text" => OTHER } ]
    assert_equal :demo, name_status(names), "use usual first, no official entry"
    assert_equal :demo, name_status(names.reverse), "use usual last, no official entry"
  end

  def test_demo_when_the_period_started_in_the_past
    names = [ demo_entry("period" => { "start" => "1990-01-01" }) ]
    assert_equal :demo, name_status(names), "period.start 1990-01-01"
  end

  def test_demo_when_the_period_starts_on_the_period_end
    start = AS_OF.iso8601
    names = [ demo_entry("period" => { "start" => start }) ]
    assert_equal :demo, name_status(names), "period.start #{start} (period end)"
  end

  def test_demo_flag_true_wins_over_every_entry_that_does_not_decide
    non_deciding_names.each do |label, names|
      assert_equal :demo, name_status(names, flag: true), "flag true with #{label}"
    end
  end

  # -- 6. Report level ---------------------------------------------------------

  def test_patient_with_a_maiden_demo_name_stays_in_every_qualifying_denominator
    names = [ demo_entry("use" => "maiden"), { "use" => "usual", "text" => OTHER } ]
    report = report_for(with_names(F.qualifying_patient("P-CUR-1", demo: false), names))
    ordinary = report_for(F.qualifying_patient("P-CUR-2", demo: false))

    QUALIFYING_LABELS.each do |label|
      assert_equal true, ordinary.in_denominator?("P-CUR-2", label), "fixture should meet #{label}"
      assert_equal true, report.in_denominator?("P-CUR-1", label),
        "maiden #{DEMO} patient was dropped from the #{label} denominator"
    end
    assert_equal denominators(ordinary), denominators(report), "denominators differ from an ordinary patient's"
  end

  def test_run_with_a_maiden_demo_name_is_not_complete
    names = [ demo_entry("use" => "maiden"), { "use" => "usual", "text" => OTHER } ]
    report = report_for(with_names(F.qualifying_patient("P-CUR-1", demo: false), names))

    assert_equal false, report.complete?, "run with a maiden #{DEMO} name reads complete"
    assert_equal 1, report.demo_status_unreadable_count, "unreadable count for a maiden #{DEMO} name"
  end

  private

  def demo_entry(extra = {})
    { "text" => DEMO }.merge(extra)
  end

  # Every non-deciding Patient.name from sections 1-4, keyed by a case label.
  def non_deciding_names
    cases = {}
    (NON_DECIDING_USES + INVALID_USES).each { |use| cases["use #{use.inspect}"] = [ demo_entry("use" => use) ] }
    [ "2999-01-01", "not a date", (AS_OF + 3).iso8601 ].each do |start|
      cases["period.start #{start.inspect}"] = [ demo_entry("period" => { "start" => start }) ]
    end
    cases["two official entries, second ordinary"] =
      [ demo_entry("use" => "official"), { "use" => "official", "text" => OTHER } ]
    cases["two official #{DEMO} entries"] = [ demo_entry("use" => "official"), demo_entry("use" => "official") ]
    cases
  end

  # DEMO status for a raw Patient.name beside a readable DPST flag.
  def name_status(name, flag: false)
    patient = { "resourceType" => "Patient", "id" => "P-CUR-9", "birthDate" => "1970-01-15",
                "name" => name, "extension" => [ F.demo_extension(flag) ] }
    Rook::Crs::Population.new([ patient ]).record("P-CUR-9").demo_status(AS_OF)
  end

  def with_names(resources, names)
    resources.map do |resource|
      resource["resourceType"] == "Patient" ? resource.merge("name" => names) : resource
    end
  end

  def report_for(resources)
    Rook::Crs::NationalGpraReport.new(resources: resources, period: F::PERIOD)
  end

  def denominators(report)
    report.results.to_h { |result| [ report.parity_label(result), result.denominator ] }
  end
end
