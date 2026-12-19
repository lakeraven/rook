# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "timeout"
require "tmpdir"
require "yaml"
require_relative "../support/xlsx_builder"

# Hardening rules for .xlsx report extracts (#194, round 2). The reader keeps
# memory and time bounded on hostile sheets, reads only real SpreadsheetML
# rows and cells, judges macro content types on parsed values, keeps
# elapsed-time formats out of date columns, treats malformed cells as
# unreadable and never reads a hidden sheet silently. Synthetic rows only.
class Rook::Ingest::TabularFeedXlsxHardeningTest < Minitest::Test
  X = XlsxBuilder
  Feed = Rook::Ingest::TabularFeed
  Rejected = Rook::Ingest::ExtractRejectedError
  Unreadable = Rook::Ingest::ExtractUnreadableError
  MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)
  SOURCE = Rook::SourceDescriptor.new(id: "xlsx-hardening-a", platform: :epic, channel: :report_extract)
  ENCOUNTER_HEADER = %w[patient_id visit_date department_code dx_code dx_system].freeze
  LABS_HEADER = %w[patient_id result_date lab_code lab_system result_value result_unit].freeze
  UNSET = Object.new.freeze
  FOREIGN_NS = "urn:x-synthetic-foreign"

  ENCOUNTER_ROWS = [
    [ "pt-0001", "2025-01-15", "DEPT-A", "E11.9", "ICD-10-CM" ],
    [ "pt-0002", "2025-02-20", "DEPT-B", "I10", "ICD-10-CM" ],
    [ "pt-0003", "2025-03-10", "DEPT-C", "J06.9", "ICD-10-CM" ]
  ].freeze
  LAB_ROW = [ "pt-0001", "2025-01-15", "4548-4", "LOINC", "7.2", "%" ].freeze

  SPARSE_ROWS = 20_000
  SPARSE_SECONDS = 5
  SPARSE_ALLOCATIONS = 5_000_000
  SPARSE_PEAK_GROWTH_KIB = 256 * 1024
  LONG_REFERENCE_LETTERS = 200_000
  LONG_REFERENCE_SECONDS = 2

  # The cellXfs index the styles written by +styles_with+ add after the
  # builder's own five.
  EXTRA_STYLE = X::CELL_XFS.size

  # --- 1. Sparse columns ----------------------------------------------------------

  def test_sparse_far_right_cells_reject_with_bounded_time_and_memory
    header = X.row_xml(ENCOUNTER_HEADER.map { |name| X.inline(name) }, 1, [])
    body = (2..(SPARSE_ROWS + 1)).map do |r|
      %(<row r="#{r}"><c r="XFC#{r}" t="inlineStr"><is><t>x</t></is></c></row>)
    end
    bytes = X.workbook(sheets: [ X.sheet("Report", [], xml: X.worksheet_xml(header + body.join)) ])

    with_file(bytes) do |path|
      GC.start
      peak_before = peak_rss_kib
      allocated_before = GC.stat(:total_allocated_objects)
      error, elapsed = bounded_load(path, SPARSE_SECONDS)
      allocated = GC.stat(:total_allocated_objects) - allocated_before
      peak_growth = peak_before && (peak_rss_kib - peak_before)

      assert_kind_of Rejected, error
      assert_equal 1, error.row
      assert_includes error.message, "row 1"
      assert_includes error.message, "wrong number of cells"
      if peak_growth
        assert_operator peak_growth, :<, SPARSE_PEAK_GROWTH_KIB,
                        "peak resident memory grew by #{peak_growth / 1024} MiB: the reader stored sparse rows"
      end
      assert_operator allocated, :<, SPARSE_ALLOCATIONS, "load allocated #{allocated} objects"
      assert_operator elapsed, :<, SPARSE_SECONDS, "load took #{elapsed.round(2)} s"
    end
  end

  def test_empty_styled_cell_at_the_last_columns_is_ignored
    rows = encounter_cells.map { |row| row + Array.new(16_377) + [ X.empty ] }
    rows.each { |row| assert_equal "XFC", X.column_letters(row.size - 1) }
    resources = load_bytes(X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER, *rows ]) ]))
    assert_equal [ 1, 2, 3 ], encounter_rows_loaded(resources)
  end

  # --- 2. Column letters ------------------------------------------------------------

  def test_cell_reference_with_a_huge_column_is_unreadable_quickly
    reference = "#{'A' * LONG_REFERENCE_LETTERS}2"
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub(/<c r="A2"/, %(<c r="#{reference}")) }
    with_file(bytes) do |path|
      error, elapsed = bounded_load(path, LONG_REFERENCE_SECONDS)
      assert_kind_of Unreadable, error
      assert_operator elapsed, :<, LONG_REFERENCE_SECONDS, "load took #{elapsed.round(2)} s"
    end
  end

  # --- 3. Only SpreadsheetML rows and cells under sheetData are data ----------------

  def test_foreign_row_in_an_extension_after_sheet_data_adds_nothing
    extension = %(<extLst><ext uri="{X}"><foo:row xmlns:foo="#{FOREIGN_NS}" r="5">#{smuggled_cells(5)}</foo:row>) +
                %(</ext></extLst>)
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub("</sheetData>", "</sheetData>#{extension}") }
    resources = load_bytes(bytes)
    assert_equal [ 1, 2, 3 ], encounter_rows_loaded(resources)
    refute(resources.any? { |r| r.to_s.include?("pt-0009") }, "the smuggled patient must not load")
  end

  def test_main_namespace_row_outside_sheet_data_adds_nothing
    extension = %(<extLst><ext uri="{X}"><row r="5">#{smuggled_cells(5)}</row></ext></extLst>)
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub("</sheetData>", "</sheetData>#{extension}") }
    resources = load_bytes(bytes)
    assert_equal [ 1, 2, 3 ], encounter_rows_loaded(resources)
    refute(resources.any? { |r| r.to_s.include?("pt-0009") }, "the smuggled patient must not load")
  end

  def test_row_nested_inside_a_row_is_unreadable
    bytes = sheet_edit(encounter_cells) do |xml|
      inner = xml[%r{<row r="4">.*?</row>}m]
      xml.sub(inner, "").sub(%r{(<row r="3">.*?)</row>}m) { "#{Regexp.last_match(1)}#{inner}</row>" }
    end
    assert_unreadable(bytes)
  end

  def test_foreign_namespace_cell_inside_a_real_row_is_unreadable
    foreign = %(<x:c xmlns:x="#{FOREIGN_NS}" r="A2" t="inlineStr"><x:is><x:t>pt-0009</x:t></x:is></x:c>)
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub(%r{(<row r="2">.*?)</row>}m) { "#{Regexp.last_match(1)}#{foreign}</row>" } }
    assert_unreadable(bytes)
  end

  def test_foreign_namespace_row_inside_sheet_data_is_unreadable
    foreign = %(<foo:row xmlns:foo="#{FOREIGN_NS}" r="5">#{smuggled_cells(5)}</foo:row>)
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub("</sheetData>", "#{foreign}</sheetData>") }
    assert_unreadable(bytes)
  end

  # --- 4. Macro content types are judged on parsed values ---------------------------

  def test_vba_project_content_type_spelled_with_a_character_reference_rejects
    override = %(<Override PartName="/xl/payload.bin" ContentType="application/vnd.ms-office.vba&#80;roject"/>)
    types = X.content_types_xml([ "xl/worksheets/sheet1.xml" ], false, []).sub("</Types>", "#{override}</Types>")
    bytes = encounter_workbook(extra_entries: { "xl/payload.bin" => "synthetic payload bytes" },
                               replace: { "[Content_Types].xml" => types })
    error = assert_rejected_bytes(bytes)
    assert_includes error.message, "macro"
  end

  def test_macro_enabled_content_type_spelled_with_a_character_reference_rejects
    types = X.content_types_xml([ "xl/worksheets/sheet1.xml" ], true, []).sub("macroEnabled", "macro&#69;nabled")
    refute_includes types, "macroEnabled"
    error = assert_rejected_bytes(encounter_workbook(replace: { "[Content_Types].xml" => types }))
    assert_includes error.message, "macro"
  end

  # --- 5. Elapsed-time formats are not dates ----------------------------------------

  (18..21).each do |format_id|
    define_method(:"test_builtin_elapsed_time_format_#{format_id}_in_date_column_rejects") do
      assert_visit_date_rejected(styles_with(format_id))
    end
  end

  { "bracket_hours" => "[h]:mm", "hours_minutes_seconds" => "h:mm:ss", "minutes_seconds" => "mm:ss" }
    .each do |label, code|
      define_method(:"test_custom_elapsed_time_format_#{label}_in_date_column_rejects") do
        assert_visit_date_rejected(styles_with(165, code))
      end
    end

  [ 14, 15, 16, 17, 22 ].each do |format_id|
    define_method(:"test_builtin_date_format_#{format_id}_stays_a_date") do
      assert_equal "2025-01-15", loaded_visit_date(styles_with(format_id))
    end
  end

  { "iso" => "yyyy-mm-dd", "day_month_year" => "d-mmm-yy" }.each do |label, code|
    define_method(:"test_custom_date_format_#{label}_stays_a_date") do
      assert_equal "2025-01-15", loaded_visit_date(styles_with(165, code))
    end
  end

  # --- 6. Malformed cells are unreadable, not resolved ------------------------------

  def test_negative_shared_string_index_is_unreadable
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub(%r{<c r="A2"[^>]*>.*?</c>}m, %(<c r="A2" t="s"><v>-1</v></c>)) }
    assert_unreadable(bytes)
  end

  { "negative" => "-1", "out_of_range" => "999" }.each do |label, style|
    define_method(:"test_#{label}_style_index_is_unreadable") do
      bytes = sheet_edit(encounter_cells) { |xml| xml.sub(/<c r="B2" s="\d+"/, %(<c r="B2" s="#{style}")) }
      assert_includes X::Zip.read(bytes, "xl/worksheets/sheet1.xml"), %(<c r="B2" s="#{style}")
      assert_unreadable(bytes)
    end
  end

  def test_two_cells_with_the_same_reference_in_a_row_are_unreadable
    duplicate = %(<c r="A2" t="inlineStr"><is><t>pt-0009</t></is></c>)
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub(%r{(<c r="A2"[^>]*>.*?</c>)}m) { "#{Regexp.last_match(1)}#{duplicate}" } }
    assert_unreadable(bytes)
  end

  %w[7_2 1_000].each do |text|
    define_method(:"test_number_cell_#{text}_in_decimal_column_rejects") do
      row = lab_cells
      row[LABS_HEADER.index("result_value")] = X.number(text)
      bytes = X.workbook(sheets: [ X.sheet("Report", [ LABS_HEADER, row ]) ])
      assert_rejected_bytes(bytes, name: "labs.xlsx", mapping: reference_mapping("labs"),
                                   column: "result_value", row: 1)
    end
  end

  # --- 7. Hidden sheets ---------------------------------------------------------------

  %w[hidden veryHidden].each do |state|
    define_method(:"test_first_sheet_#{state}_rejects") do
      sheets = [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]) ]
      error = assert_rejected_bytes(X.workbook(sheets: sheets, replace: workbook_states(sheets, "Report" => state)))
      assert_includes error.message, "hidden"
    end
  end

  def test_mapping_sheet_that_is_hidden_rejects
    sheets = [
      X.sheet("Summary", [ [ "note" ], [ "synthetic note" ] ]),
      X.sheet("Encounters", [ ENCOUNTER_HEADER, *encounter_cells ])
    ]
    bytes = X.workbook(sheets: sheets, replace: workbook_states(sheets, "Encounters" => "hidden"))
    error = assert_rejected_bytes(bytes, mapping: mapping_with_sheet("Encounters"))
    assert_includes error.message, "hidden"
  end

  def test_hidden_sheet_that_is_not_read_is_ignored
    sheets = [
      X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]),
      X.sheet("Scratch", [ [ "note" ], [ "synthetic note" ] ])
    ]
    bytes = X.workbook(sheets: sheets, replace: workbook_states(sheets, "Scratch" => "veryHidden"))
    assert_equal [ 1, 2, 3 ], encounter_rows_loaded(load_bytes(bytes))
  end

  private

  # --- workbooks ------------------------------------------------------------------------

  def encounter_cells
    ENCOUNTER_ROWS.map do |patient, date, *rest|
      [ patient, X.date(X.serial_for(Date.iso8601(date))), *rest ]
    end
  end

  def lab_cells
    patient, date, code, system, value, unit = LAB_ROW
    [ patient, X.date(X.serial_for(Date.iso8601(date))), code, system, X.number(value), unit ]
  end

  def encounter_workbook(**options)
    X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]) ], **options)
  end

  # The encounters workbook with its sheet XML passed through the block. The
  # shared strings the sheet refers to are written alongside.
  def sheet_edit(data_rows, **options)
    strings = []
    xml = yield X.sheet_xml([ ENCOUNTER_HEADER, *data_rows ], strings)
    replace = { "xl/sharedStrings.xml" => X.shared_strings_xml(strings) }.merge(options.delete(:replace) || {})
    X.workbook(sheets: [ X.sheet("Report", [], xml: xml) ], replace: replace, **options)
  end

  # A complete encounter row for a synthetic patient no real row names.
  def smuggled_cells(row)
    [
      %(<c r="A#{row}" t="inlineStr"><is><t>pt-0009</t></is></c>),
      %(<c r="B#{row}" s="#{X::STYLE_DATE}"><v>45672</v></c>),
      %(<c r="C#{row}" t="inlineStr"><is><t>DEPT-Z</t></is></c>),
      %(<c r="D#{row}" t="inlineStr"><is><t>I10</t></is></c>),
      %(<c r="E#{row}" t="inlineStr"><is><t>ICD-10-CM</t></is></c>)
    ].join
  end

  # The builder's styles plus one cellXfs entry (index EXTRA_STYLE) using
  # +format_id+, with a custom numFmt when +code+ is given.
  def styles_with(format_id, code = nil)
    formats = [ [ 164, X::CUSTOM_DATE_FORMAT ] ]
    formats << [ format_id, code ] if code
    num_fmts = formats.map { |id, text| %(<numFmt numFmtId="#{id}" formatCode="#{X.escape(text)}"/>) }
    xfs = (X::CELL_XFS + [ format_id ]).map do |id|
      apply = id.zero? ? "" : %( applyNumberFormat="1")
      %(<xf numFmtId="#{id}" fontId="0" fillId="0" borderId="0" xfId="0"#{apply}/>)
    end
    X.xml_declaration +
      %(<styleSheet xmlns="#{X::MAIN_NS}">) +
      %(<numFmts count="#{num_fmts.size}">#{num_fmts.join}</numFmts>) +
      %(<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>) +
      %(<fills count="2"><fill><patternFill patternType="none"/></fill>) +
      %(<fill><patternFill patternType="gray125"/></fill></fills>) +
      %(<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>) +
      %(<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>) +
      %(<cellXfs count="#{xfs.size}">#{xfs.join}</cellXfs>) +
      %(<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>) +
      %(</styleSheet>)
  end

  def styled_visit_date_workbook(styles)
    rows = encounter_cells
    rows[0][1] = X.date(45_672, style: EXTRA_STYLE)
    X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER, *rows ]) ], replace: { "xl/styles.xml" => styles })
  end

  def workbook_states(sheets, states)
    xml = X.workbook_xml(sheets, nil)
    states.each do |name, state|
      xml = xml.sub(%(<sheet name="#{name}"), %(<sheet name="#{name}" state="#{state}"))
    end
    { "xl/workbook.xml" => xml }
  end

  # --- loading ----------------------------------------------------------------------------

  def feed(path, mapping)
    Feed.new(path: path, mapping: mapping, source: SOURCE)
  end

  def with_file(bytes, name: "encounters.xlsx")
    Dir.mktmpdir do |dir|
      path = File.join(dir, name)
      File.binwrite(path, bytes)
      yield path
    end
  end

  def load_bytes(bytes, name: "encounters.xlsx", mapping: reference_mapping("encounters"))
    with_file(bytes, name: name) { |path| Rook::Ingest.load(feed(path, mapping)) }
  end

  def encounter_rows_loaded(resources)
    resources.select { |r| r["resourceType"] == "Encounter" }.map { |r| Feed.lineage(r)[:row] }.sort
  end

  def loaded_visit_date(styles)
    resources = load_bytes(styled_visit_date_workbook(styles))
    encounter = resources.find { |r| r["resourceType"] == "Encounter" && Feed.lineage(r)[:row] == 1 }
    encounter.dig("period", "start")
  end

  # Loads +path+ under a hard cap of three times +limit+ seconds, so a reader
  # that never finishes fails instead of hanging. Returns the extract error
  # (nil when the load succeeded) and the elapsed seconds.
  def bounded_load(path, limit)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = Timeout.timeout(limit * 3) do
      Rook::Ingest.load(feed(path, reference_mapping("encounters")))
      nil
    rescue Rook::Ingest::ExtractFailure => e
      e
    end
    [ error, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started ]
  rescue Timeout::Error
    flunk "the load was still running after #{limit * 3} s (limit #{limit} s)"
  end

  # Peak resident set size of this process in KiB, or nil where /proc is not
  # available.
  def peak_rss_kib
    File.read("/proc/self/status")[/^VmHWM:\s+(\d+)/, 1]&.to_i
  rescue SystemCallError
    nil
  end

  # --- assertions ----------------------------------------------------------------------------

  # All-or-nothing: each_resource yields nothing and Rook::Ingest.load raises.
  def assert_rejected_bytes(bytes, name: "encounters.xlsx", mapping: reference_mapping("encounters"),
                            column: UNSET, row: UNSET, error_class: Rejected)
    with_file(bytes, name: name) do |path|
      yielded = []
      error = assert_raises(error_class) { feed(path, mapping).each_resource { |r| yielded << r } }
      assert_empty yielded, "a failed extract must yield nothing"
      assert_raises(error_class) { Rook::Ingest.load(feed(path, mapping)) }
      assert_equal name, error.extract
      unless column == UNSET
        assert_equal column, error.column
        assert_includes error.message, "column #{column}"
      end
      unless row == UNSET
        assert_equal row, error.row
        assert_includes error.message, "row #{row}"
      end
      error
    end
  end

  def assert_unreadable(bytes)
    error = assert_rejected_bytes(bytes, error_class: Unreadable)
    assert error.message.start_with?("could not read encounters.xlsx"), error.message
    error
  end

  def assert_visit_date_rejected(styles)
    assert_rejected_bytes(styled_visit_date_workbook(styles), column: "visit_date", row: 1)
  end

  # --- mappings ---------------------------------------------------------------------------------

  def reference_mapping(name)
    @reference_mappings ||= {}
    @reference_mappings[name] ||= Rook::Ingest::ReportMapping.load(File.join(MAPPINGS_DIR, "#{name}.yml"))
  end

  def mapping_with_sheet(sheet)
    data = YAML.safe_load(File.read(File.join(MAPPINGS_DIR, "encounters.yml")), permitted_classes: [], aliases: false)
    Rook::Ingest::ReportMapping.new(data.merge("sheet" => sheet))
  end
end
