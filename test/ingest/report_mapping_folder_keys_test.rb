# frozen_string_literal: true

require "test_helper"
require "date"
require "tempfile"
require "yaml"
require_relative "../support/folder_source_fixtures"

# rook#288: a report mapping may declare how a folder source loads it
# (+load_mode+, +file_pattern+) and how many preamble rows its files carry
# (+preamble_rows+). Synthetic mappings only.
class Rook::Ingest::ReportMappingFolderKeysTest < Minitest::Test
  F = FolderSourceFixtures
  Mapping = Rook::Ingest::ReportMapping
  Invalid = Rook::Ingest::InvalidMappingError

  def build(**options)
    Mapping.new(F.mapping_hash("appointments", **options))
  end

  def assert_rejected(**options)
    assert_invalid("#{options.inspect} should be rejected") { build(**options) }
  end

  # Rejected by the folder-key rules, not because the key is unknown.
  def assert_invalid(message, &block)
    error = assert_raises(Invalid, message, &block)
    refute_includes error.message, "unknown mapping key", message
    error
  end

  # --- top-level keys ---------------------------------------------------

  def test_top_level_keys_include_the_folder_keys
    %w[load_mode file_pattern preamble_rows].each do |key|
      assert_includes Mapping::TOP_LEVEL_KEYS, key
    end
  end

  def test_a_mapping_without_folder_keys_has_nil_readers_and_no_preamble
    mapping = build(load_mode: :absent, file_pattern: :absent)

    assert_nil mapping.load_mode
    assert_nil mapping.file_pattern
    assert_equal 0, mapping.preamble_rows
    assert_nil mapping.period_for("appointments_2027-01-04.csv")
  end

  # --- load_mode --------------------------------------------------------

  def test_append_and_replace_are_accepted_and_frozen
    %w[append replace].each do |mode|
      mapping = build(load_mode: mode)
      assert_equal mode, mapping.load_mode
      assert_predicate mapping.load_mode, :frozen?
    end
  end

  def test_load_mode_reader_does_not_alias_the_callers_string
    mode = +"append"
    mapping = build(load_mode: mode)
    mode.replace("replace")

    assert_equal "append", mapping.load_mode
    refute_predicate mode, :frozen?
  end

  def test_reference_load_mode_is_not_supported
    error = assert_rejected(load_mode: "reference")
    assert_includes error.message, "not supported"
  end

  def test_other_load_modes_are_rejected
    [ "Append", "REPLACE", "incremental", "snapshot", "", " append", "append ", 1, true, nil, [ "append" ],
      { "mode" => "append" } ].each do |mode|
      assert_invalid("load_mode #{mode.inspect} should be rejected") { build(load_mode: mode) }
    end
  end

  def test_load_mode_without_file_pattern_is_rejected
    assert_rejected(load_mode: "append", file_pattern: :absent)
  end

  def test_file_pattern_without_load_mode_is_rejected
    assert_rejected(load_mode: :absent, file_pattern: "appointments_{period}.csv")
  end

  # --- file_pattern -----------------------------------------------------

  def test_valid_file_patterns_are_accepted_and_frozen
    [
      "appointments_{period}.csv",
      "{period}.csv",
      "Weekly Appointments {period}.XLSX",
      "appts-{period}-SITE-01.xlsx",
      "appts_{period}.Csv",
      "a+b (copy)_{period}.csv"
    ].each do |pattern|
      mapping = build(file_pattern: pattern)
      assert_equal pattern, mapping.file_pattern
      assert_predicate mapping.file_pattern, :frozen?
    end
  end

  def test_file_pattern_must_be_a_non_empty_string
    [ "", nil, 5, true, [ "appointments_{period}.csv" ], { "x" => "y" } ].each do |pattern|
      assert_invalid("file_pattern #{pattern.inspect} should be rejected") { build(file_pattern: pattern) }
    end
  end

  def test_file_pattern_rejections
    [
      "reports/appointments_{period}.csv",
      "/appointments_{period}.csv",
      "reports\\appointments_{period}.csv",
      "appointments..{period}.csv",
      "..appointments_{period}.csv",
      "appointments_{period}..csv",
      "appointments_*_{period}.csv",
      "appointments_?{period}.csv",
      "appointments_[1]_{period}.csv",
      "appointments_]{period}.csv",
      "appointments_{site}_{period}.csv",
      "appointments_{{period}.csv",
      "appointments_{period}}.csv",
      "appointments_}{period}.csv",
      "appointments_{period}_{period}.csv",
      "appointments.csv",
      "appointments_{PERIOD}.csv",
      "appointments_{ period }.csv",
      "appointments_period.csv",
      "appointments_\u200B{period}.csv",
      "appointments_\u0000{period}.csv",
      "appointments_\t{period}.csv",
      " appointments_{period}.csv",
      "appointments_{period}.csv ",
      "appointments_{period}.csv\n",
      ".appointments_{period}.csv",
      ".{period}.csv",
      "appointments_{period}.txt",
      "appointments_{period}",
      "appointments_{period}.csv.bak",
      "appointments_{period}.xlsm",
      "appointments_{period}.xls",
      "appointments_{period}.ndjson"
    ].each do |pattern|
      assert_invalid("file_pattern #{pattern.inspect} should be rejected") { build(file_pattern: pattern) }
    end
  end

  # --- preamble_rows ----------------------------------------------------

  def test_preamble_rows_accepts_integers_from_zero_to_one_hundred
    [ 0, 1, 2, 57, 100 ].each do |count|
      assert_equal count, build(preamble_rows: count).preamble_rows
    end
  end

  def test_preamble_rows_defaults_to_zero
    assert_equal 0, build.preamble_rows
  end

  def test_preamble_rows_stands_alone_without_folder_keys
    mapping = build(load_mode: :absent, file_pattern: :absent, preamble_rows: 2)

    assert_equal 2, mapping.preamble_rows
    assert_nil mapping.load_mode
  end

  def test_preamble_rows_rejections
    [ -1, 101, 1_000, 1.0, 0.5, "1", "0", true, false, nil, [ 1 ], { "rows" => 1 } ].each do |count|
      assert_invalid("preamble_rows #{count.inspect} should be rejected") { build(preamble_rows: count) }
    end
  end

  # --- period_for -------------------------------------------------------

  def test_period_for_returns_the_iso_date_in_the_pattern
    mapping = build(file_pattern: "appointments_{period}.csv")

    assert_equal Date.new(2027, 1, 4), mapping.period_for("appointments_2027-01-04.csv")
    assert_equal Date.new(2028, 2, 29), mapping.period_for("appointments_2028-02-29.csv")
    assert_equal Date.new(2027, 12, 27), mapping.period_for("appointments_2027-12-27.csv")
    assert_instance_of Date, mapping.period_for("appointments_2027-01-04.csv")
  end

  def test_period_for_is_nil_for_anything_but_the_exact_pattern_with_a_valid_date
    mapping = build(file_pattern: "appointments_{period}.csv")
    [
      "appointments_2027-02-30.csv",
      "appointments_2027-02-29.csv",
      "appointments_2027-13-01.csv",
      "appointments_2027-00-10.csv",
      "appointments_2027-01-00.csv",
      "appointments_2027-1-04.csv",
      "appointments_2027-01-4.csv",
      "appointments_27-01-04.csv",
      "appointments_20270104.csv",
      "appointments_2027/01/04.csv",
      "appointments_2027-01-04T00:00.csv",
      "appointments_ 2027-01-04.csv",
      "appointments_.csv",
      "appointments_{period}.csv",
      "appointments_２０２７-01-04.csv",
      "Appointments_2027-01-04.csv",
      "appointments_2027-01-04.CSV",
      "xappointments_2027-01-04.csv",
      "appointments_2027-01-04.csv.bak",
      "appointments_2027-01-04.csv\n",
      "appointments_2027-01-04.xlsx",
      "reports/appointments_2027-01-04.csv",
      "patients_2027-01-04.csv",
      ""
    ].each do |basename|
      assert_nil mapping.period_for(basename), "#{basename.inspect} should not match"
    end
  end

  def test_period_for_treats_pattern_characters_literally
    mapping = build(file_pattern: "a+b.(x)_{period}.csv")

    assert_equal Date.new(2027, 1, 4), mapping.period_for("a+b.(x)_2027-01-04.csv")
    assert_nil mapping.period_for("aab.(x)_2027-01-04.csv")
    assert_nil mapping.period_for("a+bX(x)_2027-01-04.csv")
    assert_nil mapping.period_for("a+b.(x)_2027-01-04Xcsv")
  end

  def test_period_for_matches_an_xlsx_pattern_case_sensitively
    mapping = build(file_pattern: "Weekly {period}.XLSX")

    assert_equal Date.new(2027, 1, 11), mapping.period_for("Weekly 2027-01-11.XLSX")
    assert_nil mapping.period_for("Weekly 2027-01-11.xlsx")
    assert_nil mapping.period_for("weekly 2027-01-11.XLSX")
  end

  def test_period_for_is_nil_for_a_basename_in_an_incompatible_encoding
    mapping = build(file_pattern: "données_{period}.csv")
    basename = (+"donn\xE9es_2027-01-04.csv").force_encoding(Encoding::ISO_8859_1)

    assert_nil mapping.period_for(basename)
  end

  # --- line and paragraph separators ------------------------------------

  def test_line_and_paragraph_separators_are_rejected_in_name_and_file_pattern
    [ "\u2028", "\u2029" ].each do |separator|
      assert_invalid("name with #{separator.inspect} should be rejected") do
        Mapping.new(F.mapping_hash("appoint#{separator}ments", file_pattern: "appointments_{period}.csv"))
      end
      assert_invalid("file_pattern with #{separator.inspect} should be rejected") do
        build(file_pattern: "appointments_#{separator}{period}.csv")
      end
    end
  end

  # --- load -------------------------------------------------------------

  def test_load_reads_the_folder_keys_from_yaml
    yaml = YAML.dump(F.mapping_hash("appointments", load_mode: "replace", preamble_rows: 3))
    with_mapping_file(yaml) do |path|
      mapping = Mapping.load(path)

      assert_equal "replace", mapping.load_mode
      assert_equal "appointments_{period}.csv", mapping.file_pattern
      assert_equal 3, mapping.preamble_rows
    end
  end

  def test_load_rejects_reference_mode_naming_the_file
    yaml = YAML.dump(F.mapping_hash("appointments", load_mode: "reference"))
    with_mapping_file(yaml) do |path|
      error = assert_raises(Invalid) { Mapping.load(path) }

      assert_includes error.message, File.basename(path)
      assert_includes error.message, "not supported"
    end
  end

  private

  def with_mapping_file(text)
    file = Tempfile.new([ "folder_mapping", ".yml" ])
    file.write(text)
    file.close
    yield file.path
  ensure
    file&.unlink
  end
end
