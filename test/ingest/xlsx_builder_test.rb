# frozen_string_literal: true

require "test_helper"
require "date"
require "open3"
require "rexml/document"
require "tmpdir"
require_relative "../support/xlsx_builder"

# The test-only xlsx writer the Excel extract tests rely on (#194). These
# checks need no loader support: they prove the fixtures are what the loader
# tests say they are, so a loader test fails for the loader, not the helper.
class XlsxBuilderTest < Minitest::Test
  X = XlsxBuilder
  STANDARD_PARTS = [
    "[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/_rels/workbook.xml.rels",
    "xl/styles.xml", "xl/sharedStrings.xml"
  ].freeze

  def test_writes_every_standard_part_and_each_sheet
    names = X::Zip.entries(sample).map { |entry| entry[:name] }
    assert_equal STANDARD_PARTS + %w[xl/worksheets/sheet1.xml xl/worksheets/sheet2.xml], names
  end

  def test_every_xml_part_is_well_formed
    bytes = sample
    X::Zip.entries(bytes).each do |entry|
      xml = X::Zip.read(bytes, entry[:name])
      REXML::Document.new(xml.force_encoding(Encoding::UTF_8))
      assert xml.start_with?("<?xml"), "#{entry[:name]} has an XML declaration"
    end
  end

  def test_declared_sizes_match_real_sizes_and_crcs_by_default
    bytes = sample
    X::Zip.entries(bytes).each do |entry|
      data = X::Zip.read(bytes, entry[:name])
      assert_equal data.bytesize, entry[:declared_size], entry[:name]
      assert_equal data.bytesize, entry[:local_declared_size], entry[:name]
      assert_equal Zlib.crc32(data), entry[:crc], entry[:name]
      assert_equal 8, entry[:method]
    end
  end

  def test_passes_unzip_integrity_check_when_unzip_is_available
    skip "unzip not installed" unless system("unzip -v > /dev/null 2>&1")

    Dir.mktmpdir do |dir|
      path = File.join(dir, "sample.xlsx")
      File.binwrite(path, sample)
      output, status = Open3.capture2e("unzip", "-t", path)
      assert status.success?, output
      assert_includes output, "No errors detected"
    end
  end

  def test_workbook_lists_sheets_in_given_order_with_chosen_parts
    bytes = X.workbook(sheets: [ X.sheet("Report", [ [ "a" ] ], part: 2), X.sheet("Notes", [ [ "b" ] ], part: 1) ])
    workbook = REXML::Document.new(X::Zip.read(bytes, "xl/workbook.xml"))
    assert_equal %w[Report Notes], REXML::XPath.match(workbook, "//sheet").map { |node| node.attributes["name"] }

    rels = REXML::Document.new(X::Zip.read(bytes, "xl/_rels/workbook.xml.rels"))
    targets = REXML::XPath.match(rels, "//Relationship").to_h { |node| [ node.attributes["Id"], node.attributes["Target"] ] }
    assert_equal "worksheets/sheet2.xml", targets.fetch("rId1")
    assert_equal "worksheets/sheet1.xml", targets.fetch("rId2")
    assert_includes X::Zip.read(bytes, "xl/worksheets/sheet2.xml"), "<v>0</v>"
  end

  def test_shared_strings_hold_each_text_once_and_cells_index_them
    bytes = X.workbook(sheets: [ X.sheet("S", [ %w[alpha beta], %w[alpha gamma] ]) ])
    sst = REXML::Document.new(X::Zip.read(bytes, "xl/sharedStrings.xml"))
    assert_equal %w[alpha beta gamma], REXML::XPath.match(sst, "//si/t").map(&:text)
    sheet = X::Zip.read(bytes, "xl/worksheets/sheet1.xml")
    assert_includes sheet, %(<c r="A2" t="s"><v>0</v></c>)
    assert_includes sheet, %(<c r="B2" t="s"><v>2</v></c>)
  end

  def test_cell_kinds_render_their_xml
    rows = [
      [ X.inline("pt-0001"), X.number("1E-3"), X.date(45_672), X.date(45_672, style: X::STYLE_DATE_CUSTOM),
        X.boolean(true), X.error, X.iso_date("2025-01-15"), X.empty ]
    ]
    sheet = X::Zip.read(X.workbook(sheets: [ X.sheet("S", rows) ]), "xl/worksheets/sheet1.xml")
    assert_includes sheet, %(<c r="A1" t="inlineStr"><is><t xml:space="preserve">pt-0001</t></is></c>)
    assert_includes sheet, %(<c r="B1"><v>1E-3</v></c>)
    assert_includes sheet, %(<c r="C1" s="1"><v>45672</v></c>)
    assert_includes sheet, %(<c r="D1" s="2"><v>45672</v></c>)
    assert_includes sheet, %(<c r="E1" t="b"><v>1</v></c>)
    assert_includes sheet, %(<c r="F1" t="e"><v>#N/A</v></c>)
    assert_includes sheet, %(<c r="G1" t="d"><v>2025-01-15</v></c>)
    assert_includes sheet, %(<c r="H1" s="1"/>)
  end

  def test_formula_cells_carry_an_f_element_in_every_mode
    rows = [
      [ X.formula("TODAY()", cached: 45_672, style: X::STYLE_DATE),
        X.formula("A1", cached: 1, mode: :shared_master),
        X.formula(cached: 1, mode: :shared_child),
        X.formula("A1:A2", cached: 2, mode: :array),
        X.formula("A1&\"x\"", type: "str"),
        X.formula("B1") ]
    ]
    sheet = X::Zip.read(X.workbook(sheets: [ X.sheet("S", rows) ]), "xl/worksheets/sheet1.xml")
    assert_includes sheet, %(<c r="A1" s="1"><f>TODAY()</f><v>45672</v></c>)
    assert_includes sheet, %(<c r="B1"><f t="shared" ref="B1" si="0">A1</f><v>1</v></c>)
    assert_includes sheet, %(<c r="C1"><f t="shared" si="0"/><v>1</v></c>)
    assert_includes sheet, %(<c r="D1"><f t="array" ref="D1">A1:A2</f><v>2</v></c>)
    assert_includes sheet, %(<c r="E1" t="str"><f>A1&amp;&quot;x&quot;</f></c>)
    assert_includes sheet, %(<c r="F1"><f>B1</f></c>)
  end

  def test_rows_keep_gaps_for_omitted_cells_and_rows
    rows = [ %w[a b c], [ "x", nil, "z" ], nil, :empty ]
    sheet = X::Zip.read(X.workbook(sheets: [ X.sheet("S", rows) ]), "xl/worksheets/sheet1.xml")
    assert_includes sheet, %(<row r="2"><c r="A2" t="s"><v>3</v></c><c r="C2" t="s"><v>4</v></c></row>)
    refute_includes sheet, %(<row r="3")
    assert_includes sheet, %(<row r="4"/>)
  end

  def test_styles_declare_date_and_non_date_number_formats
    styles = REXML::Document.new(X::Zip.read(sample, "xl/styles.xml"))
    xfs = REXML::XPath.match(styles, "//cellXfs/xf").map { |node| node.attributes["numFmtId"] }
    assert_equal %w[0 14 164 2 22], xfs
    custom = REXML::XPath.first(styles, "//numFmt")
    assert_equal "164", custom.attributes["numFmtId"]
    assert_equal "yyyy-mm-dd", custom.attributes["formatCode"]
  end

  def test_date1904_flag_is_written_only_when_asked
    refute_includes X::Zip.read(sample, "xl/workbook.xml"), "workbookPr"
    flagged = X.workbook(sheets: [ X.sheet("S", [ [ "a" ] ]) ], date1904: "true")
    assert_includes X::Zip.read(flagged, "xl/workbook.xml"), %(<workbookPr date1904="true"/>)
  end

  def test_serials_follow_both_date_systems
    assert_equal 45_672, X.serial_for(Date.new(2025, 1, 15))
    assert_equal 61, X.serial_for(Date.new(1900, 3, 1))
    assert_equal 44_210, X.serial_for(Date.new(2025, 1, 15), date1904: true)
    assert_equal 0, X.serial_for(Date.new(1904, 1, 1), date1904: true)
  end

  def test_macro_parts_and_content_type_are_written_on_request
    bytes = X.workbook(
      sheets: [ X.sheet("S", [ [ "a" ] ]) ],
      macro_enabled: true,
      extra_entries: { "xl/vbaProject.bin" => "VBA", "xl/macrosheets/sheet1.xml" => X.worksheet_xml("") }
    )
    names = X::Zip.entries(bytes).map { |entry| entry[:name] }
    assert_includes names, "xl/vbaProject.bin"
    assert_includes names, "xl/macrosheets/sheet1.xml"
    types = X::Zip.read(bytes, "[Content_Types].xml")
    assert_includes types, X::MACRO_WORKBOOK_TYPE
    assert_includes types, "macroEnabled"
    refute_includes X::Zip.read(sample, "[Content_Types].xml"), "macroEnabled"
  end

  def test_forged_sizes_lie_in_local_and_central_headers
    big = X.worksheet_xml("<!--#{'a' * 2_000_000}-->")
    bytes = X.workbook(sheets: [ X.sheet("S", [], xml: big) ], declared_sizes: { "xl/worksheets/sheet1.xml" => 512 })
    entry = X::Zip.entries(bytes).find { |candidate| candidate[:name] == "xl/worksheets/sheet1.xml" }
    assert_equal 512, entry[:declared_size]
    assert_equal 512, entry[:local_declared_size]
    assert_operator entry[:compressed_size], :<, 100_000
    assert_equal big.bytesize, X::Zip.read(bytes, "xl/worksheets/sheet1.xml").bytesize
  end

  def test_omit_and_replace_change_the_parts
    bytes = X.workbook(sheets: [ X.sheet("S", [ [ "a" ] ]) ], omit: [ "xl/workbook.xml" ],
                       replace: { "xl/worksheets/sheet1.xml" => "<worksheet><sheetData>" })
    names = X::Zip.entries(bytes).map { |entry| entry[:name] }
    refute_includes names, "xl/workbook.xml"
    assert_equal "<worksheet><sheetData>", X::Zip.read(bytes, "xl/worksheets/sheet1.xml")
  end

  def test_column_letters
    assert_equal %w[A Z AA AZ BA], [ 0, 25, 26, 51, 52 ].map { |index| X.column_letters(index) }
  end

  private

  def sample
    X.workbook(
      sheets: [
        X.sheet("Report", [ %w[patient_id visit_date], [ "pt-0001", X.date(45_672) ] ]),
        X.sheet("Notes", [ [ "synthetic" ] ])
      ]
    )
  end
end
