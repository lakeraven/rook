# frozen_string_literal: true

require "date"
require "zlib"

# Test-only writer for minimal Office Open XML workbooks (.xlsx), so tests
# can hand-craft exactly the cells, parts and zip headers a case needs. Pure
# Ruby: Zlib for deflate and a hand-written zip (local headers, central
# directory, end record). No gem.
#
#   bytes = XlsxBuilder.workbook(
#     sheets: [ XlsxBuilder.sheet("Report", [ %w[patient_id visit_date], [ "pt-0001", XlsxBuilder.date(45_672) ] ]) ]
#   )
#
# A row is an Array of cells, +nil+ (no <row> element at all), or +:empty+
# (an explicit <row r="N"/> with no cells). In a row, a String is a shared
# string, a Cell is written as built, and +nil+ omits that cell. Every cell
# carries its A1 reference, so an omitted cell leaves a gap.
module XlsxBuilder
  MAIN_NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
  REL_NS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
  PKG_REL_NS = "http://schemas.openxmlformats.org/package/2006/relationships"
  CT_NS = "http://schemas.openxmlformats.org/package/2006/content-types"
  OFFICE_DOC_REL = "#{REL_NS}/officeDocument".freeze
  WORKSHEET_REL = "#{REL_NS}/worksheet".freeze
  STYLES_REL = "#{REL_NS}/styles".freeze
  SHARED_STRINGS_REL = "#{REL_NS}/sharedStrings".freeze

  WORKBOOK_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
  MACRO_WORKBOOK_TYPE = "application/vnd.ms-excel.sheet.macroEnabled.main+xml"
  WORKSHEET_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"
  STYLES_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"
  SHARED_STRINGS_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"
  MACROSHEET_TYPE = "application/vnd.ms-excel.macrosheet+xml"
  VBA_TYPE = "application/vnd.ms-office.vbaProject"

  # cellXfs indexes written by +styles_xml+.
  STYLE_GENERAL = 0
  STYLE_DATE = 1          # built-in numFmtId 14 (m/d/yyyy)
  STYLE_DATE_CUSTOM = 2   # custom numFmtId 164, formatCode yyyy-mm-dd
  STYLE_NUMBER = 3        # built-in numFmtId 2 (0.00), not a date
  STYLE_DATE_TIME = 4     # built-in numFmtId 22 (m/d/yy h:mm)
  CELL_XFS = [ 0, 14, 164, 2, 22 ].freeze
  CUSTOM_DATE_FORMAT = "yyyy-mm-dd"

  EPOCH_1900 = Date.new(1899, 12, 30)
  EPOCH_1904 = Date.new(1904, 1, 1)

  # kind: :shared, :inline, :number, :boolean, :error, :iso_date, :formula,
  # :empty. +type+ is the t attribute a formula cell carries (nil, "str",
  # "b", ...). +formula+ is { mode:, text: } for a formula cell.
  Cell = Data.define(:kind, :value, :style, :type, :formula)
  Sheet = Data.define(:name, :rows, :part, :xml)

  module_function

  def shared(text, style: nil)
    Cell.new(kind: :shared, value: text, style: style, type: nil, formula: nil)
  end

  def inline(text, style: nil)
    Cell.new(kind: :inline, value: text, style: style, type: nil, formula: nil)
  end

  # A plain number: no t attribute. +value+ is written verbatim (a String
  # such as "1E-3" stays as written).
  def number(value, style: nil)
    Cell.new(kind: :number, value: value.to_s, style: style, type: nil, formula: nil)
  end

  # A number styled with a date format (built-in 14 unless +style+ says).
  def date(serial, style: STYLE_DATE)
    number(serial, style: style)
  end

  def boolean(value)
    Cell.new(kind: :boolean, value: value ? "1" : "0", style: nil, type: "b", formula: nil)
  end

  def error(code = "#N/A")
    Cell.new(kind: :error, value: code, style: nil, type: "e", formula: nil)
  end

  # An ISO 8601 date cell (t="d").
  def iso_date(text)
    Cell.new(kind: :iso_date, value: text, style: nil, type: "d", formula: nil)
  end

  # A formula cell. +mode+: :plain (<f>text</f>), :shared_master
  # (<f t="shared" ref=".." si="0">text</f>), :shared_child
  # (<f t="shared" si="0"/>, no text) or :array (<f t="array" ref="..">).
  # +cached+ is the <v> value or nil for none; +type+ is the cell's t.
  def formula(text = "TODAY()", cached: nil, type: nil, mode: :plain, style: nil)
    Cell.new(kind: :formula, value: cached&.to_s, style: style, type: type, formula: { mode: mode, text: text })
  end

  # A styled cell with no value (<c r=".." s=".."/>).
  def empty(style: STYLE_DATE)
    Cell.new(kind: :empty, value: nil, style: style, type: nil, formula: nil)
  end

  # +part+ is the worksheet file number (xl/worksheets/sheet<part>.xml);
  # nil uses the position in workbook order. +xml+ replaces the generated
  # worksheet XML verbatim.
  def sheet(name, rows = [], part: nil, xml: nil)
    Sheet.new(name: name, rows: rows, part: part, xml: xml)
  end

  def serial_for(date, date1904: false)
    (date - (date1904 ? EPOCH_1904 : EPOCH_1900)).to_i
  end

  def column_letters(index)
    letters = +""
    number = index + 1
    while number.positive?
      number, remainder = (number - 1).divmod(26)
      letters.prepend((65 + remainder).chr)
    end
    letters
  end

  def escape(text)
    text.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;").gsub('"', "&quot;")
  end

  # The workbook as zip bytes.
  #
  # date1904:: nil (no workbookPr) or the attribute text ("1", "true", "0").
  # macro_enabled:: declare the macroEnabled workbook content type.
  # extra_entries:: { "path/in/zip" => bytes } added after the standard parts.
  # omit:: entry names to leave out (e.g. "xl/workbook.xml").
  # replace:: { "entry" => bytes } replacing a generated part.
  # declared_sizes:: { "entry" => n } forges the uncompressed size in both
  #   the local header and the central directory.
  def workbook(sheets:, date1904: nil, macro_enabled: false, extra_entries: {}, omit: [], replace: {},
               declared_sizes: {})
    strings = []
    parts = []
    sheets.each_with_index do |sheet, index|
      number = sheet.part || (index + 1)
      parts << [ "xl/worksheets/sheet#{number}.xml", sheet.xml || sheet_xml(sheet.rows, strings) ]
    end

    entries = {
      "[Content_Types].xml" => content_types_xml(parts.map(&:first), macro_enabled, extra_entries.keys),
      "_rels/.rels" => root_rels_xml,
      "xl/workbook.xml" => workbook_xml(sheets, date1904),
      "xl/_rels/workbook.xml.rels" => workbook_rels_xml(sheets),
      "xl/styles.xml" => styles_xml,
      "xl/sharedStrings.xml" => shared_strings_xml(strings)
    }
    parts.each { |name, xml| entries[name] = xml }
    entries.merge!(extra_entries)
    entries.merge!(replace)
    omit.each { |name| entries.delete(name) }

    Zip.build(entries.map { |name, data| { name: name, data: data, declared_size: declared_sizes[name] } })
  end

  def write(path, **options)
    File.binwrite(path, workbook(**options))
    path
  end

  def xml_declaration
    %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n)
  end

  def content_types_xml(sheet_parts, macro_enabled, extra_names)
    overrides = [
      [ "/xl/workbook.xml", macro_enabled ? MACRO_WORKBOOK_TYPE : WORKBOOK_TYPE ],
      [ "/xl/styles.xml", STYLES_TYPE ],
      [ "/xl/sharedStrings.xml", SHARED_STRINGS_TYPE ]
    ]
    sheet_parts.each { |name| overrides << [ "/#{name}", WORKSHEET_TYPE ] }
    extra_names.each do |name|
      overrides << [ "/#{name}", MACROSHEET_TYPE ] if name.start_with?("xl/macrosheets/")
    end
    defaults = [
      [ "rels", "application/vnd.openxmlformats-package.relationships+xml" ],
      [ "xml", "application/xml" ]
    ]
    defaults << [ "bin", VBA_TYPE ] if extra_names.any? { |name| name.downcase.end_with?(".bin") }

    body = defaults.map { |ext, type| %(<Default Extension="#{ext}" ContentType="#{type}"/>) }.join
    body += overrides.map { |part, type| %(<Override PartName="#{escape(part)}" ContentType="#{type}"/>) }.join
    %(#{xml_declaration}<Types xmlns="#{CT_NS}">#{body}</Types>)
  end

  def root_rels_xml
    %(#{xml_declaration}<Relationships xmlns="#{PKG_REL_NS}">) +
      %(<Relationship Id="rId1" Type="#{OFFICE_DOC_REL}" Target="xl/workbook.xml"/></Relationships>)
  end

  def workbook_xml(sheets, date1904)
    properties = date1904.nil? ? "" : %(<workbookPr date1904="#{escape(date1904)}"/>)
    entries = sheets.each_with_index.map do |sheet, index|
      %(<sheet name="#{escape(sheet.name)}" sheetId="#{index + 1}" r:id="rId#{index + 1}"/>)
    end
    %(#{xml_declaration}<workbook xmlns="#{MAIN_NS}" xmlns:r="#{REL_NS}">) +
      %(#{properties}<sheets>#{entries.join}</sheets></workbook>)
  end

  def workbook_rels_xml(sheets)
    rels = sheets.each_with_index.map do |sheet, index|
      number = sheet.part || (index + 1)
      %(<Relationship Id="rId#{index + 1}" Type="#{WORKSHEET_REL}" Target="worksheets/sheet#{number}.xml"/>)
    end
    count = sheets.size
    rels << %(<Relationship Id="rId#{count + 1}" Type="#{STYLES_REL}" Target="styles.xml"/>)
    rels << %(<Relationship Id="rId#{count + 2}" Type="#{SHARED_STRINGS_REL}" Target="sharedStrings.xml"/>)
    %(#{xml_declaration}<Relationships xmlns="#{PKG_REL_NS}">#{rels.join}</Relationships>)
  end

  def styles_xml
    xfs = CELL_XFS.map do |fmt|
      apply = fmt.zero? ? "" : %( applyNumberFormat="1")
      %(<xf numFmtId="#{fmt}" fontId="0" fillId="0" borderId="0" xfId="0"#{apply}/>)
    end
    xml_declaration +
      %(<styleSheet xmlns="#{MAIN_NS}">) +
      %(<numFmts count="1"><numFmt numFmtId="164" formatCode="#{CUSTOM_DATE_FORMAT}"/></numFmts>) +
      %(<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>) +
      %(<fills count="2"><fill><patternFill patternType="none"/></fill>) +
      %(<fill><patternFill patternType="gray125"/></fill></fills>) +
      %(<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>) +
      %(<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>) +
      %(<cellXfs count="#{xfs.size}">#{xfs.join}</cellXfs>) +
      %(<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>) +
      %(</styleSheet>)
  end

  def shared_strings_xml(strings)
    items = strings.map { |text| %(<si><t xml:space="preserve">#{escape(text)}</t></si>) }
    %(#{xml_declaration}<sst xmlns="#{MAIN_NS}" count="#{strings.size}" uniqueCount="#{strings.size}">) +
      %(#{items.join}</sst>)
  end

  def sheet_xml(rows, strings)
    body = rows.each_with_index.map { |row, index| row_xml(row, index + 1, strings) }.join
    worksheet_xml(body)
  end

  # Wraps already-built <row> elements; for very large generated sheets.
  def worksheet_xml(sheet_data)
    %(#{xml_declaration}<worksheet xmlns="#{MAIN_NS}" xmlns:r="#{REL_NS}">) +
      %(<sheetData>#{sheet_data}</sheetData></worksheet>)
  end

  def row_xml(row, number, strings)
    return "" if row.nil?
    return %(<row r="#{number}"/>) if row == :empty

    cells = row.each_with_index.filter_map do |cell, index|
      next if cell.nil?

      cell = shared(cell) if cell.is_a?(String)
      cell_xml(cell, "#{column_letters(index)}#{number}", strings)
    end
    %(<row r="#{number}">#{cells.join}</row>)
  end

  def cell_xml(cell, ref, strings)
    style = cell.style.nil? ? "" : %( s="#{cell.style}")
    case cell.kind
    when :shared
      index = strings.index(cell.value) || (strings << cell.value).size - 1
      %(<c r="#{ref}"#{style} t="s"><v>#{index}</v></c>)
    when :inline
      %(<c r="#{ref}"#{style} t="inlineStr"><is><t xml:space="preserve">#{escape(cell.value)}</t></is></c>)
    when :number
      %(<c r="#{ref}"#{style}><v>#{escape(cell.value)}</v></c>)
    when :boolean, :error, :iso_date
      %(<c r="#{ref}"#{style} t="#{cell.type}"><v>#{escape(cell.value)}</v></c>)
    when :formula
      type = cell.type.nil? ? "" : %( t="#{cell.type}")
      value = cell.value.nil? ? "" : "<v>#{escape(cell.value)}</v>"
      %(<c r="#{ref}"#{style}#{type}>#{formula_xml(cell.formula, ref)}#{value}</c>)
    when :empty
      %(<c r="#{ref}"#{style}/>)
    else
      raise ArgumentError, "unknown cell kind #{cell.kind.inspect}"
    end
  end

  def formula_xml(formula, ref)
    text = escape(formula.fetch(:text))
    case formula.fetch(:mode)
    when :plain then "<f>#{text}</f>"
    when :shared_master then %(<f t="shared" ref="#{ref}" si="0">#{text}</f>)
    when :shared_child then %(<f t="shared" si="0"/>)
    when :array then %(<f t="array" ref="#{ref}">#{text}</f>)
    else raise ArgumentError, "unknown formula mode #{formula[:mode].inspect}"
    end
  end

  # Minimal zip writer and central-directory reader (no zip64, no data
  # descriptors). Entries are deflated unless +store: true+; +crc:+ forges
  # the CRC-32 written in both headers (default: the data's real CRC).
  module Zip
    LOCAL_SIG = 0x04034b50
    CENTRAL_SIG = 0x02014b50
    END_SIG = 0x06054b50
    VERSION = 20
    DOS_TIME = 0
    DOS_DATE = ((2025 - 1980) << 9) | (1 << 5) | 1

    module_function

    def build(entries)
      out = +"".b
      central = +"".b
      entries.each do |entry|
        data = entry.fetch(:data).to_s.b
        store = entry.fetch(:store, false)
        payload = store ? data : deflate(data)
        method = store ? 0 : 8
        size = entry[:declared_size] || data.bytesize
        crc = entry[:crc] || Zlib.crc32(data)
        name = entry.fetch(:name).b
        offset = out.bytesize
        out << [ LOCAL_SIG, VERSION, 0, method, DOS_TIME, DOS_DATE, crc, payload.bytesize, size,
                 name.bytesize, 0 ].pack("VvvvvvVVVvv")
        out << name << payload
        central << [ CENTRAL_SIG, VERSION, VERSION, 0, method, DOS_TIME, DOS_DATE, crc, payload.bytesize, size,
                     name.bytesize, 0, 0, 0, 0, 0, offset ].pack("VvvvvvvVVVvvvvvVV")
        central << name
      end
      directory_offset = out.bytesize
      out << central
      out << [ END_SIG, 0, 0, entries.size, entries.size, central.bytesize, directory_offset, 0 ].pack("VvvvvVVv")
      out
    end

    def deflate(data)
      deflater = Zlib::Deflate.new(Zlib::BEST_COMPRESSION, -Zlib::MAX_WBITS)
      compressed = deflater.deflate(data, Zlib::FINISH)
      deflater.close
      compressed
    end

    # Central directory entries as hashes (:name, :method, :crc,
    # :compressed_size, :declared_size, :offset, :local_declared_size).
    def entries(bytes)
      bytes = bytes.b
      end_at = bytes.rindex([ END_SIG ].pack("V"))
      raise ArgumentError, "no end of central directory" unless end_at

      count, _size, directory_offset = bytes.byteslice(end_at + 10, 10).unpack("vVV")
      position = directory_offset
      Array.new(count) do
        fields = bytes.byteslice(position, 46).unpack("VvvvvvvVVVvvvvvVV")
        raise ArgumentError, "bad central header" unless fields[0] == CENTRAL_SIG

        name_length, extra_length, comment_length = fields.values_at(10, 11, 12)
        name = bytes.byteslice(position + 46, name_length).force_encoding(Encoding::UTF_8)
        offset = fields[16]
        local = bytes.byteslice(offset, 30).unpack("VvvvvvVVVvv")
        raise ArgumentError, "bad local header" unless local[0] == LOCAL_SIG

        position += 46 + name_length + extra_length + comment_length
        { name: name, method: fields[4], crc: fields[7], compressed_size: fields[8], declared_size: fields[9],
          offset: offset, local_declared_size: local[8] }
      end
    end

    # The real (inflated) bytes of entry +name+, ignoring declared sizes.
    def read(bytes, name)
      bytes = bytes.b
      entry = entries(bytes).find { |candidate| candidate[:name] == name }
      raise ArgumentError, "no entry #{name}" unless entry

      local = bytes.byteslice(entry[:offset], 30).unpack("VvvvvvVVVvv")
      start = entry[:offset] + 30 + local[9] + local[10]
      payload = bytes.byteslice(start, entry[:compressed_size])
      return payload if entry[:method].zero?

      inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
      data = inflater.inflate(payload)
      inflater.close
      data
    end
  end
end
