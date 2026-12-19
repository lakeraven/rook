# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require_relative "../support/folder_source_fixtures"
require_relative "../support/xlsx_builder"

# rook#288: a mapping's +preamble_rows+ skips that many raw rows (banner,
# title, run date) before the header row, for CSV and xlsx. Data-row
# numbering is unchanged. Synthetic rows only.
class Rook::Ingest::TabularFeedPreambleTest < Minitest::Test
  F = FolderSourceFixtures
  X = XlsxBuilder
  Feed = Rook::Ingest::TabularFeed
  Rejected = Rook::Ingest::ExtractRejectedError
  Unreadable = Rook::Ingest::ExtractUnreadableError
  Failure = Rook::Ingest::ExtractFailure

  BANNER = [ [ "Weekly encounter report", "SITE-01" ] ].freeze

  def mapping(preamble_rows)
    F.mapping("encounters", load_mode: :absent, file_pattern: :absent, preamble_rows: preamble_rows)
  end

  def rows
    [ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "2027-01-05", dx_code: "I10") ]
  end

  # --- CSV --------------------------------------------------------------

  def test_csv_banner_row_is_skipped_and_the_header_is_row_two
    resources = load_csv(F.csv_text(rows, banner: BANNER), mapping(1))

    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-05" ] ],
      F.encounter_visits(resources)
    conditions = resources.select { |resource| resource["resourceType"] == "Condition" }
    assert_equal %w[E11.9 I10], conditions.map { |cond| cond.dig("code", "coding", 0, "code") }.sort
    assert_equal [ 1, 2 ], F.encounters(resources).map { |enc| Feed.lineage(enc)[:row] }.sort
    assert_equal [ "encounters.csv" ], F.extracts(resources)
  end

  def test_csv_several_preamble_rows_of_any_width_are_skipped_unvalidated
    banner = [
      [ "Weekly encounter report" ],
      [ "Run date", "2027-01-11", "by", "a scheduled job", "x", "y", "z" ],
      [ "pt-9999", "not-a-date", "SITE\u200B-02" ]
    ]
    resources = load_csv(F.csv_text(rows, banner: banner), mapping(3))

    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-05" ] ],
      F.encounter_visits(resources)
    assert_equal [ 1, 2 ], F.encounters(resources).map { |enc| Feed.lineage(enc)[:row] }.sort
  end

  def test_csv_data_row_numbers_in_errors_ignore_the_preamble
    bad = [ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "13/45/2027") ]
    error = assert_raises(Rejected) { load_csv(F.csv_text(bad, banner: BANNER * 2), mapping(2)) }

    assert_equal "visit_date", error.column
    assert_equal 2, error.row
    assert_match(/\brow 2\b/, error.message)
    assert_includes error.message, "encounters.csv"
  end

  def test_csv_without_the_declared_banner_takes_the_first_data_row_as_header
    error = assert_raises(Rejected) { load_csv(F.csv_text(rows), mapping(1)) }

    assert_includes F::HEADER, error.column
    assert_includes error.message, "is missing"
    refute_includes error.message, "pt-0001"
  end

  def test_csv_with_only_preamble_rows_is_not_an_empty_population
    text = "Weekly encounter report,SITE-01\nRun date,2027-01-11\n"
    error = assert_raises(Failure) { load_csv(text, mapping(2)) }

    assert(error.is_a?(Rejected) || error.is_a?(Unreadable), "got #{error.class}")
    assert_includes error.message, "encounters.csv"
  end

  def test_csv_with_fewer_rows_than_the_preamble_is_not_an_empty_population
    text = "Weekly encounter report,SITE-01\n"
    assert_raises(Failure) { load_csv(text, mapping(3)) }
  end

  def test_csv_preamble_zero_behaves_exactly_as_no_key
    text = F.csv_text(rows)
    with_zero = load_csv(text, mapping(0))
    without = load_csv(text, F.mapping("encounters", load_mode: :absent, file_pattern: :absent))

    assert_equal without, with_zero
    assert_equal 2, F.encounters(with_zero).size
  end

  def test_csv_preamble_zero_reads_a_banner_as_the_header
    assert_raises(Rejected) { load_csv(F.csv_text(rows, banner: BANNER), mapping(0)) }
  end

  def test_csv_preamble_does_not_make_a_truncated_file_readable
    text = F.csv_text(rows, banner: BANNER).chomp
    error = assert_raises(Unreadable) { load_csv(text, mapping(1)) }

    assert_includes error.message, "does not end with a line break"
  end

  def test_csv_preamble_does_not_make_an_empty_file_readable
    error = assert_raises(Unreadable) { load_csv("", mapping(1)) }
    assert_includes error.message, "could not read encounters.csv"
  end

  def test_csv_preamble_does_not_make_invalid_utf8_readable
    text = F.csv_text(rows, banner: [ [ "Report \xFF" ] ]).b
    assert_raises(Unreadable) { load_csv(text, mapping(1)) }
  end

  # --- xlsx -------------------------------------------------------------

  def test_xlsx_banner_row_is_skipped_and_the_header_is_row_two
    sheet_rows = [ [ "Weekly encounter report" ], F::HEADER, *rows ]
    resources = load_xlsx(sheet_rows, mapping(1))

    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-05" ] ],
      F.encounter_visits(resources)
    assert_equal [ 1, 2 ], F.encounters(resources).map { |enc| Feed.lineage(enc)[:row] }.sort
    assert_equal [ "encounters.xlsx" ], F.extracts(resources)
  end

  def test_xlsx_preamble_cells_of_any_type_are_skipped_unvalidated
    banner = [
      [ "Weekly encounter report", X.number(2027), X.boolean(true) ],
      [ "Run date", X.date(46_391), nil, "SITE-01" ]
    ]
    resources = load_xlsx([ *banner, F::HEADER, *rows ], mapping(2))

    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-05" ] ],
      F.encounter_visits(resources)
  end

  def test_xlsx_data_row_numbers_in_errors_ignore_the_preamble
    bad = [ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "13/45/2027") ]
    error = assert_raises(Rejected) { load_xlsx([ [ "Banner" ], F::HEADER, *bad ], mapping(1)) }

    assert_equal "visit_date", error.column
    assert_equal 2, error.row
    assert_includes error.message, "encounters.xlsx"
  end

  def test_xlsx_with_only_preamble_rows_is_not_an_empty_population
    error = assert_raises(Failure) { load_xlsx([ [ "Banner" ] ], mapping(1)) }
    assert_includes error.message, "encounters.xlsx"
  end

  def test_xlsx_preamble_zero_behaves_exactly_as_no_key
    sheet_rows = [ F::HEADER, *rows ]
    with_zero = load_xlsx(sheet_rows, mapping(0))
    without = load_xlsx(sheet_rows, F.mapping("encounters", load_mode: :absent, file_pattern: :absent))

    assert_equal without, with_zero
    assert_equal 2, F.encounters(with_zero).size
  end

  def test_xlsx_preamble_does_not_make_an_unreadable_workbook_readable
    Dir.mktmpdir do |dir|
      path = F.write_file(dir, "encounters.xlsx", "not a zip\n")
      error = assert_raises(Unreadable) { Feed.new(path: path, mapping: mapping(1), source: F::SOURCE).each_resource.to_a }
      assert_includes error.message, "could not read encounters.xlsx"
    end
  end

  private

  def load_csv(text, mapping)
    Dir.mktmpdir do |dir|
      path = F.write_file(dir, "encounters.csv", text)
      Feed.new(path: path, mapping: mapping, source: F::SOURCE).each_resource.to_a
    end
  end

  def load_xlsx(sheet_rows, mapping)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.xlsx")
      X.write(path, sheets: [ X.sheet("Report", sheet_rows) ])
      Feed.new(path: path, mapping: mapping, source: F::SOURCE).each_resource.to_a
    end
  end
end
