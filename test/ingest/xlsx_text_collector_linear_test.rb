# frozen_string_literal: true

require "test_helper"
require "timeout"
require "tmpdir"
require "rook/ingest/xlsx_table"
require_relative "../support/xlsx_builder"

# A string split into many short non-ASCII rich-text runs must be rejected
# against the cell limit without rescanning the accumulated text per run
# (#194). Synthetic text only.
class Rook::Ingest::XlsxTextCollectorLinearTest < Minitest::Test
  X = XlsxBuilder
  Table = Rook::Ingest::XlsxTable
  Node = Struct.new(:local_name, :value)

  def test_many_short_non_ascii_runs_over_a_small_limit_are_rejected
    runs = Array.new(40) { "<r><t>\u00E9</t></r>" }.join
    shared = X.shared_strings_xml([]).sub("</sst>", "<si>#{runs}</si></sst>")
    xml = X.sheet_xml([ [ "short" ] ], [])
    bytes = X.workbook(sheets: [ X.sheet("Report", [], xml: xml) ], replace: { "xl/sharedStrings.xml" => shared })
    Dir.mktmpdir do |dir|
      path = File.join(dir, "runs.xlsx")
      File.binwrite(path, bytes)
      error = assert_raises(Table::Rejection) do
        Table.read(path, max_bytes: 1024 * 1024, max_rows: 10, columns: 2, max_cell_chars: 5)
      end
      assert_match(/\b5\b/, error.message)
      refute_includes error.message, "\u00E9"
    end
  end

  def test_the_collector_does_not_rescan_accumulated_text_per_run
    limit = 32_767
    collector = Table::TextCollector.new(limit)
    collector.feed(:start, Node.new("t"))
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Timeout.timeout(10) do
      assert_raises(Table::Rejection) do
        (limit * 7).succ.times { collector.feed(:text, Node.new(nil, "\u00E9")) }
      end
    end
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end
end
