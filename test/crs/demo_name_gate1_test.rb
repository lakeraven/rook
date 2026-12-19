# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# CRS 26.0 §1.2.1, issue #246, round 2. The owner's rule: "Any doubt reads
# unreadable, which keeps the patient counted and marks the run incomplete.
# DEMO is decided only from one clear name." The flag rule: exactly one
# rpms-demo-patient entry with valueBoolean true makes the patient DEMO
# whatever the names say; false gives :not_demo only when the name side is
# ordinary.
#
# "unreadable" below: demo_status(AS_OF) is :unreadable with a false flag and
# :demo with a true flag, and neither call raises. Each test checks every one
# of its cases and lists all that miss.
class DemoNameGate1Test < Minitest::Test
  F = DemoPatientFixture
  AS_OF = Date.new(2025, 12, 31)
  DEMO = F::DEMO_NAME
  ORDINARY = F::ORDINARY_NAME
  OTHER = "TESTFAMILY,BETA"
  ABSENT_REASON = { "extension" => [ { "url" => "http://hl7.org/fhir/StructureDefinition/data-absent-reason",
                                       "valueCode" => "unknown" } ] }.freeze
  WIDE = [ Encoding::UTF_16LE, Encoding::UTF_32BE ].freeze

  # -- 1. Encodings never raise and never decide ---------------------------------

  def test_unreadable_when_use_is_not_valid_utf8
    check_unreadable(
      "DEMO entry, use usual\\xFF" => [ demo("use" => invalid_utf8("usual")) ],
      "ordinary entry, use usual\\xFF" => [ ordinary(ORDINARY, "use" => invalid_utf8("usual")) ],
      "ordinary sibling of an official entry, use old\\xFF" =>
        [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => invalid_utf8("old")) ],
      "sibling of an official DEMO entry, use usual\\xFF" =>
        [ demo("use" => "official"), ordinary(OTHER, "use" => invalid_utf8("usual")) ]
    )
  end

  def test_unreadable_when_use_is_utf16
    check_unreadable(
      "DEMO entry, use usual in UTF-16LE" => [ demo("use" => "usual".encode(Encoding::UTF_16LE)) ],
      "DEMO entry, use official in UTF-16LE" => [ demo("use" => "official".encode(Encoding::UTF_16LE)) ],
      "ordinary entry, use usual in UTF-16LE" => [ ordinary(ORDINARY, "use" => "usual".encode(Encoding::UTF_16LE)) ],
      "ordinary sibling of an official entry, use old in UTF-16LE" =>
        [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "old".encode(Encoding::UTF_16LE)) ]
    )
  end

  def test_unreadable_when_a_period_date_is_in_a_wide_encoding
    cases = {}
    WIDE.product(%w[start end]).each do |encoding, key|
      wide = "2025-01-01".encode(encoding)
      cases["DEMO entry, period.#{key} in #{encoding}"] = [ demo("period" => { key => wide }) ]
      cases["ordinary sibling, period.#{key} in #{encoding}"] =
        [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "old", "period" => { key => wide.dup }) ]
    end
    check_unreadable(cases)
  end

  def test_unreadable_when_text_family_or_given_is_utf16
    check_unreadable(
      "DEMO text in UTF-16LE" => [ { "text" => utf16(DEMO) } ],
      "ordinary text in UTF-16LE" => [ { "text" => utf16(ORDINARY) } ],
      "DEMO family in UTF-16LE" => [ { "family" => utf16("DEMO"), "given" => [ "PATIENT" ] } ],
      "DEMO given in UTF-16LE" => [ { "family" => "DEMO", "given" => [ utf16("PATIENT") ] } ],
      "ordinary family in UTF-16LE" => [ { "family" => utf16("TESTFAMILY"), "given" => [ "ALPHA" ] } ],
      "ordinary given in UTF-16LE" => [ { "family" => "TESTFAMILY", "given" => [ utf16("ALPHA") ] } ],
      "ordinary sibling text in UTF-16LE beside an official DEMO entry" =>
        [ demo("use" => "official"), { "use" => "old", "text" => utf16(OTHER) } ]
    )
  end

  def test_unreadable_when_the_flag_entry_has_a_utf16_value_key
    [ false, true ].each do |value|
      flag = F.demo_extension(value).merge(utf16("valueString") => "x")
      assert_equal :unreadable, outcome([ ordinary ], extensions: [ flag ]),
        "ordinary name, flag valueBoolean #{value} beside a UTF-16LE valueString key"
    end
    flag = F.demo_extension(false).merge(utf16("valueString") => "x")
    assert_equal :demo, outcome([ demo ], extensions: [ flag ]), "DEMO name, flag with a UTF-16LE valueString key"
  end

  def test_report_does_not_raise_on_badly_encoded_names_beside_a_true_flag
    {
      "use usual\\xFF" => [ ordinary(ORDINARY, "use" => invalid_utf8("usual")) ],
      "use in UTF-16LE" => [ ordinary(ORDINARY, "use" => "usual".encode(Encoding::UTF_16LE)) ],
      "period.start in UTF-16LE" => [ ordinary(ORDINARY, "period" => { "start" => utf16("2025-01-01") }) ],
      "period.end in UTF-32BE" => [ ordinary(ORDINARY, "period" => { "end" => "2025-01-01".encode(Encoding::UTF_32BE) }) ],
      "text in UTF-16LE" => [ { "text" => utf16(ORDINARY) } ]
    }.each do |label, names|
      report = report_for("P-G1-1", names, extensions: [ F.demo_extension(true) ])

      assert_equal [ 0 ], report.results.map(&:denominator).uniq, "#{label}: the true flag drops the patient"
      assert_equal 0, report.demo_status_unreadable_count, label
      assert_equal true, report.complete?, label
    end
  end

  def test_report_keeps_and_counts_badly_encoded_names_beside_a_false_flag
    {
      "use usual\\xFF" => [ ordinary(ORDINARY, "use" => invalid_utf8("usual")) ],
      "use in UTF-16LE" => [ ordinary(ORDINARY, "use" => "usual".encode(Encoding::UTF_16LE)) ],
      "period.start in UTF-16LE" => [ ordinary(ORDINARY, "period" => { "start" => utf16("2025-01-01") }) ]
    }.each do |label, names|
      report = report_for("P-G1-2", names, extensions: [ F.demo_extension(false) ])

      assert_equal true, report.in_denominator?("P-G1-2", "Poor Glycemic Control"), label
      assert_equal 1, report.demo_status_unreadable_count, label
      assert_equal false, report.complete?, label
    end
  end

  def test_report_does_not_raise_on_a_flag_entry_with_a_utf16_value_key
    [ false, true ].each do |value|
      flag = F.demo_extension(value).merge(utf16("valueString") => "x")
      report = report_for("P-G1-3", [ ordinary ], extensions: [ flag ])

      assert_equal true, report.in_denominator?("P-G1-3", "Poor Glycemic Control"), "valueBoolean #{value}"
      assert_equal 1, report.demo_status_unreadable_count, "valueBoolean #{value}"
      assert_equal false, report.complete?, "valueBoolean #{value}"
    end
  end

  # -- 2. Period dateTime follows the FHIR dateTime pattern exactly ---------------

  MALFORMED_DATE_TIMES = [
    "2025-01-01T24:00:00Z", "2025-01-01T25:61:61Z", "2025-01-01T99:99:99Z", "2025-01-01T10:60:00Z",
    "2025-01-01T10:00:61Z", "2025-01-01T10:00:00+99:99", "2025-01-01T10:00:00+15:00",
    "2025-01-01T10:00:00+14:30", "2025-01-01T10:00:00+05:60", "0000-01-01", "2025-01-01T10:00:00",
    "2025-01-01T10:00Z"
  ].freeze
  VALID_DATE_TIMES = [
    "2025-01-01T23:59:60Z", "2025-01-01T00:00:00+14:00", "2025-01-01T00:00:00-12:00", "0001-01-01"
  ].freeze

  def test_unreadable_when_the_demo_entry_has_a_malformed_period_date_time
    cases = {}
    MALFORMED_DATE_TIMES.product(%w[start end]).each do |value, key|
      cases["DEMO entry, period.#{key} #{value}"] = [ demo("period" => { key => value }) ]
    end
    check_unreadable(cases)
  end

  def test_unreadable_when_an_ordinary_sibling_has_a_malformed_period_date_time
    cases = {}
    MALFORMED_DATE_TIMES.product(%w[start end]).each do |value, key|
      names = [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "old", "period" => { key => value }) ]
      cases["ordinary sibling, period.#{key} #{value}"] = names
      cases["ordinary sibling first, period.#{key} #{value}"] = names.reverse
    end
    check_unreadable(cases)
  end

  def test_valid_date_times_at_the_edges_of_the_pattern_are_read
    misses = []
    VALID_DATE_TIMES.each do |value|
      expect(misses, :demo, [ demo("period" => { "start" => value }) ], "DEMO entry, period.start #{value}")
      expect(misses, :unreadable, [ demo("period" => { "end" => value }) ], "DEMO entry ended at #{value}")
      %w[start end].each do |key|
        names = [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "old", "period" => { key => value }) ]
        expect(misses, :not_demo, names, "ordinary sibling, period.#{key} #{value}")
      end
    end
    assert_empty misses
  end

  def test_a_valid_end_date_time_is_current_on_its_own_day
    VALID_DATE_TIMES.first(3).each do |value|
      names = [ demo("period" => { "end" => value }) ]
      assert_equal :demo, outcome(names, as_of: Date.new(2025, 1, 1)), "period.end #{value} on 2025-01-01"
      assert_equal :unreadable, outcome(names, as_of: Date.new(2025, 1, 2)), "period.end #{value} on 2025-01-02"
    end
  end

  # -- 3. A comma inside one family or given part never decides DEMO --------------

  def test_unreadable_when_a_family_or_given_part_holds_a_comma
    check_unreadable(
      "family DEMO,PATIENT" => [ { "family" => "DEMO,PATIENT" } ],
      "given [DEMO,PATIENT]" => [ { "given" => [ "DEMO,PATIENT" ] } ],
      "given [DEMO, | PATIENT]" => [ { "given" => [ "DEMO,", "PATIENT" ] } ],
      "family DEMO, and given PATIENT" => [ { "family" => "DEMO,", "given" => [ "PATIENT" ] } ],
      "family DEMO and given ,PATIENT" => [ { "family" => "DEMO", "given" => [ ",PATIENT" ] } ]
    )
  end

  def test_demo_when_the_comma_comes_from_text_or_from_joining_family_and_given
    misses = []
    expect(misses, :demo, [ { "family" => "DEMO", "given" => [ "PATIENT" ] } ], "family DEMO, given PATIENT")
    expect(misses, :demo, [ { "text" => "DEMO,PATIENT" } ], "text DEMO,PATIENT")
    expect(misses, :demo, [ { "text" => "DEMO,PATIENT", "family" => "DEMO", "given" => [ "PATIENT" ] } ],
      "text DEMO,PATIENT with family DEMO, given PATIENT")
    assert_empty misses
  end

  # -- 4. A non-current official entry never falls back ---------------------------

  def test_unreadable_when_the_official_entry_is_not_current_and_a_sibling_reads_demo
    ended = { "use" => "official", "period" => { "end" => "2020-01-01" } }
    ordinary_official = [ ordinary(ORDINARY, ended), demo("use" => "usual") ]
    demo_official = [ demo(ended), demo ]
    check_unreadable(
      "official ordinary ended 2020-01-01, usual current DEMO" => ordinary_official,
      "usual current DEMO, official ordinary ended 2020-01-01" => ordinary_official.reverse,
      "official DEMO ended 2020-01-01, unlabelled current DEMO" => demo_official,
      "unlabelled current DEMO, official DEMO ended 2020-01-01" => demo_official.reverse
    )
  end

  # -- 5. Primitive-extension keys --------------------------------------------------

  NAME_PRIMITIVE_KEYS = %w[_use _text _family _given _period].freeze

  def test_unreadable_when_a_demo_entry_carries_a_primitive_extension_key
    cases = {}
    NAME_PRIMITIVE_KEYS.each do |key|
      cases["DEMO text entry with #{key}"] = [ demo(key => ABSENT_REASON) ]
      cases["DEMO parts entry with #{key}"] = [ { "family" => "DEMO", "given" => [ "PATIENT" ], key => ABSENT_REASON } ]
      cases["official DEMO entry with #{key}"] = [ demo("use" => "official", key => ABSENT_REASON) ]
    end
    cases["DEMO entry with _given as an Array"] = [ demo("_given" => [ ABSENT_REASON ]) ]
    cases["DEMO entry with _use nil"] = [ demo("_use" => nil) ]
    check_unreadable(cases)
  end

  def test_unreadable_when_an_ordinary_entry_carries_a_primitive_extension_key
    cases = {}
    NAME_PRIMITIVE_KEYS.each do |key|
      cases["ordinary entry with #{key}"] = [ ordinary(ORDINARY, key => ABSENT_REASON) ]
      names = [ ordinary(ORDINARY, "use" => "official"), ordinary(OTHER, "use" => "old", key => ABSENT_REASON) ]
      cases["ordinary old sibling with #{key}"] = names
      cases["ordinary old sibling first with #{key}"] = names.reverse
    end
    check_unreadable(cases)
  end

  def test_unreadable_when_a_period_carries_a_primitive_extension_key
    cases = {}
    %w[_start _end].each do |key|
      cases["DEMO entry, period.#{key}"] = [ demo("period" => { key => ABSENT_REASON }) ]
      cases["ordinary entry, period.#{key}"] = [ ordinary(ORDINARY, "period" => { key => ABSENT_REASON }) ]
    end
    check_unreadable(cases)
  end

  def test_a_primitive_extension_key_on_the_flag_makes_the_flag_unreadable
    misses = []
    %w[_valueBoolean _valueString _valueCode].product([ false, true ]).each do |key, value|
      flag = F.demo_extension(value).merge(key => ABSENT_REASON)
      got = outcome([ ordinary ], extensions: [ flag ])
      misses << "ordinary name, valueBoolean #{value} beside #{key}: #{got.inspect}" unless got == :unreadable
      got = outcome([ demo ], extensions: [ flag ])
      misses << "DEMO name, valueBoolean #{value} beside #{key}: #{got.inspect}" unless got == :demo
    end
    assert_empty misses
  end

  def test_report_keeps_and_counts_a_patient_whose_flag_carries_a_primitive_extension_key
    [ false, true ].each do |value|
      flag = F.demo_extension(value).merge("_valueBoolean" => ABSENT_REASON)
      report = report_for("P-G1-4", [ ordinary ], extensions: [ flag ])

      assert_equal true, report.in_denominator?("P-G1-4", "Poor Glycemic Control"), "valueBoolean #{value}"
      assert_equal 1, report.demo_status_unreadable_count, "valueBoolean #{value}"
      assert_equal false, report.complete?, "valueBoolean #{value}"
    end
  end

  # -- 6. given containing null ------------------------------------------------------

  def test_unreadable_when_given_contains_null
    check_unreadable(
      "family DEMO, given [null]" => [ { "family" => "DEMO", "given" => [ nil ] } ],
      "family DEMO, given [PATIENT, null]" => [ { "family" => "DEMO", "given" => [ "PATIENT", nil ] } ],
      "family DEMO, given [null, PATIENT]" => [ { "family" => "DEMO", "given" => [ nil, "PATIENT" ] } ],
      "ordinary family, given [ALPHA, null]" => [ { "family" => "TESTFAMILY", "given" => [ "ALPHA", nil ] } ]
    )
  end

  private

  def demo(extra = {})
    { "text" => DEMO }.merge(extra)
  end

  def ordinary(text = ORDINARY, extra = {})
    { "text" => text }.merge(extra)
  end

  def utf16(string)
    string.encode(Encoding::UTF_16LE)
  end

  def invalid_utf8(prefix)
    "#{prefix}\xFF".dup.force_encoding(Encoding::UTF_8)
  end

  # demo_status(as_of) for a patient with these names; a raise comes back as a
  # String naming the error, so it can never equal an expected status.
  def outcome(names, flag: false, extensions: nil, as_of: AS_OF)
    patient = { "resourceType" => "Patient", "id" => "P-G1-9", "birthDate" => "1970-01-15",
                "name" => names, "extension" => extensions || [ F.demo_extension(flag) ] }
    Rook::Crs::PatientRecord.new(patient).demo_status(as_of)
  rescue StandardError => error
    "raised #{error.class}"
  end

  def expect(misses, expected, names, label, flag: false)
    got = outcome(names, flag: flag)
    misses << "#{label} (flag #{flag}): expected #{expected.inspect}, got #{got.inspect}" unless got == expected
  end

  # Every case is unreadable from the names: :unreadable beside a false flag,
  # and the true flag still wins. Lists every case that misses.
  def check_unreadable(cases)
    misses = []
    cases.each do |label, names|
      expect(misses, :unreadable, names, label, flag: false)
      expect(misses, :demo, names, label, flag: true)
    end
    assert_empty misses
  end

  def report_for(id, names, extensions:)
    resources = F.qualifying_patient(id, demo_extensions: extensions).map do |resource|
      resource["resourceType"] == "Patient" ? resource.merge("name" => names) : resource
    end
    Rook::Crs::NationalGpraReport.new(resources: resources, period: Date.new(2025, 1, 1)..Date.new(2025, 12, 31))
  end
end
