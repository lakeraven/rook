# frozen_string_literal: true

require "test_helper"
require "date"
require "open3"
require "rbconfig"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "timeout"
require "tmpdir"
require_relative "../support/xlsx_builder"

# Hardening rules for .xlsx report extracts (#194, round 5). One long shared
# string referenced from every row must not cost rows x length: no cell may
# carry more than Excel's own 32 767 characters, and the total cell text the
# sheet carries (a shared string counted once per referencing cell) is capped
# while the sheet is read, before any header or per-row validation. Every
# limit fails closed, names itself and never echoes cell text. Synthetic rows
# only.
class Rook::Ingest::TabularFeedXlsxHardeningRound5Test < Minitest::Test
  X = XlsxBuilder
  Feed = Rook::Ingest::TabularFeed
  Table = Rook::Ingest::XlsxTable
  Rejected = Rook::Ingest::ExtractRejectedError
  LIB_DIR = File.expand_path("../../lib", __dir__)
  MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)
  SOURCE = Rook::SourceDescriptor.new(id: "xlsx-hardening-r5", platform: :epic, channel: :report_extract)
  ENCOUNTER_HEADER = %w[patient_id visit_date department_code dx_code dx_system].freeze

  ENCOUNTER_ROWS = [
    [ "pt-0001", "2025-01-15", "DEPT-A", "E11.9", "ICD-10-CM" ],
    [ "pt-0002", "2025-02-20", "DEPT-B", "I10", "ICD-10-CM" ],
    [ "pt-0003", "2025-03-10", "DEPT-C", "J06.9", "ICD-10-CM" ]
  ].freeze

  CELL_CHARS = 32_767
  TEXT_CHARS = 64 * 1024 * 1024
  # A distinctive visible-ASCII run, so a message that echoes cell text is
  # caught by looking for it.
  MARKER = "SYNTHLONGCELL"
  AMPLIFIED_ROWS = 2_100
  AMPLIFIED_SECONDS = 10

  # Small limits for the direct XlsxTable cases.
  SMALL_CELL = 10
  SMALL_TEXT = 50
  DIRECT_LIMITS = { max_bytes: 1024 * 1024, max_rows: 100, columns: 8 }.freeze

  # --- 1. Per-cell cap ------------------------------------------------------------------

  def test_per_cell_cap_is_excels_cell_limit
    assert_equal CELL_CHARS, Feed::XLSX_MAX_CELL_CHARS
  end

  def test_shared_string_of_exactly_the_cell_limit_loads_in_a_text_column
    rows = encounter_cells
    rows[0][3] = long_text(CELL_CHARS)
    resources = load_bytes(rows_workbook(rows))
    assert_equal long_text(CELL_CHARS), condition_code(resources, 1)
  end

  def test_referenced_shared_string_over_the_cell_limit_rejects_naming_the_limit
    rows = encounter_cells
    rows[0][3] = long_text(CELL_CHARS + 1)
    assert_limit_rejection(rows_workbook(rows), CELL_CHARS)
  end

  def test_unreferenced_shared_string_over_the_cell_limit_rejects_naming_the_limit
    item = %(<si><t xml:space="preserve">#{long_text(CELL_CHARS + 1)}</t></si>)
    assert_limit_rejection(shared_strings_edit(item), CELL_CHARS)
  end

  def test_inline_string_over_the_cell_limit_rejects_naming_the_limit
    rows = encounter_cells.map { |row| inline_row(row) }
    rows[0][3] = X.inline(long_text(CELL_CHARS + 1))
    assert_limit_rejection(rows_workbook(rows), CELL_CHARS)
  end

  # --- 2. Total-text cap ------------------------------------------------------------------

  def test_total_text_cap_is_64_mib_of_characters
    assert_equal TEXT_CHARS, Feed::XLSX_MAX_TEXT_CHARS
  end

  # One 32 767-character shared string referenced from 2 100 rows carries
  # 68 810 700 characters of cell text from a workbook of well under 1 MiB.
  # Measured in a child process killed at the bound, so a reader that pays
  # rows x length fails instead of hanging the suite.
  def test_one_long_shared_string_in_every_row_rejects_within_a_bounded_time
    assert_operator AMPLIFIED_ROWS * CELL_CHARS, :>, TEXT_CHARS
    bytes = amplified_workbook
    assert_operator bytes.bytesize, :<, 1024 * 1024

    with_file(bytes) do |path|
      error_class, message, elapsed = child_load(path, AMPLIFIED_SECONDS)
      assert_equal Rejected.name, error_class, "the load must reject (got #{error_class}: #{message})"
      assert_includes message, TEXT_CHARS.to_s
      refute_includes message, MARKER
      assert_operator elapsed, :<, AMPLIFIED_SECONDS, "load took #{elapsed.round(2)} s"
    end
  end

  # Row 1's patient_id is blank, which per-row validation would reject; the
  # text cap is checked while the sheet is read, so it names the cap instead.
  def test_total_text_cap_is_checked_before_per_row_validation
    error = with_file(amplified_workbook(blank_first_patient: true)) do |path|
      assert_raises(Rejected) { Rook::Ingest.load(feed(path)) }
    end
    assert_includes error.message, TEXT_CHARS.to_s
    refute_includes error.message, MARKER
    refute_includes error.message, "is blank"
  end

  # --- 3. The reader takes the limits as keywords -----------------------------------------

  def test_reader_rejects_a_referenced_shared_string_over_a_small_cell_limit
    error = assert_direct_rejection(X.workbook(sheets: [ X.sheet("Report", [ [ "Q" * (SMALL_CELL + 1) ] ]) ]))
    assert_match(/\b#{SMALL_CELL}\b/o, error.message)
    refute_includes error.message, "QQQQ"
  end

  def test_reader_rejects_an_unreferenced_shared_string_over_a_small_cell_limit
    strings = []
    xml = X.sheet_xml([ [ "short" ] ], strings)
    shared = X.shared_strings_xml(strings + [ "Q" * (SMALL_CELL + 1) ])
    bytes = X.workbook(sheets: [ X.sheet("Report", [], xml: xml) ], replace: { "xl/sharedStrings.xml" => shared })
    error = assert_direct_rejection(bytes)
    assert_match(/\b#{SMALL_CELL}\b/o, error.message)
    refute_includes error.message, "QQQQ"
  end

  def test_reader_rejects_an_inline_string_over_a_small_cell_limit
    error = assert_direct_rejection(X.workbook(sheets: [ X.sheet("Report", [ [ X.inline("Q" * (SMALL_CELL + 1)) ] ]) ]))
    assert_match(/\b#{SMALL_CELL}\b/o, error.message)
    refute_includes error.message, "QQQQ"
  end

  def test_reader_accepts_a_shared_string_of_exactly_a_small_cell_limit
    table = direct_read(X.workbook(sheets: [ X.sheet("Report", [ [ "Q" * SMALL_CELL ] ]) ]))
    assert_equal [ "Q" * SMALL_CELL ], table.rows.compact.flatten.map(&:text)
  end

  def test_reader_rejects_referenced_text_one_over_a_small_total
    rows = [ [ "AAAAAAAAAA", "BBBBBBBBBB", "CCCCCCCCCC" ], [ "DDDDDDDDDD", "EEEEEEEEEE", "F" ] ]
    error = assert_direct_rejection(X.workbook(sheets: [ X.sheet("Report", rows) ]))
    assert_match(/\b#{SMALL_TEXT}\b/o, error.message)
    refute_includes error.message, "AAAA"
  end

  def test_reader_accepts_referenced_text_of_exactly_a_small_total
    rows = [ [ "AAAAAAAAAA", "BBBBBBBBBB", "CCCCCCCCCC" ], [ "DDDDDDDDDD", "EEEEEEEEEE" ] ]
    table = direct_read(X.workbook(sheets: [ X.sheet("Report", rows) ]))
    assert_equal 50, table.rows.compact.flatten.sum { |cell| cell.text.length }
  end

  # 10 shared + 10 inline + 10 number characters per row: two rows (60) are
  # over the total even though the shared strings part holds only 10.
  def test_inline_number_and_shared_cells_all_count_toward_the_total
    row = [ "SSSSSSSSSS", X.inline("IIIIIIIIII"), X.number(1_234_567_890) ]
    assert_equal 30, direct_read(X.workbook(sheets: [ X.sheet("Report", [ row ]) ])).rows.compact.flatten.sum { |c| c.text.length }
    error = assert_direct_rejection(X.workbook(sheets: [ X.sheet("Report", [ row, row ]) ]))
    assert_match(/\b#{SMALL_TEXT}\b/o, error.message)
  end

  def test_inline_and_number_cells_alone_count_toward_the_total
    rows = Array.new(3) { [ X.inline("IIIIIIIIII"), X.number(1_234_567_890) ] }
    error = assert_direct_rejection(X.workbook(sheets: [ X.sheet("Report", rows) ]))
    assert_match(/\b#{SMALL_TEXT}\b/o, error.message)
  end

  # A 9-character shared string referenced 6 times carries 54 characters.
  def test_a_shared_string_counts_once_per_referencing_cell
    five = X.workbook(sheets: [ X.sheet("Report", Array.new(5) { [ "RRRRRRRRR" ] }) ])
    six = X.workbook(sheets: [ X.sheet("Report", Array.new(6) { [ "RRRRRRRRR" ] }) ])
    assert_equal 1, X::Zip.read(six, "xl/sharedStrings.xml").scan("<si>").size
    assert_equal 5, direct_read(five).rows.compact.size
    error = assert_direct_rejection(six)
    assert_match(/\b#{SMALL_TEXT}\b/o, error.message)
    refute_includes error.message, "RRRR"
  end

  # --- 4. The reader rejects before any per-row validation --------------------------------

  def test_reader_raises_the_text_cap_for_rows_that_would_also_fail_validation
    rows = [ ENCOUNTER_HEADER.first(2), [ nil, "QQQQQQQQQ" ], [ "  ", "QQQQQQQQQ" ], [ "QQQQQQQQQ", "QQQQQQQQQ" ] ]
    error = assert_direct_rejection(X.workbook(sheets: [ X.sheet("Report", rows) ]))
    assert_match(/\b#{SMALL_TEXT}\b/o, error.message)
    refute_includes error.message, "QQQQ"
  end

  private

  # --- workbooks ------------------------------------------------------------------------

  # +length+ characters of visible ASCII, a valid code cell.
  def long_text(length)
    (MARKER * ((length / MARKER.length) + 1))[0, length]
  end

  def encounter_cells
    ENCOUNTER_ROWS.map do |patient, date, *rest|
      [ patient, X.date(X.serial_for(Date.iso8601(date))), *rest ]
    end
  end

  def inline_row(row)
    row.map { |cell| cell.is_a?(String) ? X.inline(cell) : cell }
  end

  def rows_workbook(rows, **options)
    X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER, *rows ]) ], **options)
  end

  # Valid encounter rows whose dx_code all reference one 32 767-character
  # shared string. With +blank_first_patient+ row 1 has no patient_id.
  def amplified_workbook(blank_first_patient: false)
    long = long_text(CELL_CHARS)
    serial = X.serial_for(Date.new(2025, 1, 15))
    rows = Array.new(AMPLIFIED_ROWS) do |index|
      patient = blank_first_patient && index.zero? ? nil : format("pt-%05d", index + 1)
      [ patient, X.date(serial), "DEPT-A", long, "ICD-10-CM" ]
    end
    rows_workbook(rows)
  end

  # The encounters workbook with +item+ appended to its shared strings, after
  # every string a cell refers to.
  def shared_strings_edit(item)
    strings = []
    xml = X.sheet_xml([ ENCOUNTER_HEADER, *encounter_cells ], strings)
    shared = X.shared_strings_xml(strings).sub("</sst>", "#{item}</sst>")
    X.workbook(sheets: [ X.sheet("Report", [], xml: xml) ], replace: { "xl/sharedStrings.xml" => shared })
  end

  # --- loading ----------------------------------------------------------------------------

  def feed(path)
    Feed.new(path: path, mapping: reference_mapping("encounters"), source: SOURCE)
  end

  def with_file(bytes, name: "encounters.xlsx")
    Dir.mktmpdir do |dir|
      path = File.join(dir, name)
      File.binwrite(path, bytes)
      yield path
    end
  end

  def load_bytes(bytes)
    with_file(bytes) { |path| Rook::Ingest.load(feed(path)) }
  end

  def condition_code(resources, row)
    condition = resources.find { |r| r["resourceType"] == "Condition" && Feed.lineage(r)[:row] == row }
    condition.dig("code", "coding", 0, "code")
  end

  def direct_read(bytes)
    with_file(bytes) do |path|
      Table.read(path, **DIRECT_LIMITS, max_cell_chars: SMALL_CELL, max_text_chars: SMALL_TEXT)
    end
  end

  CHILD_LOAD = <<~'RUBY'
    require "rook"
    require "rook/ingest/report_mapping"
    require "rook/ingest/tabular_feed"
    path, mapping_path = ARGV
    mapping = Rook::Ingest::ReportMapping.load(mapping_path)
    source = Rook::SourceDescriptor.new(id: "xlsx-hardening-r5-child", platform: :epic, channel: :report_extract)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    outcome = begin
      Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: source).each_resource.count
      [ "none", "" ]
    rescue Rook::Ingest::ExtractFailure => e
      [ e.class.name, e.message ]
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    puts "RESULT #{outcome[0]} #{elapsed}"
    puts "MESSAGE #{outcome[1].lines.first.to_s.chomp}"
  RUBY

  # Loads +path+ in a child Ruby killed after +cap+ seconds. Returns the
  # extract error's class name ("none" when it loaded), its message and the
  # load's seconds.
  def child_load(path, cap)
    command = [ RbConfig.ruby, "-I", LIB_DIR, "-e", CHILD_LOAD, path, File.join(MAPPINGS_DIR, "encounters.yml") ]
    output = nil
    Open3.popen2e(*command) do |stdin, out, wait|
      stdin.close
      begin
        Timeout.timeout(cap) { output = out.read }
      rescue Timeout::Error
        Process.kill("KILL", wait.pid)
        flunk "the child load was still running after #{cap} s"
      end
      assert wait.value.success?, "child load failed: #{output}"
    end
    result = output.match(/^RESULT (\S+) ([\d.]+)$/) or flunk "no result from the child load: #{output}"
    message = output[/^MESSAGE (.*)$/, 1].to_s
    [ result[1], message, result[2].to_f ]
  end

  # --- assertions ----------------------------------------------------------------------------

  # All-or-nothing rejection naming +limit+ and echoing no cell text.
  def assert_limit_rejection(bytes, limit)
    with_file(bytes) do |path|
      yielded = []
      error = assert_raises(Rejected) { feed(path).each_resource { |r| yielded << r } }
      assert_empty yielded, "a failed extract must yield nothing"
      assert_raises(Rejected) { Rook::Ingest.load(feed(path)) }
      assert_equal "encounters.xlsx", error.extract
      assert_includes error.message, limit.to_s
      refute_includes error.message, MARKER
      error
    end
  end

  def assert_direct_rejection(bytes)
    assert_raises(Table::Rejection) { direct_read(bytes) }
  end

  # --- mappings ---------------------------------------------------------------------------------

  def reference_mapping(name)
    @reference_mappings ||= {}
    @reference_mappings[name] ||= Rook::Ingest::ReportMapping.load(File.join(MAPPINGS_DIR, "#{name}.yml"))
  end
end
