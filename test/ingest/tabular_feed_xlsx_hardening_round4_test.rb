# frozen_string_literal: true

require "test_helper"
require "date"
require "open3"
require "rbconfig"
require "rook/ingest/report_mapping"
require "rook/ingest/tabular_feed"
require "timeout"
require "tmpdir"
require "zlib"
require_relative "../support/xlsx_builder"

# Hardening rules for .xlsx report extracts (#194, round 4). Namespace
# declarations cost linear work; the main workbook part is found through the
# package relationships; every entry's CRC-32 is checked; shared strings do not
# each cost a fresh object; Excel _xHHHH_ escapes are decoded before the text
# is validated; and crafted-structure differentials (duplicate relationship
# Ids, sheet names or case-folded entry names, foreign-namespace shared
# strings) are unreadable. Synthetic rows only.
class Rook::Ingest::TabularFeedXlsxHardeningRound4Test < Minitest::Test
  X = XlsxBuilder
  Feed = Rook::Ingest::TabularFeed
  Rejected = Rook::Ingest::ExtractRejectedError
  Unreadable = Rook::Ingest::ExtractUnreadableError
  LIB_DIR = File.expand_path("../../lib", __dir__)
  MAPPINGS_DIR = File.expand_path("../../etc/report_mappings", __dir__)
  SOURCE = Rook::SourceDescriptor.new(id: "xlsx-hardening-r4", platform: :epic, channel: :report_extract)
  ENCOUNTER_HEADER = %w[patient_id visit_date department_code dx_code dx_system].freeze
  UNSET = Object.new.freeze
  FOREIGN_NS = "urn:x-synthetic-foreign"
  CORE_PROPERTIES_REL = "http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties"
  SHEET1 = "xl/worksheets/sheet1.xml"

  ENCOUNTER_ROWS = [
    [ "pt-0001", "2025-01-15", "DEPT-A", "E11.9", "ICD-10-CM" ],
    [ "pt-0002", "2025-02-20", "DEPT-B", "I10", "ICD-10-CM" ],
    [ "pt-0003", "2025-03-10", "DEPT-C", "J06.9", "ICD-10-CM" ]
  ].freeze

  NAMESPACE_PREFIXES = 20_000
  NAMESPACE_CHILDREN = 100_000
  NAMESPACE_SECONDS = 3

  SHARED_STRING_ITEMS = 3_000_000
  SHARED_STRING_RSS_MIB = 200
  SHARED_STRING_SECONDS = 20

  # --- 1. Namespace declarations cost linear work -------------------------------------

  # Today every element re-reads the root's 20 000 declarations, so the load
  # costs prefixes x elements; a linear reader finishes in well under a second.
  def test_many_namespace_declarations_with_many_elements_load_quickly
    sheets = [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]) ]
    declarations = (1..NAMESPACE_PREFIXES).map { |i| %( xmlns:a#{i}="urn:x") }.join
    xml = X.workbook_xml(sheets, nil)
           .sub("xmlns:r=", "#{declarations} xmlns:r=")
           .sub("<sheets>", "<z>#{'<y/>' * NAMESPACE_CHILDREN}</z><sheets>")
    bytes = X.workbook(sheets: sheets, replace: { "xl/workbook.xml" => xml })

    with_file(bytes) do |path|
      _error, elapsed = bounded_load(path, NAMESPACE_SECONDS)
      assert_operator elapsed, :<, NAMESPACE_SECONDS, "load took #{elapsed.round(2)} s"
    end
  end

  # --- 2. The main part comes from _rels/.rels ----------------------------------------

  def test_office_document_relationship_names_the_workbook_part_over_a_decoy
    resources = load_bytes(renamed_workbook_package(decoy_workbook: true, decoy_rels: true))
    assert_equal [ 1, 2, 3 ], encounter_rows_loaded(resources)
    refute(resources.any? { |r| r.to_s.include?("pt-0009") }, "the decoy workbook's patient must not load")
  end

  def test_workbook_relationships_come_from_the_main_parts_own_rels_part
    resources = load_bytes(renamed_workbook_package(decoy_workbook: false, decoy_rels: true))
    assert_equal [ 1, 2, 3 ], encounter_rows_loaded(resources)
    refute(resources.any? { |r| r.to_s.include?("pt-0009") }, "the decoy relationships' sheet must not load")
  end

  def test_package_without_root_relationships_is_unreadable
    assert_unreadable(encounter_workbook(omit: [ "_rels/.rels" ]))
  end

  def test_package_without_an_office_document_relationship_is_unreadable
    rels = root_rels([ [ "rId1", CORE_PROPERTIES_REL, "docProps/core.xml" ] ])
    assert_unreadable(encounter_workbook(replace: { "_rels/.rels" => rels }))
  end

  def test_package_with_two_office_document_relationships_to_one_part_is_unreadable
    rels = root_rels([ [ "rId1", X::OFFICE_DOC_REL, "xl/workbook.xml" ], [ "rId2", X::OFFICE_DOC_REL, "xl/workbook.xml" ] ])
    assert_unreadable(encounter_workbook(replace: { "_rels/.rels" => rels }))
  end

  def test_package_with_two_office_document_relationships_to_two_parts_is_unreadable
    bytes = renamed_workbook_package(decoy_workbook: true, decoy_rels: true) do |rels|
      rels.sub("</Relationships>",
               %(<Relationship Id="rId2" Type="#{X::OFFICE_DOC_REL}" Target="xl/workbook.xml"/></Relationships>))
    end
    assert_unreadable(bytes)
  end

  # --- 3. CRC-32 is verified while inflating ----------------------------------------------

  def test_stored_entry_whose_data_does_not_match_its_crc_is_unreadable
    bytes = rebuilt_with_inline_sheet(store: true) do |name, data|
      next {} unless name == SHEET1

      assert_equal 1, data.scan("pt-0001").size
      { data: data.sub("pt-0001", "pt-0009"), crc: Zlib.crc32(data) }
    end
    sheet = X::Zip.entries(bytes).find { |entry| entry[:name] == SHEET1 }
    assert_equal 0, sheet[:method]
    assert_includes X::Zip.read(bytes, SHEET1), "pt-0009"
    assert_unreadable(bytes)
  end

  def test_deflated_entry_whose_data_does_not_match_its_crc_is_unreadable
    bytes = rebuilt_with_inline_sheet(store: false) do |name, data|
      name == SHEET1 ? { crc: Zlib.crc32(data) ^ 0x5a5a5a5a } : {}
    end
    sheet = X::Zip.entries(bytes).find { |entry| entry[:name] == SHEET1 }
    assert_equal 8, sheet[:method]
    refute_equal Zlib.crc32(X::Zip.read(bytes, SHEET1)), sheet[:crc]
    assert_unreadable(bytes)
  end

  def test_deflated_shared_strings_whose_crc_does_not_match_are_unreadable
    base = encounter_workbook
    entries = X::Zip.entries(base).map do |entry|
      data = X::Zip.read(base, entry[:name])
      forged = entry[:name] == "xl/sharedStrings.xml" ? { crc: Zlib.crc32(data) ^ 1 } : {}
      { name: entry[:name], data: data }.merge(forged)
    end
    assert_unreadable(X::Zip.build(entries))
  end

  # --- 4. Shared strings do not each cost a fresh object ----------------------------------

  # Measured in a child process so memory this test process already holds
  # cannot hide the growth.
  def test_millions_of_empty_shared_strings_load_within_a_memory_bound
    skip "needs /proc/self/status" unless File.readable?("/proc/self/status")

    shared = %(#{X.xml_declaration}<sst xmlns="#{X::MAIN_NS}">#{'<si/>' * SHARED_STRING_ITEMS}</sst>)
    assert_operator shared.bytesize, :<, Feed::XLSX_MAX_EXPANDED_BYTES
    rows = [ ENCOUNTER_HEADER.map { |name| X.inline(name) }, *encounter_cells.map { |row| inline_row(row) } ]
    bytes = X.workbook(sheets: [ X.sheet("Report", rows) ], replace: { "xl/sharedStrings.xml" => shared })

    with_file(bytes) do |path|
      count, growth_kib, elapsed = child_load(path, SHARED_STRING_SECONDS * 3)
      assert_equal 6, count, "the three encounter rows load"
      assert_operator growth_kib / 1024.0, :<, SHARED_STRING_RSS_MIB,
                      "peak RSS grew by #{(growth_kib / 1024.0).round} MiB"
      assert_operator elapsed, :<, SHARED_STRING_SECONDS, "load took #{elapsed.round(2)} s"
    end
  end

  # --- 5. Excel _xHHHH_ escapes are decoded before validation -----------------------------

  def test_escaped_hyphen_in_a_shared_string_loads_as_the_hyphen
    rows = encounter_cells
    rows[0][2] = "DEPT_x002D_A"
    assert_equal resource_ids(load_bytes(encounter_workbook)), resource_ids(load_bytes(rows_workbook(rows)))
  end

  def test_escaped_hyphen_in_an_inline_string_loads_as_the_hyphen
    rows = encounter_cells.map { |row| inline_row(row) }
    rows[0][2] = X.inline("DEPT_x002D_A")
    assert_equal resource_ids(load_bytes(encounter_workbook)), resource_ids(load_bytes(rows_workbook(rows)))
  end

  def test_escaped_text_in_a_shared_patient_id_is_decoded
    rows = encounter_cells
    rows[0][0] = "pt_x002D_0001"
    assert_equal "Patient/pt-0001", encounter_subject(load_bytes(rows_workbook(rows)), 1)
  end

  def test_escaped_control_character_in_a_shared_string_rejects
    rows = encounter_cells
    rows[0][2] = "DEPT_x0001_A"
    assert_rejected_bytes(rows_workbook(rows), column: "department_code", row: 1)
  end

  def test_escaped_control_character_in_an_inline_string_rejects
    rows = encounter_cells.map { |row| inline_row(row) }
    rows[0][2] = X.inline("DEPT_x0001_A")
    assert_rejected_bytes(rows_workbook(rows), column: "department_code", row: 1)
  end

  def test_escaped_underscore_keeps_the_following_escape_literal
    rows = encounter_cells
    rows[0][3] = "E11_x005F_x0041_"
    assert_equal "E11_x0041_", condition_code(load_bytes(rows_workbook(rows)), 1)
  end

  def test_escaped_underscore_in_an_inline_string_keeps_the_following_escape_literal
    rows = encounter_cells.map { |row| inline_row(row) }
    rows[0][3] = X.inline("E11_x005F_x0041_")
    assert_equal "E11_x0041_", condition_code(load_bytes(rows_workbook(rows)), 1)
  end

  # --- 6. Crafted-structure differentials --------------------------------------------------

  def test_duplicate_relationship_id_in_workbook_relationships_is_unreadable
    sheets = [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]), scratch_sheet ]
    duplicate = %(<Relationship Id="rId1" Type="#{X::WORKSHEET_REL}" Target="worksheets/sheet2.xml"/>)
    rels = X.workbook_rels_xml(sheets).sub("</Relationships>", "#{duplicate}</Relationships>")
    assert_equal 2, rels.scan(%(Id="rId1")).size
    assert_unreadable(X.workbook(sheets: sheets, replace: { "xl/_rels/workbook.xml.rels" => rels }))
  end

  def test_duplicate_relationship_id_in_root_relationships_is_unreadable
    rels = root_rels([ [ "rId1", X::OFFICE_DOC_REL, "xl/workbook.xml" ], [ "rId1", CORE_PROPERTIES_REL, "docProps/core.xml" ] ])
    assert_unreadable(encounter_workbook(replace: { "_rels/.rels" => rels }))
  end

  def test_two_sheets_with_the_same_name_are_unreadable
    sheets = [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]), scratch_sheet("Report") ]
    assert_unreadable(X.workbook(sheets: sheets))
  end

  def test_two_sheets_whose_names_differ_only_in_case_are_unreadable
    sheets = [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]), scratch_sheet("REPORT") ]
    assert_unreadable(X.workbook(sheets: sheets))
  end

  def test_zip_entries_whose_names_differ_only_in_case_are_unreadable
    smuggled = X.worksheet_xml(X.row_xml(ENCOUNTER_HEADER.map { |name| X.inline(name) }, 1, []) + smuggled_row(2))
    bytes = encounter_workbook(extra_entries: { "xl/worksheets/Sheet1.xml" => smuggled })
    names = X::Zip.entries(bytes).map { |entry| entry[:name] }
    assert_includes names, SHEET1
    assert_includes names, "xl/worksheets/Sheet1.xml"
    assert_unreadable(bytes)
  end

  def test_foreign_namespace_shared_string_item_is_unreadable
    assert_unreadable(shared_strings_edit(%(<x:si xmlns:x="#{FOREIGN_NS}"><x:t>pt-0009</x:t></x:si>)))
  end

  def test_foreign_namespace_text_in_a_shared_string_item_is_unreadable
    assert_unreadable(shared_strings_edit(%(<si><x:t xmlns:x="#{FOREIGN_NS}">pt-0009</x:t></si>)))
  end

  def test_date1904_with_surrounding_whitespace_is_the_1904_system
    rows = encounter_cells
    rows[0][1] = X.date(44_210)
    bytes = rows_workbook(rows, date1904: " true ")
    assert_includes X::Zip.read(bytes, "xl/workbook.xml"), %(date1904=" true ")
    resources = load_bytes(bytes)
    encounter = resources.find { |r| r["resourceType"] == "Encounter" && Feed.lineage(r)[:row] == 1 }
    assert_equal "2025-01-15", encounter.dig("period", "start")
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

  def rows_workbook(rows, **options)
    X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER, *rows ]) ], **options)
  end

  def encounter_workbook(**options)
    rows_workbook(encounter_cells, **options)
  end

  def scratch_sheet(name = "Scratch")
    X.sheet(name, [ ENCOUNTER_HEADER, [ "pt-0009", X.date(45_672), "DEPT-Z", "I10", "ICD-10-CM" ] ])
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

  def root_rels(relationships)
    body = relationships.map { |id, type, target| %(<Relationship Id="#{id}" Type="#{type}" Target="#{target}"/>) }
    %(#{X.xml_declaration}<Relationships xmlns="#{X::PKG_REL_NS}">#{body.join}</Relationships>)
  end

  # The encounters package with its main part renamed to xl/book.xml (and its
  # relationships to xl/_rels/book.xml.rels), named by _rels/.rels. With
  # +decoy_workbook+ an xl/workbook.xml lists one sheet; with +decoy_rels+ an
  # xl/_rels/workbook.xml.rels maps rId1 to xl/worksheets/sheet9.xml, which
  # holds a synthetic patient that must never load. The block may rewrite
  # _rels/.rels.
  def renamed_workbook_package(decoy_workbook:, decoy_rels:)
    real = X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER, *encounter_cells ]) ])
    decoy = X.workbook(sheets: [ X.sheet("Report", [ ENCOUNTER_HEADER.map { |name| X.inline(name) },
                                                     inline_row([ "pt-0009", X.date(45_672), "DEPT-Z", "I10", "ICD-10-CM" ]) ],
                                         part: 9) ])
    renames = { "xl/workbook.xml" => "xl/book.xml", "xl/_rels/workbook.xml.rels" => "xl/_rels/book.xml.rels" }
    entries = X::Zip.entries(real).map do |entry|
      data = X::Zip.read(real, entry[:name])
      data = data.sub("/xl/workbook.xml", "/xl/book.xml") if entry[:name] == "[Content_Types].xml"
      if entry[:name] == "_rels/.rels"
        data = data.sub("xl/workbook.xml", "xl/book.xml")
        data = yield(data) if block_given?
      end
      { name: renames.fetch(entry[:name], entry[:name]), data: data }
    end
    entries << { name: "xl/workbook.xml", data: X::Zip.read(decoy, "xl/workbook.xml") } if decoy_workbook
    entries << { name: "xl/_rels/workbook.xml.rels", data: X::Zip.read(decoy, "xl/_rels/workbook.xml.rels") } if decoy_rels
    entries << { name: "xl/worksheets/sheet9.xml", data: X::Zip.read(decoy, "xl/worksheets/sheet9.xml") }
    X::Zip.build(entries)
  end

  # The encounters workbook (inline strings only) rebuilt entry by entry; the
  # block returns overrides (+data:+, +crc:+) for an entry.
  def rebuilt_with_inline_sheet(store:)
    rows = [ ENCOUNTER_HEADER.map { |name| X.inline(name) }, *encounter_cells.map { |row| inline_row(row) } ]
    base = X.workbook(sheets: [ X.sheet("Report", rows) ])
    entries = X::Zip.entries(base).map do |entry|
      data = X::Zip.read(base, entry[:name])
      { name: entry[:name], data: data, store: store }.merge(yield(entry[:name], data))
    end
    X::Zip.build(entries)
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

  # The resource ids in load order; an Encounter's id derives from its key,
  # department_code included.
  def resource_ids(resources)
    resources.map { |r| r["id"] }
  end

  def encounter_subject(resources, row)
    resources.find { |r| r["resourceType"] == "Encounter" && Feed.lineage(r)[:row] == row }.dig("subject", "reference")
  end

  def condition_code(resources, row)
    condition = resources.find { |r| r["resourceType"] == "Condition" && Feed.lineage(r)[:row] == row }
    condition.dig("code", "coding", 0, "code")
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

  CHILD_LOAD = <<~'RUBY'
    require "rook"
    require "rook/ingest/report_mapping"
    require "rook/ingest/tabular_feed"
    path, mapping_path = ARGV
    hwm = -> { File.read("/proc/self/status")[/VmHWM:\s+(\d+)/, 1].to_i }
    mapping = Rook::Ingest::ReportMapping.load(mapping_path)
    source = Rook::SourceDescriptor.new(id: "xlsx-hardening-r4-child", platform: :epic, channel: :report_extract)
    GC.start
    before = hwm.call
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    count = Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: source).each_resource.count
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    puts "RESULT #{count} #{hwm.call - before} #{elapsed}"
  RUBY

  # Loads +path+ in a child Ruby. Returns the resource count, the growth of
  # the child's peak RSS (KiB) across the load and the load's seconds.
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
    match = output.match(/^RESULT (\d+) (-?\d+) ([\d.]+)$/) or flunk "no result from the child load: #{output}"
    [ match[1].to_i, match[2].to_i, match[3].to_f ]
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
