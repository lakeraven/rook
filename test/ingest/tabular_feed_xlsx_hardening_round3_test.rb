# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "timeout"
require "tmpdir"
require_relative "../support/xlsx_builder"

# Hardening rules for .xlsx report extracts (#194, round 3). The sheet part is
# found only through the relationships-namespace id; nothing but real rows and
# cells at their proper depth (and no markup-compatibility element) may sit
# inside sheetData; parse work is bounded by an element count; duplicate zip
# entries, cell references naming another row and vbaProject relationships are
# refused; a custom numFmt that redefines a built-in id is judged by its
# formatCode. Synthetic rows only.
class Rook::Ingest::TabularFeedXlsxHardeningRound3Test < Minitest::Test
  X = XlsxBuilder
  Feed = Rook::Ingest::TabularFeed
  Rejected = Rook::Ingest::ExtractRejectedError
  Unreadable = Rook::Ingest::ExtractUnreadableError
  MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)
  SOURCE = Rook::SourceDescriptor.new(id: "xlsx-hardening-r3", platform: :epic, channel: :report_extract)
  ENCOUNTER_HEADER = %w[patient_id visit_date department_code dx_code dx_system].freeze
  UNSET = Object.new.freeze
  FOREIGN_NS = "urn:x-synthetic-foreign"
  MC_NS = "http://schemas.openxmlformats.org/markup-compatibility/2006"
  VBA_REL = "http://schemas.microsoft.com/office/2006/relationships/vbaProject"
  SHEET1 = "xl/worksheets/sheet1.xml"

  ENCOUNTER_ROWS = [
    [ "pt-0001", "2025-01-15", "DEPT-A", "E11.9", "ICD-10-CM" ],
    [ "pt-0002", "2025-02-20", "DEPT-B", "I10", "ICD-10-CM" ],
    [ "pt-0003", "2025-03-10", "DEPT-C", "J06.9", "ICD-10-CM" ]
  ].freeze

  MAX_XML_ELEMENTS = 4_000_000
  ELEMENT_BOUND_SECONDS = 30

  # --- 1. The sheet's relationship id comes only from the r: namespace ---------------

  def test_plain_id_attribute_does_not_redirect_the_sheet
    sheets = report_and_scratch
    xml = X.workbook_xml(sheets, nil).sub(%(r:id="rId1"/>), %(r:id="rId1" id="rId2"/>))
    assert_visible_sheet_only(sheets, xml)
  end

  def test_plain_id_attribute_written_first_does_not_redirect_the_sheet
    sheets = report_and_scratch
    xml = X.workbook_xml(sheets, nil).sub(%(r:id="rId1"/>), %(id="rId2" r:id="rId1"/>))
    assert_visible_sheet_only(sheets, xml)
  end

  def test_foreign_namespace_id_attribute_does_not_redirect_the_sheet
    sheets = report_and_scratch
    xml = X.workbook_xml(sheets, nil)
           .sub("xmlns:r=", %(xmlns:q="#{FOREIGN_NS}" xmlns:r=))
           .sub(%(r:id="rId1"/>), %(r:id="rId1" q:id="rId2"/>))
    assert_visible_sheet_only(sheets, xml)
  end

  def test_sheet_with_only_a_plain_id_attribute_is_unreadable
    sheets = [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]) ]
    xml = X.workbook_xml(sheets, nil).sub(%(r:id="rId1"), %(id="rId1"))
    refute_includes xml, "r:id"
    assert_unreadable(X.workbook(sheets: sheets, replace: { "xl/workbook.xml" => xml }))
  end

  def test_sheet_with_only_a_foreign_namespace_id_attribute_is_unreadable
    sheets = [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]) ]
    xml = X.workbook_xml(sheets, nil)
           .sub("xmlns:r=", %(xmlns:q="#{FOREIGN_NS}" xmlns:r=))
           .sub(%(r:id="rId1"), %(q:id="rId1"))
    assert_unreadable(X.workbook(sheets: sheets, replace: { "xl/workbook.xml" => xml }))
  end

  # --- 2. Depth inside sheetData; no markup-compatibility element ---------------------

  def test_row_two_wrappers_deep_in_sheet_data_is_unreadable
    deep = %(<x:w xmlns:x="#{FOREIGN_NS}"><x:y>#{smuggled_row(5)}</x:y></x:w>)
    assert_unreadable(sheet_edit(encounter_cells) { |xml| xml.sub("</sheetData>", "#{deep}</sheetData>") })
  end

  def test_row_inside_alternate_content_fallback_is_unreadable
    alternate = %(<mc:AlternateContent xmlns:mc="#{MC_NS}" xmlns:x14="#{FOREIGN_NS}">) +
                %(<mc:Choice Requires="x14"><x14:dummy/></mc:Choice>) +
                %(<mc:Fallback>#{smuggled_row(5)}</mc:Fallback></mc:AlternateContent>)
    assert_unreadable(sheet_edit(encounter_cells) { |xml| xml.sub("</sheetData>", "#{alternate}</sheetData>") })
  end

  def test_empty_alternate_content_between_rows_is_unreadable
    alternate = %(<mc:AlternateContent xmlns:mc="#{MC_NS}"/>)
    assert_unreadable(sheet_edit(encounter_cells) { |xml| xml.sub(%(<row r="3">), "#{alternate}<row r=\"3\">") })
  end

  def test_formula_in_alternate_content_fallback_inside_a_date_cell_is_unreadable
    alternate = %(<mc:AlternateContent xmlns:mc="#{MC_NS}" xmlns:x14="#{FOREIGN_NS}">) +
                %(<mc:Choice Requires="x14"><x14:dummy/></mc:Choice>) +
                %(<mc:Fallback><f>TODAY()</f></mc:Fallback></mc:AlternateContent>)
    bytes = sheet_edit(encounter_cells) do |xml|
      xml.sub(%r{<c r="B2" s="(\d+)"><v>(\d+)</v></c>}) { %(<c r="B2" s="#{$1}">#{alternate}<v>#{$2}</v></c>) }
    end
    assert_includes X::Zip.read(bytes, SHEET1), "<mc:Fallback><f>TODAY()</f></mc:Fallback>"
    assert_unreadable(bytes)
  end

  def test_formula_wrapped_in_a_foreign_element_inside_a_cell_is_unreadable
    bytes = sheet_edit(encounter_cells) do |xml|
      xml.sub(%r{<c r="B2" s="(\d+)"><v>(\d+)</v></c>}) do
        %(<c r="B2" s="#{$1}"><x:w xmlns:x="#{FOREIGN_NS}"><f>TODAY()</f></x:w><v>#{$2}</v></c>)
      end
    end
    assert_unreadable(bytes)
  end

  def test_cell_wrapped_in_foreign_elements_inside_a_row_is_unreadable
    wrapped = %(<x:w xmlns:x="#{FOREIGN_NS}"><x:y><c r="F2" t="inlineStr"><is><t>pt-0009</t></is></c></x:y></x:w>)
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub(%r{(<row r="2">.*?)</row>}m) { "#{$1}#{wrapped}</row>" } }
    assert_unreadable(bytes)
  end

  # --- 3. Bounded parse work --------------------------------------------------------------

  def test_max_xml_elements_constant
    assert_equal MAX_XML_ELEMENTS, Feed::XLSX_MAX_XML_ELEMENTS
  end

  # The only slow test in this file: ~20 MB of shared-string XML, under the
  # 64 MiB expanded-byte bound, that compresses to a few kilobytes.
  def test_shared_strings_over_the_element_bound_reject_quickly
    shared = %(#{X.xml_declaration}<sst xmlns="#{X::MAIN_NS}">#{'<si/>' * (MAX_XML_ELEMENTS + 1)}</sst>)
    assert_operator shared.bytesize, :<, Feed::XLSX_MAX_EXPANDED_BYTES
    rows = [ ENCOUNTER_HEADER.map { |name| X.inline(name) }, *encounter_cells.map { |row| inline_row(row) } ]
    bytes = X.workbook(sheets: [ X.sheet("Report", rows) ], replace: { "xl/sharedStrings.xml" => shared })
    assert_operator bytes.bytesize, :<, 1024 * 1024

    with_file(bytes) do |path|
      error, elapsed = bounded_load(path, ELEMENT_BOUND_SECONDS)
      assert_kind_of Rejected, error
      assert_includes error.message, MAX_XML_ELEMENTS.to_s
      assert_operator elapsed, :<, ELEMENT_BOUND_SECONDS, "load took #{elapsed.round(2)} s"
    end
  end

  # --- 4. Duplicate zip entry names ------------------------------------------------------

  def test_duplicate_sheet_entry_after_the_real_one_is_unreadable
    bytes = with_duplicate_sheet(smuggled_first: false)
    assert_equal 2, X::Zip.entries(bytes).count { |entry| entry[:name] == SHEET1 }
    assert_unreadable(bytes)
  end

  def test_duplicate_sheet_entry_before_the_real_one_is_unreadable
    bytes = with_duplicate_sheet(smuggled_first: true)
    assert_equal 2, X::Zip.entries(bytes).count { |entry| entry[:name] == SHEET1 }
    assert_unreadable(bytes)
  end

  # --- 5. A cell reference names its own row ---------------------------------------------

  def test_cell_reference_naming_another_row_is_unreadable
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub(%(<c r="A2"), %(<c r="A99")) }
    assert_includes X::Zip.read(bytes, SHEET1), %(<row r="2"><c r="A99")
    assert_unreadable(bytes)
  end

  def test_later_cell_reference_naming_the_next_row_is_unreadable
    bytes = sheet_edit(encounter_cells) { |xml| xml.sub(%(<c r="C2"), %(<c r="C3")) }
    assert_unreadable(bytes)
  end

  # --- 6. vbaProject relationships ------------------------------------------------------

  def test_vba_project_relationship_to_an_innocuous_part_rejects
    error = assert_rejected_bytes(vba_relationship_workbook(VBA_REL, extra: { "xl/media/image1.png" => "synthetic" }))
    assert_includes error.message, "macro"
  end

  def test_vba_project_relationship_to_a_missing_part_rejects
    error = assert_rejected_bytes(vba_relationship_workbook(VBA_REL))
    assert_includes error.message, "macro"
  end

  def test_vba_project_relationship_type_spelled_with_a_character_reference_rejects
    spelled = VBA_REL.sub("vbaProject", "vba&#80;roject")
    error = assert_rejected_bytes(vba_relationship_workbook(spelled, extra: { "xl/media/image1.png" => "synthetic" }))
    assert_includes error.message, "macro"
  end

  # --- 7. A redefined built-in numFmt id is judged by its formatCode ---------------------

  def test_builtin_date_id_redefined_as_a_number_format_rejects_in_a_date_column
    styles = styles_with_formats([ [ 164, X::CUSTOM_DATE_FORMAT ], [ 14, "0.00" ] ])
    assert_rejected_bytes(encounter_workbook(replace: { "xl/styles.xml" => styles }), column: "visit_date", row: 1)
  end

  def test_builtin_number_id_redefined_as_a_date_format_is_a_date
    styles = styles_with_formats([ [ 164, X::CUSTOM_DATE_FORMAT ], [ 2, "yyyy-mm-dd" ] ])
    rows = encounter_cells.map { |row| row.dup.tap { |cells| cells[1] = X.date(cells[1].value, style: X::STYLE_NUMBER) } }
    resources = load_bytes(X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER, *rows ]) ],
                                      replace: { "xl/styles.xml" => styles }))
    starts = resources.select { |r| r["resourceType"] == "Encounter" }.sort_by { |r| Feed.lineage(r)[:row] }
                      .map { |r| r.dig("period", "start") }
    assert_equal ENCOUNTER_ROWS.map { |row| row[1] }, starts
  end

  private

  # --- workbooks ------------------------------------------------------------------------

  def encounter_cells
    ENCOUNTER_ROWS.map do |patient, date, *rest|
      [ patient, X.date(X.serial_for(Date.iso8601(date))), *rest ]
    end
  end

  def inline_row(row)
    row.map { |cell| cell.is_a?(String) ? X.inline(cell) : cell }
  end

  def encounter_workbook(**options)
    X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]) ], **options)
  end

  # A visible "Report" sheet with the real rows and a veryHidden "Scratch"
  # sheet holding a synthetic patient that must never load.
  def report_and_scratch
    [
      X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]),
      X.sheet("Scratch", [ ENCOUNTER_HEADER, [ "pt-0009", X.date(45_672), "DEPT-Z", "I10", "ICD-10-CM" ] ])
    ]
  end

  def assert_visible_sheet_only(sheets, workbook_xml)
    xml = workbook_xml.sub(%(<sheet name="Scratch"), %(<sheet name="Scratch" state="veryHidden"))
    resources = load_bytes(X.workbook(sheets: sheets, replace: { "xl/workbook.xml" => xml }))
    assert_equal [ 1, 2, 3 ], encounter_rows_loaded(resources)
    refute(resources.any? { |r| r.to_s.include?("pt-0009") }, "the hidden sheet's patient must not load")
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
  def smuggled_row(row)
    %(<row r="#{row}">) +
      %(<c r="A#{row}" t="inlineStr"><is><t>pt-0009</t></is></c>) +
      %(<c r="B#{row}" s="#{X::STYLE_DATE}"><v>45672</v></c>) +
      %(<c r="C#{row}" t="inlineStr"><is><t>DEPT-Z</t></is></c>) +
      %(<c r="D#{row}" t="inlineStr"><is><t>I10</t></is></c>) +
      %(<c r="E#{row}" t="inlineStr"><is><t>ICD-10-CM</t></is></c></row>)
  end

  # The encounters workbook with a second xl/worksheets/sheet1.xml entry
  # (inline strings only) holding a synthetic patient, before or after the
  # real one.
  def with_duplicate_sheet(smuggled_first:)
    rows = [ ENCOUNTER_HEADER.map { |name| X.inline(name) }, *encounter_cells.map { |row| inline_row(row) } ]
    base = X.workbook(sheets: [ X.sheet("Report", rows) ])
    smuggled = X.worksheet_xml(X.row_xml(ENCOUNTER_HEADER.map { |name| X.inline(name) }, 1, []) + smuggled_row(2))
    entries = X::Zip.entries(base).flat_map do |entry|
      real = { name: entry[:name], data: X::Zip.read(base, entry[:name]) }
      next [ real ] unless entry[:name] == SHEET1

      extra = { name: SHEET1, data: smuggled }
      smuggled_first ? [ extra, real ] : [ real, extra ]
    end
    X::Zip.build(entries)
  end

  def vba_relationship_workbook(type, extra: {})
    sheets = [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]) ]
    relationship = %(<Relationship Id="rId9" Type="#{type}" Target="media/image1.png"/>)
    rels = X.workbook_rels_xml(sheets).sub("</Relationships>", "#{relationship}</Relationships>")
    bytes = X.workbook(sheets: sheets, extra_entries: extra, replace: { "xl/_rels/workbook.xml.rels" => rels })
    types = X::Zip.read(bytes, "[Content_Types].xml")
    refute_match(/vba|macro|image1/i, types)
    bytes
  end

  # The builder's styles with +formats+ ([id, formatCode] pairs) as numFmts.
  def styles_with_formats(formats)
    num_fmts = formats.map { |id, code| %(<numFmt numFmtId="#{id}" formatCode="#{X.escape(code)}"/>) }.join
    X.styles_xml.sub(%r{<numFmts count="1">.*?</numFmts>}m, %(<numFmts count="#{formats.size}">#{num_fmts}</numFmts>))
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

  # --- mappings ---------------------------------------------------------------------------------

  def reference_mapping(name)
    @reference_mappings ||= {}
    @reference_mappings[name] ||= Rook::Ingest::ReportMapping.load(File.join(MAPPINGS_DIR, "#{name}.yml"))
  end
end
