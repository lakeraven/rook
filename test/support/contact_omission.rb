# frozen_string_literal: true

require "open3"

# Omits owner and contact lines from CRS source text (rook#245). The repository
# holds no real people's names, even when the source document is public. Each
# omitted line keeps its leading whitespace and is followed by MARKER, so line
# and page structure stay readable. `offenses` is the fail-closed lint: a
# missing or empty root is an offense, never a pass.
module ContactOmission
  MARKER = "[owner and contact omitted]"
  OWNER_HEADING = /\A(?:\d+(?:\.\d+)*\s+)?Owner and Contact\z/
  CONTACT_HEADING = "Contact Information"
  SECTION_HEADING = /\A\d+(?:\.\d+)*\s+\S/
  FOOTER_PREFIX = "National GPRA/GPRAMA Report"
  LEADING_SPACE = /\A[ \t\f]*/
  EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/
  PHONE = /\(?\b\d{3}\)?[ .-]\d{3}-\d{4}\b/

  module_function

  def omit(text)
    lines = text.lines
    omitted = omitted_indexes(lines)
    lines.each_with_index.map { |line, index| omitted.include?(index) ? marker_line(line) : line }.join
  end

  def render(pdf_path)
    out, err, status = Open3.capture3("pdftotext", "-layout", pdf_path.to_s, "-")
    raise "pdftotext failed for #{pdf_path}: #{err.strip}" unless status.success?

    omit(out)
  end

  def offenses(root)
    files = Dir.glob("**/*.txt", base: root).sort
    return [ "#{root}: no .txt files to lint" ] unless File.directory?(root) && files.any?

    files.flat_map { |relative| file_offenses(relative, File.read(File.join(root, relative))) }
  end

  def omitted_indexes(lines)
    indexes = []
    lines.each_with_index do |line, index|
      stripped = line.strip
      indexes.concat(block_indexes(lines, index + 1, :owner)) if stripped.match?(OWNER_HEADING)
      indexes.concat(block_indexes(lines, index + 1, :contact)) if stripped == CONTACT_HEADING
    end
    indexes.uniq
  end

  def block_indexes(lines, start, kind)
    stop = (start...lines.size).find { |index| block_end?(lines[index], kind) } || lines.size
    indexes = (start...stop).to_a
    kind == :contact ? indexes.reject { |index| lines[index].strip.empty? } : indexes
  end

  def block_end?(line, kind)
    return true if footer?(line) || line.match?(SECTION_HEADING)

    kind == :owner && line.strip.empty?
  end

  def footer?(line) = line.strip.delete_prefix("\f").start_with?(FOOTER_PREFIX)

  def marker_line(line)
    newline = line.end_with?("\n") ? "\n" : ""
    "#{line[LEADING_SPACE]}#{MARKER}#{newline}"
  end

  def file_offenses(relative, text)
    lines = text.lines
    omitted = omitted_indexes(lines)
    lines.each_with_index.filter_map do |line, index|
      next if line.strip.delete_prefix("\f").strip == MARKER

      reason = offense_reason(line, omitted.include?(index))
      "#{relative}:#{index + 1}: #{reason}" if reason
    end
  end

  def offense_reason(line, owner_or_contact)
    return "Owner or Contact line is not the omission marker" if owner_or_contact
    return "line contains an e-mail address" if line.match?(EMAIL)

    "line contains a phone number" if line.match?(PHONE)
  end
end
