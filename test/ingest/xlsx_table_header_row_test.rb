# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "rook/ingest/xlsx_table"
require_relative "../support/xlsx_builder"

# The data-row cap counts rows below +header_row+ and its message names the
# data-row cap, not the cap plus preamble rows (rook#288). Synthetic text only.
class Rook::Ingest::XlsxTableHeaderRowTest < Minitest::Test
  X = XlsxBuilder
  Table = Rook::Ingest::XlsxTable

  def read(rows, **options)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "report.xlsx")
      File.binwrite(path, X.workbook(sheets: [ X.sheet("Report", rows) ]))
      Table.read(path, max_bytes: 1024 * 1024, max_rows: 2, columns: 1, **options)
    end
  end

  def test_rows_above_the_header_do_not_count_toward_the_cap
    table = read([ [ "Weekly report" ], [ "Run date" ], [ "patient_id" ], [ "pt-0001" ], [ "pt-0002" ] ], header_row: 3)
    assert_equal 5, table.rows.size
  end

  def test_the_cap_message_names_the_data_row_cap
    rows = [ [ "Weekly report" ], [ "Run date" ], [ "patient_id" ], [ "pt-0001" ], [ "pt-0002" ], [ "pt-0003" ] ]
    error = assert_raises(Table::Rejection) { read(rows, header_row: 3) }
    assert_equal "the sheet has more than 2 data rows", error.message
  end

  def test_the_header_row_defaults_to_the_first
    error = assert_raises(Table::Rejection) { read([ [ "patient_id" ], [ "pt-0001" ], [ "pt-0002" ], [ "pt-0003" ] ]) }
    assert_equal "the sheet has more than 2 data rows", error.message
  end
end
