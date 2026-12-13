# frozen_string_literal: true

require "digest"
require "json"

# Evidence-station lint for CRS 26.0 extracts (rook#214). Each entry point
# returns offense strings and an empty array is clean. A missing lock, a
# missing key, or an unreadable file is an offense: never an exception, never
# a pass. Messages name the offending file's basename. `Pages:` is the PDF
# page index (form-feed count), not the printed folio.
module EvidenceChain
  BANNER = "[EVIDENCE EXTRACT — do not edit by hand]"
  SHA256_ROW = /\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  OWNER_CONTACT = /\A\d+(?:\.\d+)+\s+Owner and Contact\s*\z/
  NEXT_SECTION = /\A\d+(?:\.\d+)*\s+\S/
  HEADING_NUMBER = /\A(\d+(?:\.\d+)*)\s+\S/
  SECTION_NUMBER = /\A(\d+(?:\.\d+)*)/
  V26_EXTRACT = %r{evidence/crs-v26/spec/([\w-]+\.txt)(?![\w.-])}
  # Path tokens: crs plus an optional hyphen (ASCII, underscore, or U+2010–U+2013) plus v25,
  # and a GPRAMeasures V25x basename. A line may contain a match only under a
  # "## CRS 26.0 delta" heading, or when that same line contains the v25 lock
  # path as a whole path token (V25_LOCK_TOKEN). Each V25_PATH match and each
  # V25_PROSE match is its own offense, so an evidence/crs-v25/ path also
  # yields a v25 prose offense.
  V25_PATH = /crs[-_\u2010-\u2013]?v25|GPRAMeasures\s*V25\d/i
  # Prose tokens: v25, v25.N, CRS 25.N, Version 25.N, and "in the v25 documents".
  # Same allowance as V25_PATH. Each V25_PROSE match is its own offense, in
  # addition to each V25_PATH match, so an evidence/crs-v25/ path also yields
  # a v25 prose offense.
  V25_PROSE = /\bv25(?:\.\d+)?\b|\bCRS\s+25\.\d|\bVersion\s+25\.\d|(?i:in the v25 documents)/
  DELTA_HEADING = "## CRS 26.0 delta"
  V25_LOCK_CITE = "evidence/crs-v25/evidence.lock.json"
  # Whole-path token for V25_LOCK_CITE (ASCII hyphen, exact case). It may be
  # preceded by start of line, a non-path character, or a directory prefix
  # ending in `/` (`docs/measures/evidence/...` counts; `not-evidence/...` does
  # not). Path characters are letters, digits, `_`, `.`, `-`, and `/`. After
  # `.json`, a word character or `/` or `-` continues the token (`.jsonx` does
  # not count), and so does a `.` followed by a word character (`.json.bak`
  # does not count). A sentence `.` followed by a non-word character or end of
  # line ends the token, as do `;`, `)`, `,`, and a backtick.
  V25_LOCK_TOKEN = %r{(?<![\w.-])#{Regexp.escape(V25_LOCK_CITE)}(?![\w/-]|\.(?=\w))}
  OMITTED_REASON = "(owner and contact names are not carried into extracts)"
  OMITTED_NONE = /\Anone(?:\s*\([^)]*\))?\z/
  OMITTED_LIST = /\A[1-9]\d*(?:\s*,\s*[1-9]\d*)*(?:\s*\([^)]*\))?\z/
  PDF_HEADING = "## The published PDF (not committed)"
  TEXT_HEADING = "## The committed text rendering"
  LOCK_NAME = "evidence.lock.json"
  HEADER_LINES = 9

  module_function

  def lock_offenses(evidence_dir)
    offenses = []
    lock = parse_lock(File.join(evidence_dir, LOCK_NAME), offenses)
    return offenses if lock.nil?

    spec_source = required_hash(lock, "spec_source", offenses)
    extracts = required_hash(lock, "extracts", offenses)
    pdf_sha, text_sha = provenance_sha256s(evidence_dir, offenses)
    check_locked_pdf_sha(spec_source, pdf_sha, offenses)
    check_text_rendering(evidence_dir, spec_source, text_sha, offenses)
    check_provenance_identity(evidence_dir, spec_source, offenses)
    check_sections_map(lock, extracts, offenses)
    check_extract_pins(evidence_dir, extracts, offenses) unless extracts.nil?
    offenses
  end

  def extract_offenses(evidence_dir)
    offenses = []
    lock = parse_lock(File.join(evidence_dir, LOCK_NAME), offenses)
    return offenses if lock.nil?

    fields = lock_render_fields(lock, offenses)
    source_lines = source_lines_for(evidence_dir, fields[:text_file], offenses)
    extracts = lock["extracts"]
    unless extracts.is_a?(Hash)
      offenses << "#{LOCK_NAME}: missing extracts"
      return offenses
    end

    sections = lock["sections"]
    extracts.each_key do |name|
      unless plain_basename?(name)
        offenses << "#{File.basename(name.to_s)}: extract key is not a plain basename"
        next
      end

      path = File.join(evidence_dir, "spec", name)
      offenses.concat(one_extract_offenses(path, name, fields, source_lines, sections))
    end
    offenses
  end

  def citation_offenses(paths, lock:)
    list = Array(paths)
    return [ "nothing to lint" ] if list.empty?

    extracts = lock.is_a?(Hash) && lock["extracts"].is_a?(Hash) ? lock["extracts"] : {}
    list.flat_map { |path| citation_file_offenses(path, extracts) }
  end

  def parse_lock(path, offenses)
    raw = read_binary(path)
    if raw.nil?
      offenses << "#{File.basename(path)}: missing or unreadable"
      return nil
    end

    parsed = JSON.parse(raw)
    return parsed if parsed.is_a?(Hash)

    offenses << "#{File.basename(path)}: lock is not a JSON object"
    nil
  rescue JSON::ParserError
    offenses << "#{File.basename(path)}: unreadable JSON"
    nil
  end

  def required_hash(lock, key, offenses)
    value = lock[key]
    return value if value.is_a?(Hash)

    offenses << "#{LOCK_NAME}: missing #{key}"
    nil
  end

  def nested_string(lock, keys, offenses)
    current = lock
    keys.each do |key|
      unless current.is_a?(Hash) && current.key?(key)
        offenses << "#{LOCK_NAME}: missing #{keys.join(".")}"
        return nil
      end
      current = current[key]
    end
    return current if current.is_a?(String)

    offenses << "#{LOCK_NAME}: missing #{keys.join(".")}"
    nil
  end

  def lock_render_fields(lock, offenses)
    {
      spec_sha: nested_string(lock, %w[spec_source sha256], offenses),
      text_sha: nested_string(lock, %w[spec_source text_rendering sha256], offenses),
      text_file: nested_string(lock, %w[spec_source text_rendering file], offenses),
      spec_file: nested_string(lock, %w[spec_source file], offenses),
      title: nested_string(lock, %w[spec_source title], offenses)
    }
  end

  def provenance_sha256s(evidence_dir, offenses)
    path = File.join(evidence_dir, "source", "PROVENANCE.md")
    text = read_utf8(path)
    if text.nil?
      offenses << "PROVENANCE.md: missing or unreadable"
      return [ nil, nil ]
    end

    pdf_sha = sha256_under_heading(text, PDF_HEADING, offenses, "published PDF")
    text_sha = sha256_under_heading(text, TEXT_HEADING, offenses, "text rendering")
    [ pdf_sha, text_sha ]
  end

  def sha256_under_heading(text, heading, offenses, label)
    section = markdown_section(text, heading)
    if section.nil?
      offenses << "PROVENANCE.md: missing #{heading}"
      return nil
    end

    match = section.match(SHA256_ROW)
    if match.nil?
      offenses << "PROVENANCE.md: missing #{label} sha256 row"
      return nil
    end

    match[1]
  end

  # Section body runs from the heading line up to the next line that begins
  # with "## " (the heading line itself is not part of the body). The heading
  # line must equal `heading` exactly.
  def markdown_section(text, heading)
    lines = text.each_line.map(&:chomp)
    index = lines.index { |line| line == heading }
    return nil if index.nil?

    body = []
    lines[(index + 1)..].each do |line|
      break if line.start_with?("## ")

      body << line
    end
    body.join("\n")
  end

  def check_locked_pdf_sha(spec_source, pdf_sha, offenses)
    return if spec_source.nil?

    unless spec_source.key?("sha256")
      offenses << "#{LOCK_NAME}: missing spec_source.sha256"
      return
    end
    return if pdf_sha.nil?
    return if spec_source["sha256"] == pdf_sha

    offenses << "#{LOCK_NAME}: spec_source.sha256 does not match PROVENANCE.md"
  end

  def check_provenance_identity(evidence_dir, spec_source, offenses)
    return if spec_source.nil?

    text = read_utf8(File.join(evidence_dir, "source", "PROVENANCE.md"))
    return if text.nil?

    section = markdown_section(text, PDF_HEADING)
    return if section.nil?

    check_provenance_title(spec_source, table_cell(section, "Title"), offenses)
    check_provenance_pages(spec_source, table_cell(section, "Pages"), offenses)
    check_provenance_file(spec_source, table_cell(section, "URL"), offenses)
    check_provenance_url(spec_source, table_cell(section, "URL"), offenses)
  end

  def table_cell(section, label)
    section.each_line do |line|
      next unless line.start_with?("| #{label} |")

      return line.split("|", 4)[2].to_s.strip
    end
    nil
  end

  def check_provenance_title(spec_source, title, offenses)
    return if !title.nil? && spec_source["title"] == title

    offenses << "#{LOCK_NAME}: spec_source.title does not match PROVENANCE.md"
  end

  def check_provenance_pages(spec_source, pages, offenses)
    parsed = integer_pages(pages)
    return if !parsed.nil? && spec_source["pages"] == parsed

    offenses << "#{LOCK_NAME}: spec_source.pages does not match PROVENANCE.md"
  end

  def integer_pages(pages)
    return nil unless pages.is_a?(String) && pages.match?(/\A[1-9]\d*\z/)

    Integer(pages)
  end

  def check_provenance_file(spec_source, url, offenses)
    base = url.nil? || url.empty? ? nil : File.basename(url)
    return if !base.nil? && spec_source["file"] == base

    offenses << "#{LOCK_NAME}: spec_source.file does not match PROVENANCE.md"
  end

  def check_provenance_url(spec_source, url, offenses)
    return if url.is_a?(String) && !url.empty? && spec_source["url"] == url

    offenses << "#{LOCK_NAME}: spec_source.url does not match PROVENANCE.md"
  end

  def check_sections_map(lock, extracts, offenses)
    sections = lock["sections"]
    unless sections.is_a?(Hash)
      offenses << "#{LOCK_NAME}: missing sections"
      return
    end
    return unless extracts.is_a?(Hash)

    extracts.each_key do |name|
      entry = sections[name]
      next if entry.is_a?(Array) && !entry.empty? && entry.all?(String)

      offenses << "#{LOCK_NAME}: sections missing #{name}"
    end
  end

  def check_text_rendering(evidence_dir, spec_source, provenance_sha, offenses)
    return if spec_source.nil?

    rendering = spec_source["text_rendering"]
    unless rendering.is_a?(Hash)
      offenses << "#{LOCK_NAME}: missing text_rendering"
      return
    end

    file = rendering["file"]
    sha = rendering["sha256"]
    offenses << "#{LOCK_NAME}: missing text_rendering.sha256" unless rendering.key?("sha256")
    path = rendered_text_path(evidence_dir, file, offenses)
    compare_rendering_bytes(path, file, sha, provenance_sha, rendering.key?("sha256"), offenses)
    return unless provenance_sha && rendering.key?("sha256") && sha != provenance_sha

    offenses << "#{LOCK_NAME}: text_rendering.sha256 does not match PROVENANCE.md"
  end

  def compare_rendering_bytes(path, file, sha, provenance_sha, sha_present, offenses)
    return if path.nil?

    basename = File.basename(file)
    actual = sha256_of(path)
    if actual.nil?
      offenses << "#{basename}: missing or unreadable"
      return
    end
    offenses << "#{basename}: sha256 does not match text_rendering.sha256" if sha_present && actual != sha
    return unless provenance_sha && actual != provenance_sha

    offenses << "#{basename}: sha256 does not match PROVENANCE.md"
  end

  def rendered_text_path(evidence_dir, file, offenses)
    if !file.is_a?(String) || file.empty?
      offenses << "#{LOCK_NAME}: missing text_rendering.file"
      return nil
    end
    unless relative_source_file?(file)
      offenses << "#{LOCK_NAME}: text_rendering.file must be a relative source path"
      return nil
    end

    File.join(evidence_dir, file)
  end

  def relative_source_file?(file)
    return false unless file.is_a?(String)
    return false if file.start_with?("/") || file.empty?

    segments = file.split("/")
    return false if segments.include?("..") || segments.include?(".")
    return false unless segments.size == 2 && segments[0] == "source"

    !segments[1].empty?
  end

  def check_extract_pins(evidence_dir, extracts, offenses)
    offenses << "#{LOCK_NAME}: extracts is empty" if extracts.empty?
    spec_dir = File.join(evidence_dir, "spec")
    extracts.each { |name, expected| check_one_pin(spec_dir, name, expected, offenses) }
    check_spec_tree(spec_dir, extracts, offenses)
  end

  def check_one_pin(spec_dir, name, expected, offenses)
    unless plain_basename?(name)
      offenses << "#{File.basename(name.to_s)}: extract key is not a plain basename"
      return
    end

    path = File.join(spec_dir, name)
    return if File.symlink?(path)

    actual = sha256_of(path)
    if actual.nil?
      offenses << "#{name}: missing or unreadable"
    elsif actual != expected
      offenses << "#{name}: sha256 does not match evidence.lock.json"
    end
  end

  def plain_basename?(name)
    return false unless name.is_a?(String)
    return false if name.empty? || name == "." || name == ".."
    return false if name.include?("/") || name.include?("\\") || name.include?("\0")

    File.basename(name) == name
  end

  def check_spec_tree(spec_dir, extracts, offenses)
    return unless File.directory?(spec_dir)

    Dir.children(spec_dir).sort.each do |name|
      spec_entry_offenses(File.join(spec_dir, name), name, extracts, offenses)
    end
  end

  def spec_entry_offenses(path, name, extracts, offenses)
    if File.symlink?(path)
      offenses << "#{name}: not a regular file"
    elsif File.directory?(path)
      offenses << "#{name}: not a regular file"
      nested_spec_basenames(path).each do |base|
        offenses << "#{base}: file in a spec subdirectory"
      end
    elsif !File.file?(path)
      offenses << "#{name}: not a regular file"
    elsif !extracts.key?(name)
      offenses << "unpinned extract #{name}"
    end
  end

  def nested_spec_basenames(dir)
    Dir.children(dir).sort.flat_map do |name|
      path = File.join(dir, name)
      if File.directory?(path) && !File.symlink?(path)
        nested_spec_basenames(path)
      else
        [ name ]
      end
    end
  end

  def one_extract_offenses(path, name, fields, source_lines, sections)
    text = read_utf8(path)
    return [ "#{name}: missing or unreadable" ] if text.nil?

    offenses = []
    offenses.concat(strict_header_offenses(name, text, fields))
    header, body = split_header_body(text)
    if body.nil?
      offenses << "#{name}: missing extract body"
      body = ""
    end
    parsed = header_fields(header.to_s)
    check_header_sha(name, parsed, fields[:spec_sha], fields[:text_sha], offenses)
    sections_header_offenses(name, parsed[:section], sections, offenses)
    range_offenses(name, parsed, body, source_lines, offenses)
    offenses
  end

  def sections_header_offenses(name, section, sections, offenses)
    return unless sections.is_a?(Hash) && sections.key?(name)

    expected = sections[name]
    return unless expected.is_a?(Array)

    return if section_numbers(section.to_s) == expected

    offenses << "#{name}: Section numbers do not match sections"
  end

  def strict_header_offenses(name, text, fields)
    offenses = []
    offenses << "#{name}: extract contains a carriage return" if text.include?("\r")
    lines = text.split("\n", -1)
    HEADER_LINES.times do |index|
      next if header_line_ok?(index, lines[index], fields)

      offenses << "#{name}: header line #{index + 1} is not the required extract header"
    end
    separator = lines[HEADER_LINES]
    follower = lines[HEADER_LINES + 1]
    return offenses if separator == "" && !follower.nil? && !follower.empty?

    offenses << "#{name}: header is not followed by exactly one empty line"
    offenses
  end

  def header_line_ok?(index, line, fields)
    return false if line.nil?

    case index
    when 0 then line == BANNER
    when 1 then source_line?(line, fields[:spec_file], fields[:title])
    when 2 then line.match?(/\ASource sha256: [0-9a-f]{64}\z/)
    when 3 then fields[:text_file] && line == "Text rendering: #{fields[:text_file]}"
    when 4 then line.match?(/\AText rendering sha256: [0-9a-f]{64}\z/)
    when 5 then line.match?(/\ASection: \S/)
    when 6 then line.match?(/\APages: [1-9]\d*(?:-[1-9]\d*)?\z/)
    when 7 then line.match?(/\ALines: [1-9]\d*-[1-9]\d*\z/)
    when 8 then line.match?(/\AOmitted lines: \S/)
    else false
    end
  end

  def source_line?(line, spec_file, title)
    spec_file.is_a?(String) && title.is_a?(String) && line == "Source: #{spec_file} (#{title})"
  end

  def check_header_sha(name, fields, spec_sha, text_sha, offenses)
    if fields[:source_sha].nil?
      offenses << "#{name}: missing Source sha256"
    elsif fields[:source_sha] != spec_sha
      offenses << "#{name}: Source sha256 does not match the lock"
    end
    if fields[:text_sha].nil?
      offenses << "#{name}: missing Text rendering sha256"
    elsif fields[:text_sha] != text_sha
      offenses << "#{name}: Text rendering sha256 does not match the lock"
    end
  end

  def range_offenses(name, fields, body, source_lines, offenses)
    if source_lines.nil?
      offenses << "#{name}: text rendering unavailable"
      return
    end

    range = fields[:lines]
    if range.nil?
      offenses << "#{name}: missing Lines"
      return
    end

    first, last = range
    unless first >= 1 && last >= first && last <= source_lines.size
      offenses << "#{name}: Lines #{first}-#{last} are outside the text rendering"
      return
    end

    apply_omitted_rules(name, fields, first, last, body, source_lines, offenses)
    section_bound_offenses(name, fields[:section], first, last, body, source_lines, offenses)
    pages_offenses(name, fields[:pages], first, last, source_lines, offenses)
  end

  def apply_omitted_rules(name, fields, first, last, body, source_lines, offenses)
    if fields[:omitted_raw].nil?
      offenses << "#{name}: missing Omitted lines"
      return
    end
    unless fields[:omitted_valid]
      offenses << "#{name}: Omitted lines must be none or a list of line numbers"
      return
    end

    omitted = fields[:omitted] || []
    omitted_reason_offenses(name, fields[:omitted_raw], offenses)
    omitted_offenses(name, omitted, first, last, source_lines, offenses)
    owner_omission_offenses(name, omitted, first, last, source_lines, offenses)
    body_offenses(name, body, first, last, omitted, source_lines, offenses)
  end

  def header_fields(header)
    fields = {}
    header.each_line { |line| assign_header_field(fields, line.chomp) }
    fields
  end

  def assign_header_field(fields, line)
    if (match = line.match(/\ASource sha256: ([0-9a-f]{64})\z/))
      fields[:source_sha] = match[1]
    elsif (match = line.match(/\AText rendering sha256: ([0-9a-f]{64})\z/))
      fields[:text_sha] = match[1]
    elsif (match = line.match(/\ASection: (.+)\z/))
      fields[:section] = match[1]
    elsif (match = line.match(/\APages: ([1-9]\d*(?:-[1-9]\d*)?)\z/))
      fields[:pages] = match[1]
    elsif (match = line.match(/\ALines: ([1-9]\d*)-([1-9]\d*)\z/))
      fields[:lines] = [ match[1].to_i, match[2].to_i ]
    elsif (match = line.match(/\AOmitted lines: (.+)\z/))
      fields[:omitted_raw] = match[1]
      fields[:omitted_valid] = valid_omitted_value?(match[1])
      fields[:omitted] = parse_omitted(match[1]) if fields[:omitted_valid]
    end
  end

  def valid_omitted_value?(raw)
    raw.match?(OMITTED_NONE) || raw.match?(OMITTED_LIST)
  end

  def parse_omitted(raw)
    return [] if raw.match?(OMITTED_NONE)

    raw.sub(/\s*\([^)]*\)\z/, "").split(",").map { |part| part.strip.to_i }
  end

  # Valid forms are `none` with no reason, or a line list with exactly OMITTED_REASON.
  # Any other parenthetical is an offense, as is a line list with no reason.
  def omitted_reason_offenses(name, raw, offenses)
    reason = raw[/\s*(\([^)]*\))\z/, 1]
    return if raw == "none"
    return if reason == OMITTED_REASON && raw.match?(OMITTED_LIST)

    offenses << "#{name}: Omitted lines reason must be #{OMITTED_REASON}"
  end

  def omitted_offenses(name, omitted, first, last, source_lines, offenses)
    block = owner_block_lines(source_lines, first, last)
    omitted.each do |line_no|
      if line_no < first || line_no > last
        offenses << "#{name}: omitted line #{line_no} is outside Lines #{first}-#{last}"
        next
      end
      next if block.include?(line_no)

      offenses << "#{name}: omitted line #{line_no} is not in an Owner and Contact block"
    end
  end

  def owner_omission_offenses(name, omitted, first, last, source_lines, offenses)
    owner_block_lines(source_lines, first, last).each do |line_no|
      next if omitted.include?(line_no)

      offenses << "#{name}: line #{line_no} in an Owner and Contact block is not in Omitted lines"
    end
  end

  # Lines after an Owner and Contact heading, up to but not including the
  # first empty line or heading line, that fall inside Lines a..b.
  def owner_block_lines(source_lines, first, last)
    lines = []
    source_lines.each_with_index do |line, index|
      next unless line.match?(OWNER_CONTACT)

      cursor = index + 2
      while cursor <= source_lines.size
        text = source_lines[cursor - 1]
        break if owner_block_boundary?(text)

        lines << cursor if cursor >= first && cursor <= last
        cursor += 1
      end
    end
    lines
  end

  def owner_block_boundary?(text)
    text.nil? || text.strip.empty? || text.match?(NEXT_SECTION)
  end

  def section_bound_offenses(name, section, first, last, body, source_lines, offenses)
    if section.nil?
      offenses << "#{name}: missing Section"
      return
    end

    numbers = section_numbers(section)
    if numbers.empty?
      offenses << "#{name}: Section has no section number"
      return
    end

    start_line = source_lines[first - 1]
    unless start_line.match?(/\A#{Regexp.escape(numbers[0])}\s/)
      offenses << "#{name}: source line #{first} does not start with section #{numbers[0]}"
    end
    numbers[1..].each do |number|
      next if body_has_section_heading?(body, number)

      offenses << "#{name}: section #{number} heading is not in the body"
    end
    section_title_offenses(name, section, first, last, source_lines, offenses)
    section_overrun_offenses(name, numbers, body, offenses)
    check_section_end(name, numbers, last, source_lines, offenses)
  end

  def section_title_offenses(name, section, first, last, source_lines, offenses)
    parts = section_parts(section)
    if parts.size > 1 && parts.all? { |part| part.match?(SECTION_NUMBER) }
      unless collapse_whitespace(source_lines[first - 1]) == parts[0]
        offenses << "#{name}: Section does not match the source heading"
      end
      parts[1..].each do |part|
        next if heading_text_in_range?(source_lines, first, last, part)

        offenses << "#{name}: Section does not match the source heading"
      end
      return
    end

    return if section == collapse_whitespace(source_lines[first - 1])

    offenses << "#{name}: Section does not match the source heading"
  end

  def heading_text_in_range?(source_lines, first, last, text)
    (first..last).any? do |line_no|
      line = source_lines[line_no - 1]
      line.match?(NEXT_SECTION) && collapse_whitespace(line) == text
    end
  end

  def collapse_whitespace(text)
    text.to_s.gsub(/\s+/, " ").strip
  end

  def section_overrun_offenses(name, numbers, body, offenses)
    body.each_line do |line|
      match = line.match(HEADING_NUMBER)
      next unless match

      number = match[1]
      next if numbers.any? { |declared| number == declared || number.start_with?("#{declared}.") }

      offenses << "#{name}: heading #{number} is outside the declared section"
    end
  end

  def body_has_section_heading?(body, number)
    body.each_line.any? { |line| line.match?(/\A#{Regexp.escape(number)}\s/) }
  end

  def check_section_end(name, numbers, last, source_lines, offenses)
    next_line = source_lines[last]
    if next_line.nil?
      offenses << "#{name}: source line #{last + 1} is missing"
      return
    end
    unless next_line.match?(NEXT_SECTION)
      offenses << "#{name}: source line #{last + 1} is not the next section heading"
      return
    end

    numbers.each do |number|
      next unless next_line.start_with?("#{number}.")

      offenses << "#{name}: source line #{last + 1} is a subsection of #{number}"
    end
  end

  def section_parts(section)
    section.to_s.split(/\s*;\s*/)
  end

  def section_numbers(section)
    parts = section_parts(section)
    if parts.size > 1
      numbers = parts.map { |part| part[SECTION_NUMBER, 1] }
      return numbers if numbers.all?
    end

    number = section.to_s[SECTION_NUMBER, 1]
    number ? [ number ] : []
  end

  def pages_offenses(name, pages, first, last, source_lines, offenses)
    expected = pages_label(page_number(source_lines, first), page_number(source_lines, last))
    if pages.nil?
      offenses << "#{name}: missing Pages"
    elsif pages != expected
      offenses << "#{name}: Pages is #{pages} but the rendering spans #{expected}"
    end
  end

  def pages_label(first_page, last_page)
    first_page == last_page ? first_page.to_s : "#{first_page}-#{last_page}"
  end

  # `Pages:` is the PDF page index (form-feed count), not the printed folio.
  def page_number(source_lines, line_no)
    1 + source_lines[0, line_no].sum { |line| line.count("\f") }
  end

  def body_offenses(name, body, first, last, omitted, source_lines, offenses)
    kept = (first..last).reject { |line_no| omitted.include?(line_no) }
    expected = "#{kept.map { |line_no| source_lines[line_no - 1] }.join("\n")}\n"
    return if body == expected

    offenses << "#{name}: body does not match rendering lines #{first}-#{last}"
  end

  def source_lines_for(evidence_dir, text_file, offenses)
    path = rendered_text_path(evidence_dir, text_file, offenses)
    return nil if path.nil?

    text = read_utf8(path)
    if text.nil?
      offenses << "#{File.basename(text_file)}: missing or unreadable"
      return nil
    end

    split_lines(text)
  end

  def split_lines(text)
    parts = text.split("\n", -1)
    parts.pop if text.end_with?("\n")
    parts
  end

  def split_header_body(text)
    header, body = text.split("\n\n", 2)
    [ header, body ]
  end

  def citation_file_offenses(path, extracts)
    name = File.basename(path)
    text = read_utf8(path)
    return [ "#{name}: missing or unreadable" ] if text.nil?

    offenses = []
    cited = text.scan(V26_EXTRACT).flatten.uniq
    offenses << "#{name}: cites no evidence/crs-v26/spec extract" if cited.empty?
    cited.each do |extract|
      next if extracts.key?(extract)

      offenses << "#{name}: cites unlocked v26 extract #{extract}"
    end
    stem_citation_offenses(name, cited, extracts, offenses)
    v25_citation_offenses(name, text, offenses)
    parent_segment_offenses(name, text, offenses)
    offenses
  end

  def stem_citation_offenses(name, cited, extracts, offenses)
    required = "#{File.basename(name, '.*').tr('_', '-')}.txt"
    return if extracts.key?(required) && cited.include?(required)

    offenses << "#{name}: own extract #{required} is not cited"
  end

  # A "## CRS 26.0 delta" heading (trailing whitespace ignored) opens a region on the
  # following lines. The region runs up to, but not including, the next line that
  # starts a level-1 or level-2 heading (`# ` or `## `). `###` and deeper stay inside.
  def v25_citation_offenses(name, text, offenses)
    in_delta = false
    text.each_line.with_index(1) do |line, lineno|
      in_delta = false if in_delta && closes_v25_delta?(line)
      v25_line_offenses(name, line, lineno, offenses) unless v25_line_allowed?(line, in_delta)
      in_delta = true if line.rstrip == DELTA_HEADING
    end
  end

  def v25_line_allowed?(line, in_delta)
    in_delta || line.match?(V25_LOCK_TOKEN)
  end

  def closes_v25_delta?(line)
    line.start_with?("# ", "## ")
  end

  def v25_line_offenses(name, line, lineno, offenses)
    [ V25_PATH, V25_PROSE ].each do |pattern|
      append_v25_matches(name, line, lineno, pattern, offenses)
    end
  end

  def append_v25_matches(name, line, lineno, pattern, offenses)
    cursor = 0
    while (match = line.match(pattern, cursor))
      offenses << "#{name}:#{lineno} cites v25 as current: #{match[0]}"
      cursor = match.end(0)
    end
  end

  def parent_segment_offenses(name, text, offenses)
    text.scan(%r{evidence/[^\s`]+}) do |path|
      next unless path.split("/").include?("..")

      offenses << "#{name}: evidence path contains .."
    end
  end

  def read_binary(path)
    File.binread(path)
  rescue SystemCallError
    nil
  end

  def read_utf8(path)
    bytes = read_binary(path)
    return nil if bytes.nil?

    text = bytes.force_encoding(Encoding::UTF_8)
    text.valid_encoding? ? text : nil
  end

  def sha256_of(path)
    Digest::SHA256.file(path).hexdigest
  rescue SystemCallError
    nil
  end
end
