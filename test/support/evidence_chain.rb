# frozen_string_literal: true

require "digest"
require "json"

# Evidence-station lint for CRS 26.0 extracts (rook#214). Each entry point
# returns offense strings and an empty array is clean. A missing lock, a
# missing key, or an unreadable file is an offense: never an exception, never
# a pass. Messages name the offending file's basename.
module EvidenceChain
  BANNER = "[EVIDENCE EXTRACT — do not edit by hand]"
  SHA256_ROW = /\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  OWNER_CONTACT = /\A\d+(?:\.\d+)+\s+Owner and Contact\s*\z/
  NEXT_SECTION = /\A\d+(?:\.\d+)*\s+\S/
  SECTION_NUMBER = /\A(\d+(?:\.\d+)*)/
  V26_EXTRACT = %r{evidence/crs-v26/spec/([\w-]+\.txt)}
  V25_PATH = %r{evidence/crs-v25/\S*}
  PDF_HEADING = "## The published PDF"
  LOCK_NAME = "evidence.lock.json"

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
    check_extract_pins(evidence_dir, extracts, offenses) unless extracts.nil?
    offenses
  end

  def extract_offenses(evidence_dir)
    offenses = []
    lock = parse_lock(File.join(evidence_dir, LOCK_NAME), offenses)
    return offenses if lock.nil?

    spec_sha = nested_string(lock, %w[spec_source sha256], offenses)
    text_sha = nested_string(lock, %w[spec_source text_rendering sha256], offenses)
    text_file = nested_string(lock, %w[spec_source text_rendering file], offenses)
    source_lines = text_file && source_lines_for(evidence_dir, text_file, offenses)
    extracts = lock["extracts"]
    unless extracts.is_a?(Hash)
      offenses << "#{LOCK_NAME}: missing extracts"
      return offenses
    end

    extracts.each_key do |name|
      path = File.join(evidence_dir, "spec", name)
      offenses.concat(one_extract_offenses(path, name, spec_sha, text_sha, source_lines))
    end
    offenses
  end

  def citation_offenses(paths, lock:)
    extracts = lock.is_a?(Hash) && lock["extracts"].is_a?(Hash) ? lock["extracts"] : {}
    Array(paths).flat_map { |path| citation_file_offenses(path, extracts) }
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

  def provenance_sha256s(evidence_dir, offenses)
    path = File.join(evidence_dir, "source", "PROVENANCE.md")
    text = read_utf8(path)
    if text.nil?
      offenses << "PROVENANCE.md: missing or unreadable"
      return [ nil, nil ]
    end

    heading = text.index(PDF_HEADING)
    if heading.nil?
      offenses << "PROVENANCE.md: missing #{PDF_HEADING}"
      return [ nil, nil ]
    end

    rows = text.scan(SHA256_ROW).flatten
    first_at = text.index(SHA256_ROW)
    pdf_sha = rows[0]
    if pdf_sha.nil? || first_at.nil? || first_at < heading
      offenses << "PROVENANCE.md: missing published PDF sha256 row"
      pdf_sha = nil
    end
    text_sha = rows[1]
    offenses << "PROVENANCE.md: missing text rendering sha256 row" if text_sha.nil?
    [ pdf_sha, text_sha ]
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
    unless file.is_a?(String) && !file.empty?
      offenses << "#{LOCK_NAME}: missing text_rendering.file"
      return
    end

    basename = File.basename(file)
    actual = sha256_of(File.join(evidence_dir, "source", basename))
    if actual.nil?
      offenses << "#{basename}: missing or unreadable"
    elsif rendering.key?("sha256") && actual != sha
      offenses << "#{basename}: sha256 does not match text_rendering.sha256"
    end
    if provenance_sha && rendering.key?("sha256") && sha != provenance_sha
      offenses << "#{LOCK_NAME}: text_rendering.sha256 does not match PROVENANCE.md"
    end
    return unless actual && provenance_sha && actual != provenance_sha

    offenses << "#{basename}: sha256 does not match PROVENANCE.md"
  end

  def check_extract_pins(evidence_dir, extracts, offenses)
    spec_dir = File.join(evidence_dir, "spec")
    extracts.each do |name, expected|
      basename = File.basename(name.to_s)
      actual = sha256_of(File.join(spec_dir, basename))
      if actual.nil?
        offenses << "#{basename}: missing or unreadable"
      elsif actual != expected
        offenses << "#{basename}: sha256 does not match evidence.lock.json"
      end
    end
    return unless File.directory?(spec_dir)

    Dir.children(spec_dir).sort.each do |name|
      next unless File.file?(File.join(spec_dir, name))
      next if extracts.key?(name)

      offenses << "unpinned extract #{name}"
    end
  end

  def one_extract_offenses(path, name, spec_sha, text_sha, source_lines)
    text = read_utf8(path)
    return [ "#{name}: missing or unreadable" ] if text.nil?

    offenses = []
    first = text.each_line.first&.chomp
    offenses << "#{name}: first line is not the evidence banner" unless first == BANNER

    header, body = split_header_body(text)
    if body.nil?
      offenses << "#{name}: missing extract body"
      body = ""
    end
    fields = header_fields(header)
    check_header_sha(name, fields, spec_sha, text_sha, offenses)
    range_offenses(name, fields, body, source_lines, offenses)
    offenses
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

    omitted = fields[:omitted]
    if fields[:omitted_raw].nil?
      offenses << "#{name}: missing Omitted lines"
      omitted = []
    end
    omitted_offenses(name, omitted, first, last, source_lines, offenses)
    section_bound_offenses(name, fields[:section], first, last, body, source_lines, offenses)
    pages_offenses(name, fields[:pages], first, last, source_lines, offenses)
    body_offenses(name, body, first, last, omitted, source_lines, offenses)
  end

  def header_fields(header)
    fields = {}
    header.each_line do |line|
      chomped = line.chomp
      assign_header_field(fields, chomped)
    end
    fields
  end

  def assign_header_field(fields, line)
    if (match = line.match(/\ASource sha256: ([0-9a-f]{64})\z/))
      fields[:source_sha] = match[1]
    elsif (match = line.match(/\AText rendering sha256: ([0-9a-f]{64})\z/))
      fields[:text_sha] = match[1]
    elsif (match = line.match(/\ASection: (.+)\z/))
      fields[:section] = match[1]
    elsif (match = line.match(/\APages: (\S+)\z/))
      fields[:pages] = match[1]
    elsif (match = line.match(/\ALines: (\d+)-(\d+)\z/))
      fields[:lines] = [ match[1].to_i, match[2].to_i ]
    elsif (match = line.match(/\AOmitted lines: (.+)\z/))
      fields[:omitted_raw] = match[1]
      fields[:omitted] = parse_omitted(match[1])
    end
  end

  def parse_omitted(raw)
    return [] if raw.match?(/\Anone(?:\s*\([^)]*\))?\s*\z/)

    raw.gsub(/\([^)]*\)/, "").scan(/\d+/).map(&:to_i)
  end

  def omitted_offenses(name, omitted, first, last, source_lines, offenses)
    omitted.each do |line_no|
      if line_no < first || line_no > last
        offenses << "#{name}: omitted line #{line_no} is outside Lines #{first}-#{last}"
        next
      end

      previous = line_no > 1 ? source_lines[line_no - 2] : nil
      next if previous&.match?(OWNER_CONTACT)

      offenses << "#{name}: omitted line #{line_no} is not the line after an Owner and Contact heading"
    end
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
    if numbers.size > 1 && !body_has_section_heading?(body, numbers[1])
      offenses << "#{name}: section #{numbers[1]} heading is not in the body"
    end
    check_section_end(name, numbers, last, source_lines, offenses)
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

  def section_numbers(section)
    parts = section.split(/\s*;\s*/, 2)
    if parts.size == 2
      first = parts[0][SECTION_NUMBER, 1]
      second = parts[1][SECTION_NUMBER, 1]
      return [ first, second ] if first && second
    end

    number = section[SECTION_NUMBER, 1]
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
    basename = File.basename(text_file)
    text = read_utf8(File.join(evidence_dir, "source", basename))
    if text.nil?
      offenses << "#{basename}: missing or unreadable"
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
    text.each_line.with_index(1) do |line, lineno|
      next unless line.include?("evidence/crs-v25/")
      next if line.include?("superseded")

      offenses << "#{name}:#{lineno} cites v25 as current: #{v25_path_on(line)}"
    end
    offenses
  end

  def v25_path_on(line)
    line[V25_PATH]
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
