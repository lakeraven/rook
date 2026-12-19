# frozen_string_literal: true

require "test_helper"
require "date"
require "minitest/mock"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# CRS 26.0 §1.2.1, issue #246. The owner's decision: "Any doubt reads
# unreadable, which keeps the patient counted and marks the run incomplete.
# DEMO is decided only from one clear name." The DPST flag rule is unchanged:
# one true flag makes the patient DEMO whatever the names say.
#
# "unreadable" below: demo_status(as_of) is :unreadable with a false flag and
# :demo with a true flag. as_of is the end of the report period.
class DemoNameDecisionsTest < Minitest::Test
  F = DemoPatientFixture
  AS_OF = Date.new(2025, 12, 31)
  DEMO = F::DEMO_NAME
  ORDINARY = F::ORDINARY_NAME
  OTHER = "TESTFAMILY,BETA"
  ABSENT_REASON = { "extension" => [ { "url" => "http://hl7.org/fhir/StructureDefinition/data-absent-reason",
                                       "valueCode" => "unknown" } ] }.freeze
  QUALIFYING_LABELS = [
    "Diabetes: Glycemic Control", "Poor Glycemic Control", "Good Glycemic Control",
    "Controlling High Blood Pressure", "Depression Screening 18+"
  ].freeze

  # -- Interface: the report period end is a required argument -----------------

  def test_demo_status_takes_the_period_end
    assert_equal :demo, record([ demo ]).demo_status(AS_OF)
    assert_equal :not_demo, record([ ordinary ]).demo_status(AS_OF)
    assert_equal true, record([ demo ]).demo?(AS_OF)
    assert_equal false, record([ ordinary ]).demo?(AS_OF)
  end

  def test_demo_status_without_the_period_end_raises
    assert_raises(ArgumentError) { record([ demo ]).demo_status }
    assert_raises(ArgumentError) { record([ demo ]).demo? }
  end

  # -- 1. Period parsing --------------------------------------------------------

  MALFORMED_DATES = [
    "2025", "2025-03", "2025-1-5", "2025-02-30", "20250105", " 2025-01-05", "2025-01-05 ", "2025-01-05\n",
    "2025-01-05junk", "2025-01-05T10:00", "January 5 2025", "", 20_250_105, [ "2025-01-05" ],
    { "value" => "2025-01-05" }
  ].freeze
  VALID_DATES = [ "2025-01-05", "2025-01-05T10:00:00Z", "2025-01-05T10:00:00.123+05:30" ].freeze
  MALFORMED_PERIODS = [ "2025-01-05", 2025, [], [ { "start" => "2025-01-05" } ], true ].freeze

  def test_unreadable_when_the_demo_entry_has_a_malformed_period_date
    MALFORMED_DATES.product(%w[start end]).each do |value, key|
      assert_unreadable [ demo("period" => { key => value }) ], "DEMO entry, period.#{key} #{value.inspect}"
    end
  end

  def test_unreadable_when_an_ordinary_sibling_has_a_malformed_period_date
    MALFORMED_DATES.product(%w[start end], [ nil, "old", "usual" ]).each do |value, key, use|
      sibling = ordinary(OTHER, "period" => { key => value })
      sibling["use"] = use if use
      label = "sibling use #{use.inspect}, period.#{key} #{value.inspect}"
      assert_unreadable [ ordinary(ORDINARY, "use" => "official"), sibling ], label
      assert_unreadable [ sibling, ordinary(ORDINARY, "use" => "official") ], "#{label}, sibling first"
    end
  end

  def test_unreadable_when_a_malformed_date_sits_beside_a_valid_one
    assert_unreadable [ demo("period" => { "start" => "2025-01-05", "end" => "2026" }) ], "valid start, partial end"
    assert_unreadable [ demo("period" => { "start" => "2025-1-5", "end" => "2026-06-30" }) ], "bad start, valid end"
  end

  def test_unreadable_when_a_period_is_not_a_hash
    MALFORMED_PERIODS.each do |period|
      assert_unreadable [ demo("period" => period) ], "DEMO entry, period #{period.inspect}"
      names = [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "old", "period" => period) ]
      assert_unreadable names, "ordinary sibling, period #{period.inspect}"
    end
  end

  def test_valid_dates_and_date_times_are_read
    VALID_DATES.each do |value|
      assert_equal :demo, status([ demo("period" => { "start" => value }) ]), "DEMO entry, period.start #{value}"
      assert_equal :demo, status([ demo("period" => { "end" => value }) ], as_of: Date.new(2025, 1, 5)),
        "DEMO entry, period.end #{value} on the as_of day"
      assert_equal :unreadable, status([ demo("period" => { "end" => value }) ], as_of: Date.new(2025, 1, 6)),
        "DEMO entry, period.end #{value} the day before as_of"
      %w[start end].each do |key|
        names = [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "old", "period" => { key => value }) ]
        assert_equal :not_demo, status(names), "ordinary sibling, period.#{key} #{value}"
      end
    end
  end

  def test_a_nil_start_or_end_is_absent
    assert_equal :demo, status([ demo("period" => { "start" => nil, "end" => nil }) ])
    assert_equal :demo, status([ demo("period" => { "start" => "2025-01-05", "end" => nil }) ])
    assert_equal :demo, status([ demo("period" => { "start" => nil, "end" => "2026-06-30" }) ])
    assert_equal :demo, status([ demo("period" => {}) ])
    assert_equal :not_demo, status([ ordinary(ORDINARY, "period" => { "start" => nil, "end" => nil }) ])
  end

  # -- 2. Array order never decides ---------------------------------------------

  def test_unreadable_when_usual_and_unlabelled_entries_disagree_in_both_orders
    names = [ demo("use" => "usual"), ordinary ]
    assert_unreadable names, "usual DEMO, unlabelled ordinary"
    assert_unreadable names.reverse, "unlabelled ordinary, usual DEMO"
  end

  def test_unreadable_when_two_usual_entries_disagree_in_both_orders
    names = [ ordinary(ORDINARY, "use" => "usual"), demo("use" => "usual") ]
    assert_unreadable names, "usual ordinary, usual DEMO"
    assert_unreadable names.reverse, "usual DEMO, usual ordinary"
  end

  def test_unreadable_when_two_unlabelled_entries_disagree_in_both_orders
    names = [ demo, ordinary ]
    assert_unreadable names, "unlabelled DEMO, unlabelled ordinary"
    assert_unreadable names.reverse, "unlabelled ordinary, unlabelled DEMO"
  end

  def test_demo_when_every_candidate_reads_demo
    assert_equal :demo, status([ demo("use" => "usual"), demo("use" => "usual") ]), "two usual DEMO entries"
    assert_equal :demo, status([ demo("use" => "usual"), demo ]), "usual DEMO, unlabelled DEMO"
    parts = { "family" => "demo", "given" => [ "patient" ] }
    assert_equal :demo, status([ demo, parts ]), "unlabelled DEMO text, unlabelled DEMO parts"
  end

  def test_demo_when_the_only_candidate_reads_demo_beside_a_nickname_in_both_orders
    names = [ demo, ordinary(ORDINARY, "use" => "nickname") ]
    assert_equal :demo, status(names), "unlabelled DEMO, nickname ordinary"
    assert_equal :demo, status(names.reverse), "nickname ordinary, unlabelled DEMO"
  end

  def test_unreadable_in_every_order_of_usual_ordinary_unlabelled_demo_and_old_ordinary
    [ ordinary(ORDINARY, "use" => "usual"), demo, ordinary(OTHER, "use" => "old") ].permutation.each do |names|
      assert_unreadable names, "order #{names.map { |entry| [ entry['use'], entry['text'] ] }.inspect}"
    end
  end

  def test_not_demo_in_every_order_when_every_entry_is_ordinary
    [ ordinary(ORDINARY, "use" => "usual"), ordinary(OTHER), ordinary("TESTFAMILY,GAMMA", "use" => "old") ]
      .permutation.each do |names|
        assert_equal :not_demo, status(names), "order #{names.map { |entry| entry['text'] }.inspect}"
      end
  end

  def test_the_single_official_entry_alone_decides
    names = [ demo("use" => "official"), ordinary(ORDINARY, "use" => "usual"), ordinary(OTHER) ]
    names.permutation.each do |order|
      assert_equal :demo, status(order), "official DEMO beside ordinary usual and unlabelled entries"
    end
  end

  def test_unreadable_when_the_official_entry_is_ordinary_and_a_usual_sibling_reads_demo
    names = [ ordinary(ORDINARY, "use" => "official"), demo("use" => "usual") ]
    assert_unreadable names, "official ordinary, usual DEMO"
    assert_unreadable names.reverse, "usual DEMO, official ordinary"
  end

  # -- 3. Siblings ----------------------------------------------------------------

  NON_HASH_ENTRIES = [ "TESTFAMILY,BETA", nil, 7, [], [ { "text" => "TESTFAMILY,BETA" } ] ].freeze
  MALFORMED_USES = [ "Official", "OLD", "", " usual", "usual ", "nick-name", 1, [], {}, true ].freeze

  def test_unreadable_when_any_entry_is_not_a_hash
    NON_HASH_ENTRIES.each do |stray|
      assert_unreadable [ ordinary, stray ], "ordinary entry then #{stray.inspect}"
      assert_unreadable [ stray, ordinary ], "#{stray.inspect} then ordinary entry"
      assert_unreadable [ demo("use" => "official"), stray ], "official DEMO entry then #{stray.inspect}"
      assert_unreadable [ stray, demo ], "#{stray.inspect} then unlabelled DEMO entry"
    end
  end

  def test_unreadable_when_any_entry_has_a_malformed_use
    MALFORMED_USES.each do |use|
      assert_unreadable [ ordinary(ORDINARY, "use" => use) ], "only entry, use #{use.inspect}"
      names = [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => use) ]
      assert_unreadable names, "ordinary sibling, use #{use.inspect}"
      assert_unreadable names.reverse, "ordinary sibling first, use #{use.inspect}"
      assert_unreadable [ demo("use" => "official"), ordinary(OTHER, "use" => use) ],
        "sibling of an official DEMO entry, use #{use.inspect}"
    end
  end

  def test_an_unknown_lower_case_use_is_not_malformed_and_not_a_candidate
    assert_equal :not_demo, status([ ordinary, ordinary(OTHER, "use" => "foo") ]), "ordinary entry with use foo"
    assert_equal :demo, status([ demo, ordinary(OTHER, "use" => "foo") ]), "unlabelled DEMO beside use foo"
    assert_equal :demo, status([ ordinary(OTHER, "use" => "foo"), demo ]), "use foo then unlabelled DEMO"
    assert_unreadable [ demo("use" => "foo") ], "DEMO only on an entry with use foo"
    assert_unreadable [ demo("use" => "foo"), ordinary ], "DEMO with use foo beside an ordinary candidate"
  end

  def test_unreadable_when_a_period_carries_a_primitive_extension
    %w[_start _end].each do |key|
      assert_unreadable [ demo("period" => { key => ABSENT_REASON }) ], "DEMO entry, period.#{key}"
      assert_unreadable [ demo("period" => { "start" => "2025-01-05", key => ABSENT_REASON }) ],
        "DEMO entry, period.start and period.#{key}"
      names = [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "old", "period" => { key => ABSENT_REASON }) ]
      assert_unreadable names, "ordinary sibling, period.#{key}"
      assert_unreadable names.reverse, "ordinary sibling first, period.#{key}"
    end
  end

  def test_unreadable_when_two_entries_are_official
    ended = { "period" => { "end" => "2001-01-01" } }
    {
      "both DEMO" => [ demo("use" => "official"), demo("use" => "official") ],
      "both ordinary" => [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "official") ],
      "DEMO and ordinary" => [ demo("use" => "official"), ordinary(ORDINARY, "use" => "official") ],
      "both DEMO, one ended" => [ demo("use" => "official"), demo({ "use" => "official" }.merge(ended)) ],
      "DEMO, and an ended ordinary" => [ demo("use" => "official"), ordinary(ORDINARY, { "use" => "official" }.merge(ended)) ],
      "ordinary, and an ended ordinary" =>
        [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, { "use" => "official" }.merge(ended)) ]
    }.each do |label, names|
      assert_unreadable names, "two official entries: #{label}"
      assert_unreadable names.reverse, "two official entries, reversed: #{label}"
    end
  end

  # -- 4. Currency at the report period end ---------------------------------------

  def test_an_entry_starting_on_the_period_end_is_current
    assert_equal :demo, status([ demo("period" => { "start" => "2025-12-31" }) ])
    assert_equal :demo, status([ demo("period" => { "start" => "2025-12-31T23:59:59Z" }) ])
  end

  def test_an_entry_starting_the_day_after_the_period_end_is_not_current
    assert_unreadable [ demo("period" => { "start" => "2026-01-01" }) ], "period.start 2026-01-01"
    assert_unreadable [ demo("period" => { "start" => "2026-01-01T00:00:00Z" }) ], "period.start 2026-01-01T00:00:00Z"
  end

  def test_an_entry_ending_on_the_period_end_is_current
    assert_equal :demo, status([ demo("period" => { "end" => "2025-12-31" }) ])
    assert_equal :demo, status([ demo("period" => { "start" => "2025-01-01", "end" => "2025-12-31" }) ])
    assert_equal :demo, status([ demo("use" => "official", "period" => { "end" => "2025-12-31T00:00:00Z" }) ])
  end

  def test_an_entry_ending_the_day_before_the_period_end_is_not_current
    assert_unreadable [ demo("period" => { "end" => "2025-12-30" }) ], "period.end 2025-12-30"
    assert_unreadable [ demo("use" => "official", "period" => { "start" => "2025-01-01", "end" => "2025-12-30" }) ],
      "official, period.end 2025-12-30"
  end

  def test_an_entry_ending_after_the_period_end_is_current
    assert_equal :demo, status([ demo("period" => { "end" => "2026-01-01" }) ])
    assert_equal :demo, status([ demo("use" => "usual", "period" => { "start" => "2020-01-01", "end" => "2026-06-30" }) ])
  end

  def test_unreadable_when_the_only_demo_name_is_not_current
    ended = demo("period" => { "end" => "2025-01-01" })
    names = [ ended, ordinary(ORDINARY, "use" => "usual") ]
    assert_unreadable names, "ended unlabelled DEMO, usual ordinary"
    assert_unreadable names.reverse, "usual ordinary, ended unlabelled DEMO"
    future = demo("use" => "official", "period" => { "start" => "2026-01-01" })
    assert_unreadable [ future, ordinary(ORDINARY, "use" => "usual") ], "official DEMO not yet started, usual ordinary"
  end

  def test_an_ordinary_entry_that_is_not_current_is_not_a_candidate
    names = [ demo("use" => "usual"), ordinary(ORDINARY, "period" => { "end" => "2020-12-31" }) ]
    assert_equal :demo, status(names), "usual DEMO, unlabelled ordinary ended 2020-12-31"
    assert_equal :demo, status(names.reverse), "unlabelled ordinary ended 2020-12-31, usual DEMO"
    assert_equal :unreadable, status(names, as_of: Date.new(2020, 12, 31)), "both entries current on 2020-12-31"
  end

  def test_the_answer_follows_as_of_only_through_the_dates
    started = [ demo("period" => { "start" => "2025-06-01" }) ]
    assert_equal :unreadable, status(started, as_of: Date.new(2025, 5, 31))
    assert_equal :demo, status(started, as_of: Date.new(2025, 6, 1))
    assert_equal :demo, status(started, as_of: AS_OF)

    ended = [ demo("period" => { "start" => "2025-06-01", "end" => "2025-06-30" }) ]
    assert_equal :demo, status(ended, as_of: Date.new(2025, 6, 30))
    assert_equal :unreadable, status(ended, as_of: Date.new(2025, 7, 1))
    assert_equal :unreadable, status(ended, as_of: AS_OF)

    undated = [ demo ]
    assert_equal :demo, status(undated, as_of: Date.new(1990, 1, 1))
    assert_equal :demo, status(undated, as_of: Date.new(2999, 1, 1))
  end

  def test_demo_status_does_not_consult_date_today
    cases = {
      [ demo("period" => { "start" => "2025-06-01" }) ] => :demo,
      [ demo("period" => { "start" => "2026-01-01" }) ] => :unreadable,
      [ demo("period" => { "end" => "2026-06-30" }) ] => :demo,
      [ demo("period" => { "end" => "2025-06-30" }) ] => :unreadable
    }
    [ Date.new(2099, 1, 1), Date.new(1999, 1, 1) ].each do |today|
      Date.stub(:today, today) do
        cases.each do |names, expected|
          assert_equal expected, status(names), "Date.today #{today}, period #{names.first['period'].inspect}"
        end
      end
    end
    Date.stub(:today, -> { raise "demo_status consulted Date.today" }) do
      cases.each do |names, expected|
        assert_equal expected, status(names), "Date.today raising, period #{names.first['period'].inspect}"
      end
    end
  end

  def test_report_drops_a_patient_whose_demo_name_is_current_at_the_period_end
    [ { "start" => "2025-06-01" }, { "end" => "2025-12-31" }, { "start" => "2025-12-31", "end" => "2026-06-30" } ]
      .each do |period|
        report = report_for("P-SPEC-1", [ demo("period" => period) ])

        Rook::Crs::NationalGpraReport::MEASURES.each_key do |label|
          assert_equal false, report.in_denominator?("P-SPEC-1", label),
            "DEMO name with period #{period.inspect} is in the #{label} denominator"
        end
        assert_equal [ 0 ], report.results.map(&:denominator).uniq, "period #{period.inspect}"
        assert_equal true, report.complete?, "period #{period.inspect}"
        assert_equal 0, report.demo_status_unreadable_count, "period #{period.inspect}"
      end
  end

  def test_report_keeps_and_counts_a_patient_whose_demo_name_is_not_current_at_the_period_end
    [ { "start" => "2026-01-01" }, { "end" => "2025-12-30" } ].each do |period|
      report = report_for("P-SPEC-2", [ demo("period" => period) ])

      QUALIFYING_LABELS.each do |label|
        assert_equal true, report.in_denominator?("P-SPEC-2", label),
          "DEMO name with period #{period.inspect} was dropped from the #{label} denominator"
      end
      assert_equal false, report.complete?, "period #{period.inspect}"
      assert_equal 1, report.demo_status_unreadable_count, "period #{period.inspect}"
    end
  end

  def test_report_reads_names_at_its_own_period_end_whatever_today_is
    Date.stub(:today, Date.new(2099, 1, 1)) do
      dropped = report_for("P-SPEC-1", [ demo("period" => { "start" => "2025-06-01" }) ])
      kept = report_for("P-SPEC-2", [ demo("period" => { "start" => "2026-01-01" }) ])

      assert_equal false, dropped.in_denominator?("P-SPEC-1", "Poor Glycemic Control")
      assert_equal true, dropped.complete?
      assert_equal true, kept.in_denominator?("P-SPEC-2", "Poor Glycemic Control")
      assert_equal 1, kept.demo_status_unreadable_count
    end
  end

  # -- 5. prefix and suffix are ignored ---------------------------------------------

  def test_demo_whatever_the_prefix_or_suffix
    parts = { "family" => "DEMO", "given" => [ "PATIENT" ] }
    [
      { "prefix" => [ "DR" ] }, { "suffix" => [ "JR" ] }, { "prefix" => [ "DR" ], "suffix" => [ "JR" ] },
      { "prefix" => 7 }, { "suffix" => 7 }, { "prefix" => "DR" }, { "suffix" => { "0" => "JR" } },
      { "prefix" => [ 7, nil ] }, { "suffix" => [ "\xFF" ] }
    ].each do |extra|
      assert_equal :demo, status([ parts.merge(extra) ]), "family and given DEMO PATIENT with #{extra.inspect}"
      assert_equal :demo, status([ demo(extra) ]), "text DEMO,PATIENT with #{extra.inspect}"
    end
  end

  def test_a_prefix_or_suffix_never_makes_a_name_demo
    [
      { "family" => "TESTFAMILY", "given" => [ "PATIENT" ], "prefix" => [ "DEMO" ] },
      { "family" => "PATIENT", "suffix" => [ "DEMO" ] },
      { "family" => "TESTFAMILY", "given" => [ "ALPHA" ], "prefix" => [ "DEMO,PATIENT" ] },
      { "text" => ORDINARY, "prefix" => [ "DEMO" ], "suffix" => [ "PATIENT" ] }
    ].each do |entry|
      assert_equal :not_demo, status([ entry ]), "name entry #{entry.inspect}"
    end
  end

  private

  def demo(extra = {})
    { "text" => DEMO }.merge(extra)
  end

  def ordinary(text = ORDINARY, extra = {})
    { "text" => text }.merge(extra)
  end

  def record(names, flag: false)
    patient = { "resourceType" => "Patient", "id" => "P-SPEC-9", "birthDate" => "1970-01-15",
                "name" => names, "extension" => [ F.demo_extension(flag) ] }
    Rook::Crs::Population.new([ patient ]).record("P-SPEC-9")
  end

  def status(names, flag: false, as_of: AS_OF)
    record(names, flag: flag).demo_status(as_of)
  end

  # Unreadable from the names: :unreadable beside a false flag, and the true
  # flag still wins.
  def assert_unreadable(names, label)
    assert_equal :unreadable, status(names), "#{label}: flag false"
    assert_equal :demo, status(names, flag: true), "#{label}: flag true must still win"
  end

  def report_for(id, names)
    resources = F.qualifying_patient(id, demo: false).map do |resource|
      resource["resourceType"] == "Patient" ? resource.merge("name" => names) : resource
    end
    Rook::Crs::NationalGpraReport.new(resources: resources, period: Date.new(2025, 1, 1)..Date.new(2025, 12, 31))
  end
end
