# frozen_string_literal: true

require "test_helper"
require "csv"
require "date"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "tmpdir"
require "yaml"
require_relative "../support/xlsx_builder"

# Report extracts saved as Excel load like CSV (#194). A path whose basename
# ends in .xlsx (any case) is read as a workbook through the same mapping,
# all-or-nothing validation and data-row numbering (sheet row N+1 is data
# row N). Synthetic rows only.
class Rook::Ingest::TabularFeedXlsxTest < Minitest::Test
  X = XlsxBuilder
  Feed = Rook::Ingest::TabularFeed
  Rejected = Rook::Ingest::ExtractRejectedError
  Unreadable = Rook::Ingest::ExtractUnreadableError
  LINEAGE_URL = "https://terminology.lakeraven.com/StructureDefinition/report-extract-row"
  SOURCE = Rook::SourceDescriptor.new(id: "xlsx-reports-a", platform: :epic, channel: :report_extract)
  MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)
  ENCOUNTER_HEADER = %w[patient_id visit_date department_code dx_code dx_system].freeze
  LABS_HEADER = %w[patient_id result_date lab_code lab_system result_value result_unit].freeze
  UNSET = Object.new.freeze
  MIB64 = 64 * 1024 * 1024

  # Synthetic rows per reference mapping, as CSV text.
  PARITY_ROWS = {
    "encounters" => [
      %w[pt-0001 2025-01-15 DEPT-A E11.9 ICD-10-CM],
      %w[pt-0002 2025-02-20 DEPT-B I10 ICD-10-CM],
      %w[pt-0003 2025-03-10 DEPT-C J06.9 ICD-10-CM]
    ],
    "labs" => [
      %w[pt-0001 2025-01-15 4548-4 LOINC 7.2 %],
      %w[pt-0002 2025-02-01 2093-3 LOINC 140 mg/dL],
      %w[pt-0003 2025-03-10 2345-7 LOINC 0.95 g/L]
    ],
    "procedures" => [
      %w[pt-0001 2025-01-15 83036 CPT],
      %w[pt-0002 2025-02-01 80061 CPT],
      %w[pt-0003 2025-03-10 99213 CPT]
    ],
    "vitals" => [
      %w[pt-0001 2025-01-15 SITE-01 128 82 mm[Hg]],
      %w[pt-0002 2025-02-01 SITE-01 141 90 mm[Hg]],
      %w[pt-0003 2025-03-10 SITE-02 118.5 76 mm[Hg]]
    ]
  }.freeze

  # --- 1. Parity --------------------------------------------------------

  PARITY_ROWS.each_key do |name|
    define_method(:"test_xlsx_#{name}_extract_loads_like_its_csv_twin") do
      assert_parity(name)
    end
  end

  def test_xlsx_and_csv_twins_carry_equal_ids
    csv, xlsx = twin_loads("encounters")
    assert_equal csv.map { |r| [ r["resourceType"], r["id"] ] }, xlsx.map { |r| [ r["resourceType"], r["id"] ] }
    assert_equal 6, xlsx.size
  end

  def test_xlsx_lineage_names_the_xlsx_basename_and_data_rows
    resources = load_rows(three_encounter_rows)
    encounters = resources.select { |r| r["resourceType"] == "Encounter" }
    assert_equal [ 1, 2, 3 ], encounters.map { |r| Feed.lineage(r)[:row] }
    encounters.each do |encounter|
      assert_equal({ extract: "encounters.xlsx", row: Feed.lineage(encounter)[:row], mapping: "encounters",
                     mapping_version: "1" }, Feed.lineage(encounter))
    end
  end

  def test_xlsx_extension_is_case_insensitive
    resources = load_rows(three_encounter_rows, name: "ENCOUNTERS.XLSX")
    assert_equal 3, resources.count { |r| r["resourceType"] == "Encounter" }
    assert_equal "ENCOUNTERS.XLSX", Feed.lineage(resources.first)[:extract]
  end

  def test_inline_string_cells_load_like_shared_string_cells
    inline_rows = three_encounter_rows.map do |row|
      row.map { |cell| cell.is_a?(String) ? X.inline(cell) : cell }
    end
    assert_equal load_rows(three_encounter_rows), load_rows(inline_rows)
  end

  def test_non_xlsx_name_stays_on_the_csv_path
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.binwrite(path, workbook_bytes(three_encounter_rows))
      assert_raises(Unreadable) { feed(path).each_resource.to_a }
    end
  end

  # --- 2. Sheet -----------------------------------------------------------

  def test_default_sheet_is_first_in_workbook_order_not_sheet1_part
    sheets = [
      X.sheet("Report", [ ENCOUNTER_HEADER, *three_encounter_rows ], part: 2),
      X.sheet("Notes", [ [ "note" ], [ "synthetic note" ] ], part: 1)
    ]
    resources = load_sheets(sheets)
    assert_equal 3, resources.count { |r| r["resourceType"] == "Encounter" }
  end

  def test_default_sheet_does_not_fall_through_to_a_later_sheet
    sheets = [
      X.sheet("Notes", [ [ "note" ], [ "synthetic note" ] ]),
      X.sheet("Report", [ ENCOUNTER_HEADER, *three_encounter_rows ])
    ]
    assert_rejected(sheets: sheets, column: "patient_id", row: nil)
  end

  def test_mapping_sheet_key_reads_the_named_sheet
    sheets = [
      X.sheet("Summary", [ [ "note" ], [ "synthetic note" ] ]),
      X.sheet("Encounters", [ ENCOUNTER_HEADER, *three_encounter_rows ])
    ]
    resources = load_sheets(sheets, mapping: mapping_with("encounters", "sheet" => "Encounters"))
    assert_equal 3, resources.count { |r| r["resourceType"] == "Encounter" }
  end

  def test_mapping_sheet_key_naming_an_absent_sheet_rejects
    sheets = [ X.sheet("Encounters", [ ENCOUNTER_HEADER, *three_encounter_rows ]) ]
    error = assert_rejected(sheets: sheets, mapping: mapping_with("encounters", "sheet" => "Visits"))
    assert_includes error.message, "sheet"
    assert_includes error.message, "Visits"
  end

  def test_csv_load_ignores_the_mapping_sheet_key
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.csv")
      File.write(path, csv_text(ENCOUNTER_HEADER, PARITY_ROWS.fetch("encounters")))
      mapping = mapping_with("encounters", "sheet" => "Visits")
      resources = Rook::Ingest.load(feed(path, mapping: mapping))
      assert_equal 3, resources.count { |r| r["resourceType"] == "Encounter" }
    end
  end

  # --- 3. Formulas ------------------------------------------------------------

  def test_formula_in_text_column_with_cached_value_rejects
    rows = three_encounter_rows
    rows[1][3] = X.formula("\"I10\"", cached: "I10", type: "str")
    assert_formula_rejected(rows, column: "dx_code", row: 2)
  end

  def test_formula_in_date_column_with_cached_serial_rejects
    rows = three_encounter_rows
    rows[1][1] = X.formula("TODAY()", cached: serial("2025-02-20"), style: X::STYLE_DATE)
    assert_formula_rejected(rows, column: "visit_date", row: 2)
  end

  def test_formula_without_cached_value_rejects
    rows = three_encounter_rows
    rows[2][1] = X.formula("TODAY()", style: X::STYLE_DATE)
    assert_formula_rejected(rows, column: "visit_date", row: 3)
  end

  def test_formula_in_decimal_column_rejects
    rows = parity_cells("labs")
    rows[0][4] = X.formula("3.6*2", cached: "7.2")
    assert_formula_rejected(rows, column: "result_value", row: 1, mapping: reference_mapping("labs"),
                            name: "labs.xlsx", header: LABS_HEADER)
  end

  def test_shared_formula_child_without_text_rejects
    rows = three_encounter_rows
    rows[1][1] = X.formula(cached: serial("2025-02-20"), mode: :shared_child, style: X::STYLE_DATE)
    assert_formula_rejected(rows, column: "visit_date", row: 2)
  end

  def test_shared_formula_master_and_children_reject_at_the_first
    rows = three_encounter_rows
    rows[0][1] = X.formula("DATE(2025,1,15)", cached: serial("2025-01-15"), mode: :shared_master,
                           style: X::STYLE_DATE)
    rows[1][1] = X.formula(cached: serial("2025-02-20"), mode: :shared_child, style: X::STYLE_DATE)
    assert_formula_rejected(rows, column: "visit_date", row: 1)
  end

  def test_array_formula_rejects
    rows = three_encounter_rows
    rows[2][2] = X.formula("UPPER(\"dept-c\")", cached: "DEPT-C", type: "str", mode: :array)
    assert_formula_rejected(rows, column: "department_code", row: 3)
  end

  def test_formula_in_header_row_rejects
    header = ENCOUNTER_HEADER.dup
    header[1] = X.formula("\"visit_date\"", cached: "visit_date", type: "str")
    error = assert_rejected(rows: [ header, *three_encounter_rows ])
    assert_includes error.message, "formula"
  end

  def test_formula_in_a_sheet_that_is_not_read_is_ignored
    sheets = [
      X.sheet("Report", [ ENCOUNTER_HEADER, *three_encounter_rows ]),
      X.sheet("Totals", [ [ "count" ], [ X.formula("COUNTA(Report!A:A)-1", cached: 3) ] ])
    ]
    resources = load_sheets(sheets)
    assert_equal 3, resources.count { |r| r["resourceType"] == "Encounter" }
  end

  def test_formula_rejection_never_echoes_the_formula_or_cached_text
    rows = three_encounter_rows
    rows[1][3] = X.formula("\"Z99.SECRET\"", cached: "Z99.SECRET", type: "str")
    error = assert_formula_rejected(rows, column: "dx_code", row: 2)
    refute_includes error.message, "SECRET"
  end

  # --- 4. Macro-enabled / not xlsx ---------------------------------------------

  %w[xlsm xltm xlam].each do |extension|
    define_method(:"test_#{extension}_path_is_rejected_as_macro_enabled_without_opening") do
      error = assert_rejected_path_bytes("encounters.#{extension}", workbook_bytes(three_encounter_rows))
      assert_includes error.message, "macro"
    end
  end

  %w[xlsb xls XLSM].each do |extension|
    define_method(:"test_#{extension.downcase}_#{extension == 'XLSM' ? 'upper_' : ''}path_is_rejected_without_opening") do
      assert_rejected_path_bytes("encounters.#{extension}", workbook_bytes(three_encounter_rows))
    end
  end

  def test_macro_typed_path_is_rejected_even_when_not_a_zip
    assert_rejected_path_bytes("encounters.xlsm", csv_text(ENCOUNTER_HEADER, PARITY_ROWS.fetch("encounters")))
  end

  [ "xl/vbaProject.bin", "xl/VBAPROJECT.BIN", "customUI/vbaProject.bin", "vbaProject.bin" ].each do |entry|
    define_method(:"test_xlsx_holding_#{entry.tr('/.', '__')}_is_rejected_as_macro_enabled") do
      error = assert_rejected(rows: [ ENCOUNTER_HEADER, *three_encounter_rows ],
                              extra_entries: { entry => "synthetic VBA bytes" })
      assert_includes error.message, "macro"
    end
  end

  def test_xlsx_holding_a_macrosheet_part_is_rejected_as_macro_enabled
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, *three_encounter_rows ],
                            extra_entries: { "xl/macrosheets/sheet1.xml" => X.worksheet_xml("") })
    assert_includes error.message, "macro"
  end

  def test_xlsx_declaring_a_macro_enabled_content_type_is_rejected
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, *three_encounter_rows ], macro_enabled: true)
    assert_includes error.message, "macro"
  end

  def test_xlsx_that_is_csv_text_is_unreadable
    assert_unreadable_bytes(csv_text(ENCOUNTER_HEADER, PARITY_ROWS.fetch("encounters")))
  end

  def test_zero_byte_xlsx_is_unreadable
    assert_unreadable_bytes("")
  end

  def test_missing_xlsx_is_unreadable
    Dir.mktmpdir do |dir|
      error = assert_raises(Unreadable) { feed(File.join(dir, "encounters.xlsx")).each_resource.to_a }
      assert error.message.start_with?("could not read encounters.xlsx"), error.message
    end
  end

  def test_zip_without_workbook_part_is_unreadable
    assert_unreadable_bytes(workbook_bytes(three_encounter_rows, omit: [ "xl/workbook.xml" ]))
  end

  def test_malformed_sheet_xml_is_unreadable
    broken = %(<?xml version="1.0"?><worksheet xmlns="#{X::MAIN_NS}"><sheetData><row r="1"><c r="A1")
    assert_unreadable_bytes(workbook_bytes(three_encounter_rows, replace: { "xl/worksheets/sheet1.xml" => broken }))
  end

  def test_truncated_zip_is_unreadable
    bytes = workbook_bytes(three_encounter_rows)
    assert_unreadable_bytes(bytes.byteslice(0, bytes.bytesize / 2))
  end

  # --- 5. Bounds --------------------------------------------------------------

  def test_bound_constants
    assert_equal 64 * 1024 * 1024, Feed::XLSX_MAX_EXPANDED_BYTES
    assert_equal 100_000, Feed::XLSX_MAX_ROWS
  end

  def test_entries_expanding_past_64_mib_reject
    filler = "\0" * (MIB64 + 1)
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, *three_encounter_rows ],
                            extra_entries: { "xl/media/image1.png" => filler })
    assert_match(/67108864|64 MiB/, error.message)
  end

  def test_expanded_bound_is_the_total_across_entries
    half = "\0" * ((MIB64 / 2) + 1024)
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, *three_encounter_rows ],
                            extra_entries: { "xl/media/image1.png" => half, "xl/media/image2.png" => half })
    assert_match(/67108864|64 MiB/, error.message)
  end

  def test_expanded_bound_holds_when_zip_headers_understate_the_size
    rows_xml = X.row_xml(ENCOUNTER_HEADER.map { |name| X.inline(name) }, 1, [])
    filler = "<!--#{'a' * (MIB64 + 1)}-->"
    sheet = X.worksheet_xml(rows_xml).sub("<sheetData>", "#{filler}<sheetData>")
    error = assert_rejected(
      sheets: [ X.sheet("Report", [], xml: sheet) ],
      declared_sizes: { "xl/worksheets/sheet1.xml" => 4096 }
    )
    assert_match(/67108864|64 MiB/, error.message)
  end

  def test_more_than_100000_data_rows_reject_before_cell_validation
    error = assert_rejected(sheets: [ single_cell_rows_sheet(100_001) ])
    assert_includes error.message, "100000"
  end

  def test_exactly_100000_data_rows_pass_the_row_bound
    # The bound is not hit, so validation reaches data row 1 and rejects its
    # missing cells (blank inside the header width), not the row count.
    error = assert_rejected(sheets: [ single_cell_rows_sheet(100_000) ], row: 1)
    refute_includes error.message, "100000"
  end

  # --- 6. Dates ---------------------------------------------------------------

  {
    1 => "1900-01-01",
    59 => "1900-02-28",
    61 => "1900-03-01",
    45_672 => "2025-01-15"
  }.each do |serial, iso|
    define_method(:"test_1900_serial_#{serial}_is_#{iso.tr('-', '_')}") do
      assert_equal iso, loaded_visit_date(X.date(serial))
    end
  end

  def test_fictitious_1900_02_29_serial_60_rejects
    assert_cell_rejected(1, X.date(60), "visit_date")
  end

  { "zero" => 0, "negative" => -1, "fractional" => "45672.5" }.each do |label, serial|
    define_method(:"test_#{label}_date_serial_rejects") do
      assert_cell_rejected(1, X.date(serial), "visit_date")
    end
  end

  def test_date1904_workbook_shifts_serials
    assert_equal "2025-01-15", loaded_visit_date(X.date(44_210), date1904: "1")
  end

  def test_date1904_true_is_honoured
    assert_equal "2025-01-15", loaded_visit_date(X.date(44_210), date1904: "true")
  end

  def test_date1904_serial_zero_is_1904_01_01
    assert_equal "1904-01-01", loaded_visit_date(X.date(0), date1904: "1")
  end

  def test_date1904_zero_flag_keeps_the_1900_system
    assert_equal "2025-01-15", loaded_visit_date(X.date(45_672), date1904: "0")
  end

  def test_custom_date_number_format_is_a_date
    assert_equal "2025-01-15", loaded_visit_date(X.date(45_672, style: X::STYLE_DATE_CUSTOM))
  end

  def test_builtin_date_time_format_22_with_whole_serial_is_a_date
    assert_equal "2025-01-15", loaded_visit_date(X.date(45_672, style: X::STYLE_DATE_TIME))
  end

  def test_serial_converts_regardless_of_the_mapping_format
    mapping = encounters_with_date_format("%m/%d/%Y")
    assert_equal "2025-01-15", loaded_visit_date(X.date(45_672), mapping: mapping)
  end

  def test_shared_string_date_validates_like_csv
    assert_equal "2025-01-15", loaded_visit_date("2025-01-15")
  end

  def test_inline_string_date_validates_like_csv
    assert_equal "2025-01-15", loaded_visit_date(X.inline("2025-01-15"))
  end

  def test_text_date_follows_the_mapping_format
    mapping = encounters_with_date_format("%m/%d/%Y")
    assert_equal "2025-01-15", loaded_visit_date("01/15/2025", mapping: mapping)
  end

  def test_text_date_not_in_the_mapping_format_rejects
    error = assert_cell_rejected(1, "13/45/2025", "visit_date")
    refute_includes error.message, "13/45/2025"
  end

  def test_text_date_outside_the_year_range_rejects
    assert_cell_rejected(1, "1700-01-01", "visit_date")
  end

  def test_unstyled_number_in_date_column_rejects
    assert_cell_rejected(1, X.number(45_672), "visit_date")
  end

  def test_non_date_number_format_in_date_column_rejects
    assert_cell_rejected(1, X.number(45_672, style: X::STYLE_NUMBER), "visit_date")
  end

  def test_boolean_in_date_column_rejects
    assert_cell_rejected(1, X.boolean(true), "visit_date")
  end

  def test_error_in_date_column_rejects
    assert_cell_rejected(1, X.error("#VALUE!"), "visit_date")
  end

  def test_iso_date_cell_in_date_column_rejects
    assert_cell_rejected(1, X.iso_date("2025-01-15"), "visit_date")
  end

  # --- 7. Cell types ------------------------------------------------------------

  def test_decimal_number_cell_in_exponent_form_is_canonicalised
    rows = parity_cells("labs")
    rows[0][4] = X.number("1E-3")
    value = load_labs(rows).find { |r| Feed.lineage(r)[:row] == 1 }.dig("valueQuantity", "value")
    assert_in_delta 0.001, value, 1e-12
  end

  def test_decimal_number_cell_integer_stays_integer
    value = load_labs(parity_cells("labs")).find { |r| Feed.lineage(r)[:row] == 2 }.dig("valueQuantity", "value")
    assert_equal 140, value
    assert_kind_of Integer, value
  end

  def test_decimal_number_cell_over_15_digits_rejects
    assert_lab_cell_rejected(X.number("1234567890123456"), "result_value")
  end

  def test_decimal_number_cell_exponent_over_15_digits_rejects
    assert_lab_cell_rejected(X.number("1.5E+20"), "result_value")
  end

  def test_decimal_number_cell_zero_rejects_as_lab_result
    error = assert_lab_cell_rejected(X.number(0), "result_value")
    assert_includes error.message, "positive"
  end

  def test_decimal_text_cell_validates_like_csv
    rows = parity_cells("labs")
    rows[0][4] = "7.2"
    value = load_labs(rows).find { |r| Feed.lineage(r)[:row] == 1 }.dig("valueQuantity", "value")
    assert_equal 7.2, value
  end

  def test_decimal_text_cell_not_a_decimal_rejects
    error = assert_lab_cell_rejected("7,2", "result_value")
    assert_includes error.message, "decimal"
  end

  def test_date_styled_number_in_decimal_column_rejects
    assert_lab_cell_rejected(X.date(7), "result_value")
  end

  def test_boolean_in_decimal_column_rejects
    assert_lab_cell_rejected(X.boolean(true), "result_value")
  end

  def test_error_in_decimal_column_rejects
    assert_lab_cell_rejected(X.error("#DIV/0!"), "result_value")
  end

  def test_number_in_patient_text_column_rejects
    assert_cell_rejected(2, X.number(1001), "patient_id")
  end

  def test_number_in_code_text_column_rejects
    assert_cell_rejected(2, X.number(250), "dx_code")
  end

  def test_date_styled_number_in_text_column_rejects
    assert_cell_rejected(1, X.date(45_672), "department_code")
  end

  def test_boolean_in_text_column_rejects
    assert_cell_rejected(3, X.boolean(false), "department_code")
  end

  def test_error_in_text_column_rejects
    assert_cell_rejected(1, X.error, "dx_system")
  end

  # --- 8. Shape -------------------------------------------------------------------

  def test_missing_header_column_rejects
    header = ENCOUNTER_HEADER[0..3]
    rows = three_encounter_rows.map { |row| row[0..3] }
    assert_rejected(rows: [ header, *rows ], column: "dx_system", row: nil)
  end

  def test_duplicated_header_column_rejects
    rows = three_encounter_rows.map { |row| row + [ "pt-0009" ] }
    assert_rejected(rows: [ ENCOUNTER_HEADER + [ "patient_id" ], *rows ], column: "patient_id", row: nil)
  end

  def test_extra_header_column_rejects
    rows = three_encounter_rows.map { |row| row + [ "extra" ] }
    assert_rejected(rows: [ ENCOUNTER_HEADER + [ "extra_col" ], *rows ], column: "extra_col", row: nil)
  end

  def test_missing_cell_inside_the_header_width_is_blank
    error = assert_cell_rejected(2, nil, "department_code")
    assert_includes error.message, "blank"
  end

  def test_empty_shared_string_cell_is_blank
    error = assert_cell_rejected(1, "", "dx_code")
    assert_includes error.message, "blank"
  end

  def test_styled_valueless_cell_inside_the_header_width_is_blank
    error = assert_cell_rejected(1, X.empty, "visit_date")
    assert_includes error.message, "blank"
  end

  def test_edge_whitespace_cell_rejects
    assert_cell_rejected(1, " DEPT-A", "department_code")
  end

  def test_invisible_character_cell_rejects
    assert_cell_rejected(2, "DEPT\u200BB", "department_code")
  end

  def test_undeclared_code_system_rejects_without_echoing_it
    error = assert_cell_rejected(1, "pt-0007", "dx_system")
    refute_includes error.message, "pt-0007"
  end

  def test_duplicate_rows_reject_naming_the_later_row
    rows = three_encounter_rows
    rows[1] = rows[0].dup
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, *rows ], row: 2)
    assert_includes error.message, "duplicate"
  end

  def test_header_without_data_rows_rejects
    error = assert_rejected(rows: [ ENCOUNTER_HEADER ], row: nil)
    assert_includes error.message, "no data rows"
  end

  def test_header_with_only_trailing_empty_rows_has_no_data_rows
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, :empty, :empty ], row: nil)
    assert_includes error.message, "no data rows"
  end

  def test_missing_row_between_data_rows_is_empty
    rows = three_encounter_rows
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, rows[0], nil, rows[1] ], row: 2)
    assert_includes error.message, "row 2 is empty"
  end

  def test_explicit_empty_row_between_data_rows_is_empty
    rows = three_encounter_rows
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, rows[0], rows[1], :empty, rows[2] ], row: 3)
    assert_includes error.message, "row 3 is empty"
  end

  def test_trailing_empty_rows_are_dropped
    rows = [ ENCOUNTER_HEADER, *three_encounter_rows, :empty, [ X.empty, X.empty ], :empty ]
    resources = load_sheets([ X.sheet("Report", rows) ])
    assert_equal 3, resources.count { |r| r["resourceType"] == "Encounter" }
  end

  def test_styled_empty_cells_right_of_the_header_width_are_ignored
    rows = three_encounter_rows.map { |row| row + [ X.empty, X.empty ] }
    resources = load_sheets([ X.sheet("Report", [ ENCOUNTER_HEADER, *rows ]) ])
    assert_equal 3, resources.count { |r| r["resourceType"] == "Encounter" }
  end

  def test_non_empty_cell_right_of_the_header_width_rejects_the_row
    rows = three_encounter_rows
    rows[1] = rows[1] + [ nil, "stray" ]
    error = assert_rejected(rows: [ ENCOUNTER_HEADER, *rows ], row: 2)
    assert_includes error.message, "wrong number of cells"
  end

  private

  # --- loading ----------------------------------------------------------------

  def feed(path, mapping: reference_mapping("encounters"))
    Feed.new(path: path, mapping: mapping, source: SOURCE)
  end

  def workbook_bytes(data_rows, header: ENCOUNTER_HEADER, **options)
    X.workbook(sheets: [ X.sheet("Report", [ header, *data_rows ]) ], **options)
  end

  def load_rows(data_rows, name: "encounters.xlsx", mapping: reference_mapping("encounters"), **options)
    load_sheets([ X.sheet("Report", [ ENCOUNTER_HEADER, *data_rows ]) ], name: name, mapping: mapping, **options)
  end

  def load_sheets(sheets, name: "encounters.xlsx", mapping: reference_mapping("encounters"), **options)
    Dir.mktmpdir do |dir|
      path = File.join(dir, name)
      File.binwrite(path, X.workbook(sheets: sheets, **options))
      Rook::Ingest.load(feed(path, mapping: mapping))
    end
  end

  def load_labs(rows)
    load_sheets([ X.sheet("Report", [ LABS_HEADER, *rows ]) ], name: "labs.xlsx", mapping: reference_mapping("labs"))
  end

  def loaded_visit_date(cell, mapping: reference_mapping("encounters"), **options)
    rows = three_encounter_rows
    rows[0][1] = cell
    resources = load_rows(rows, mapping: mapping, **options)
    encounter = resources.find { |r| r["resourceType"] == "Encounter" && Feed.lineage(r)[:row] == 1 }
    encounter.dig("period", "start")
  end

  # --- rejection assertions ------------------------------------------------------

  # Writes +rows+ (one sheet) or +sheets+, then checks the all-or-nothing
  # contract: each_resource yields nothing and Rook::Ingest.load raises.
  def assert_rejected(rows: nil, sheets: nil, name: "encounters.xlsx", mapping: reference_mapping("encounters"),
                      column: UNSET, row: UNSET, **options)
    sheets ||= [ X.sheet("Report", rows) ]
    Dir.mktmpdir do |dir|
      path = File.join(dir, name)
      File.binwrite(path, X.workbook(sheets: sheets, **options))
      assert_rejected_file(path, mapping: mapping, column: column, row: row)
    end
  end

  def assert_rejected_file(path, mapping:, column: UNSET, row: UNSET, error_class: Rejected)
    yielded = []
    error = assert_raises(error_class) { feed(path, mapping: mapping).each_resource { |r| yielded << r } }
    assert_empty yielded, "a rejected extract must yield nothing"
    assert_raises(error_class) { Rook::Ingest.load(feed(path, mapping: mapping)) }
    assert_equal File.basename(path), error.extract
    unless column == UNSET
      assert_equal column, error.column
      assert_includes error.message, column if column
    end
    unless row == UNSET
      if row.nil?
        assert_nil error.row
      else
        assert_equal row, error.row
        assert_includes error.message, "row #{row}"
      end
    end
    error
  end

  def assert_rejected_path_bytes(name, bytes)
    Dir.mktmpdir do |dir|
      path = File.join(dir, name)
      File.binwrite(path, bytes)
      assert_rejected_file(path, mapping: reference_mapping("encounters"))
    end
  end

  def assert_unreadable_bytes(bytes)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encounters.xlsx")
      File.binwrite(path, bytes)
      error = assert_rejected_file(path, mapping: reference_mapping("encounters"), error_class: Unreadable)
      assert error.message.start_with?("could not read encounters.xlsx"), error.message
      error
    end
  end

  # Replaces one encounter cell (data row +row+, 1-based) and expects the
  # rejection to name that column and row.
  def assert_cell_rejected(row, cell, column)
    rows = three_encounter_rows
    rows[row - 1][ENCOUNTER_HEADER.index(column)] = cell
    assert_rejected(rows: [ ENCOUNTER_HEADER, *rows ], column: column, row: row)
  end

  def assert_lab_cell_rejected(cell, column)
    rows = parity_cells("labs")
    rows[0][LABS_HEADER.index(column)] = cell
    assert_rejected(rows: [ LABS_HEADER, *rows ], name: "labs.xlsx", mapping: reference_mapping("labs"),
                    column: column, row: 1)
  end

  def assert_formula_rejected(rows, column:, row:, mapping: reference_mapping("encounters"),
                              name: "encounters.xlsx", header: ENCOUNTER_HEADER)
    error = assert_rejected(rows: [ header, *rows ], name: name, mapping: mapping, column: column, row: row)
    assert_includes error.message, "formula"
    error
  end

  # --- parity -----------------------------------------------------------------------

  def assert_parity(name)
    csv, xlsx = twin_loads(name)
    refute_empty csv
    assert_equal without_extract(csv), without_extract(xlsx)
    assert(csv.all? { |r| Feed.lineage(r)[:extract] == "#{name}.csv" })
    assert(xlsx.all? { |r| Feed.lineage(r)[:extract] == "#{name}.xlsx" })
  end

  def twin_loads(name)
    mapping = reference_mapping(name)
    Dir.mktmpdir do |dir|
      csv_path = File.join(dir, "#{name}.csv")
      File.write(csv_path, csv_text(mapping.columns, PARITY_ROWS.fetch(name)))
      xlsx_path = File.join(dir, "#{name}.xlsx")
      File.binwrite(xlsx_path, X.workbook(sheets: [ X.sheet("Report", [ mapping.columns, *parity_cells(name) ]) ]))
      [ Rook::Ingest.load(feed(csv_path, mapping: mapping)), Rook::Ingest.load(feed(xlsx_path, mapping: mapping)) ]
    end
  end

  # The PARITY_ROWS text as typed cells: text columns are shared strings,
  # date columns date-styled serials, decimal columns plain numbers.
  def parity_cells(name)
    mapping = reference_mapping(name)
    PARITY_ROWS.fetch(name).map do |values|
      mapping.columns.zip(values).map do |column, text|
        case mapping.column_type(column)
        when "date" then X.date(serial(text))
        when "decimal" then X.number(text)
        else text
        end
      end
    end
  end

  def three_encounter_rows
    parity_cells("encounters")
  end

  def without_extract(resources)
    resources.map do |resource|
      copy = Marshal.load(Marshal.dump(resource))
      copy.dig("meta", "extension").each do |extension|
        next unless extension["url"] == LINEAGE_URL

        extension["extension"].each { |nested| nested["valueString"] = "<extract>" if nested["url"] == "extract" }
      end
      copy
    end
  end

  def csv_text(header, rows)
    CSV.generate { |out| [ header, *rows ].each { |row| out << row } }
  end

  def single_cell_rows_sheet(count)
    header = X.row_xml(ENCOUNTER_HEADER.map { |name| X.inline(name) }, 1, [])
    body = (2..(count + 1)).map { |r| %(<row r="#{r}"><c r="A#{r}" t="inlineStr"><is><t>x</t></is></c></row>) }.join
    X.sheet("Report", [], xml: X.worksheet_xml(header + body))
  end

  def serial(iso)
    X.serial_for(Date.iso8601(iso))
  end

  # --- mappings -----------------------------------------------------------------------

  def reference_mapping(name)
    @reference_mappings ||= {}
    @reference_mappings[name] ||= Rook::Ingest::ReportMapping.load(File.join(MAPPINGS_DIR, "#{name}.yml"))
  end

  def mapping_hash(name)
    YAML.safe_load(File.read(File.join(MAPPINGS_DIR, "#{name}.yml")), permitted_classes: [], aliases: false)
  end

  def mapping_with(name, extra)
    Rook::Ingest::ReportMapping.new(mapping_hash(name).merge(extra))
  end

  def encounters_with_date_format(format)
    data = mapping_hash("encounters")
    data["columns"].find { |column| column["name"] == "visit_date" }["format"] = format
    Rook::Ingest::ReportMapping.new(data)
  end
end
