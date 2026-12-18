# frozen_string_literal: true

require "test_helper"
require "timeout"
require "tmpdir"
require "rook/ingest/xlsx_table"
require_relative "../support/xlsx_builder"

# An inline string split into many rich-text runs, each with its own closing
# elements, must load with work that does not grow per closing element: the
# reader must not build a new class for every element that closes inside
# <is> (#194). An honest workbook within every cap, synthetic text only.
class Rook::Ingest::XlsxInlineClosingElementsTest < Minitest::Test
  X = XlsxBuilder
  Table = Rook::Ingest::XlsxTable
  RUN = "<r><rPr/><t>a</t></r>"
  SMALL = 200
  LARGE = 2_000
  CLASS_BOUND = 5

  def test_many_inline_runs_load_and_spell_the_cell_text
    Dir.mktmpdir do |dir|
      table = Timeout.timeout(30) { read(write_workbook(dir, LARGE)) }
      assert_equal "a" * LARGE, table.rows.first.first.text
    end
  end

  def test_classes_built_while_reading_do_not_grow_with_closing_elements
    Dir.mktmpdir do |dir|
      small = write_workbook(dir, SMALL)
      large = write_workbook(dir, LARGE)
      small_growth = class_growth { read(small) }
      large_growth = class_growth { read(large) }
      assert_operator small_growth, :<=, CLASS_BOUND, "classes built for #{SMALL} runs"
      assert_operator large_growth, :<=, CLASS_BOUND, "classes built for #{LARGE} runs"
      assert_equal small_growth, large_growth, "class growth scales with closing elements"
    end
  end

  private

  def write_workbook(dir, runs)
    cell = %(<c r="A1" t="inlineStr"><is>#{RUN * runs}</is></c>)
    xml = X.worksheet_xml(%(<row r="1">#{cell}</row>))
    path = File.join(dir, "runs-#{runs}.xlsx")
    File.binwrite(path, X.workbook(sheets: [ X.sheet("Report", [], xml: xml) ]))
    path
  end

  def read(path)
    Table.read(path, max_bytes: 1024 * 1024, max_rows: 10, columns: 1)
  end

  def class_growth
    GC.start
    GC.disable
    before = ObjectSpace.count_objects[:T_CLASS]
    yield
    ObjectSpace.count_objects[:T_CLASS] - before
  ensure
    GC.enable
  end
end
