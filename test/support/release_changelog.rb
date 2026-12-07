# frozen_string_literal: true

# Parses CHANGELOG.md release entries for rook#152 (test-only).
class ReleaseChangelog
  VERSION_HEADING = /\A## \[(?<version>[^\]]+)\](?:\s*-\s*\d{4}-\d{2}-\d{2})?\s*\z/
  SUBSECTION_HEADING = /\A### /
  SECTION_END_ATX = /\A(?:# |## )/
  MATCHES_CRS_HEADING = "### Matches CRS"
  CANONICAL_BULLET = /\A- (?<name>[^\s].*)\s*\z/
  FENCE_INDENT = /\A {0,3}/

  class ValidationError < StandardError; end

  LineEntry = Data.define(:chomp, :lineno, :in_fence)

  def self.parse(text)
    new(text).parse
  end

  def initialize(text)
    @text = text
  end

  def parse
    physical_lines
    entries = version_entries
    raise ValidationError, "CHANGELOG has no version entries" if entries.empty?

    entries
  end

  def top_version_entry
    parse.first
  end

  def self.validate_file!(path, proven_measures:, parity_measures:)
    raise ValidationError, "CHANGELOG.md is missing at repository root" unless File.file?(path)

    entry = parse(File.read(path, encoding: "UTF-8")).first
    validate_entry!(entry, proven_measures: proven_measures, parity_measures: parity_measures)
    entry
  end

  def self.validate_entry!(entry, proven_measures:, parity_measures:)
    new("").validate_entry!(entry, proven_measures: proven_measures, parity_measures: parity_measures)
  end

  def validate_entry!(entry, proven_measures:, parity_measures:)
    proven = proven_measures.uniq
    if proven.size != proven_measures.size
      raise ValidationError, "proven measure list contains duplicates"
    end

    matches_bullets = bullet_names_in_subsection(entry, MATCHES_CRS_HEADING)
    if matches_bullets.size != matches_bullets.uniq.size
      raise ValidationError, "CHANGELOG ### Matches CRS lists duplicate measure names"
    end

    if proven.sort != matches_bullets.sort
      raise ValidationError,
            "CHANGELOG ### Matches CRS bullets must equal parity-proven measures " \
            "(expected #{proven.inspect}, got #{matches_bullets.inspect})"
    end

    if proven.empty?
      if matches_bullets.any?
        raise ValidationError, "CHANGELOG ### Matches CRS must have no bullets when no measure is proven"
      end
      body = subsection_body(entry, MATCHES_CRS_HEADING)
      unless body.match?(/No measure/i)
        raise ValidationError,
              "CHANGELOG ### Matches CRS must state absence of proof (sentence containing \"No measure\")"
      end
    end

    parity_set = parity_measures.to_set
    entry_bullets = all_bullets_in_entry(entry)
    entry_bullets.each do |name, locations|
      next unless parity_set.include?(name)
      next unless locations.include?(:matches_crs)
      next if proven.include?(name)

      raise ValidationError,
            "CHANGELOG lists #{name.inspect} under ### Matches CRS but the parity table does not prove it"
    end

    entry
  end

  private

  def physical_lines
    @physical_lines ||= begin
      state = { in_fence: false, marker: nil, fence_len: nil }
      @text.each_line.with_index(1).map do |line, lineno|
        chomp = line.chomp
        entry_in_fence = state[:in_fence]
        if state[:in_fence]
          if fence_closes?(chomp, state[:marker], state[:fence_len])
            state[:in_fence] = false
            state[:marker] = nil
            state[:fence_len] = nil
          end
        elsif fence_opener?(chomp)
          marker, len = fence_opener_marker(chomp)
          state[:in_fence] = true
          state[:marker] = marker
          state[:fence_len] = len
        end
        LineEntry.new(chomp: chomp, lineno: lineno, in_fence: entry_in_fence)
      end
    end
  end

  def version_entries
    entries = []
    current = nil
    physical_lines.each do |entry|
      if (match = entry.chomp.match(VERSION_HEADING))
        entries << current if current
        current = { version: match[:version], start_lineno: entry.lineno, lines: [] }
        next
      end

      current[:lines] << entry if current
    end
    entries << current if current
    entries
  end

  def entry_lines(entry)
    entry.fetch(:lines)
  end

  def subsection_body(entry, heading_line)
    lines = entry_lines(entry)
    start_idx = lines.index { |e| e.chomp == heading_line }
    return "" unless start_idx

    body = []
    lines[(start_idx + 1)..].each do |line_entry|
      break if line_entry.chomp.match?(SUBSECTION_HEADING) || line_entry.chomp.match?(SECTION_END_ATX)

      body << line_entry.chomp
    end
    body.join("\n")
  end

  def each_line_in_subsection(entry, heading_line)
    lines = entry_lines(entry)
    start_idx = lines.index { |e| e.chomp == heading_line }
    return unless start_idx

    lines[(start_idx + 1)..].each do |line_entry|
      break if line_entry.chomp.match?(SUBSECTION_HEADING) || line_entry.chomp.match?(SECTION_END_ATX)

      yield line_entry
    end
  end

  def bullet_names_in_subsection(entry, heading_line)
    names = []
    each_line_in_subsection(entry, heading_line) do |line_entry|
      next if line_entry.in_fence
      next if line_entry.chomp.strip.empty?

      if line_entry.chomp.include?("<!--")
        raise ValidationError,
              "CHANGELOG ### Matches CRS must not contain HTML comments (line #{line_entry.lineno})"
      end

      match = line_entry.chomp.match(CANONICAL_BULLET)
      next unless match

      names << match[:name]
    end
    names
  end

  def all_bullets_in_entry(entry)
    locations = Hash.new { |h, k| h[k] = [] }
    current_sub = nil
    entry_lines(entry).each do |line_entry|
      chomp = line_entry.chomp
      if chomp.match?(SUBSECTION_HEADING)
        current_sub = chomp.delete_prefix("### ").strip
        next
      end
      next if line_entry.in_fence
      next if chomp.strip.empty?
      next if fence_opener?(chomp)

      match = chomp.match(CANONICAL_BULLET)
      next unless match

      name = match[:name]
      locations[name] << (current_sub == "Matches CRS" ? :matches_crs : :other)
    end
    locations.transform_values(&:uniq)
  end

  def fence_line_body(chomp)
    chomp.sub(FENCE_INDENT, "")
  end

  def backtick_fence_opener?(chomp)
    body = fence_line_body(chomp)
    match = body.match(/\A(`{3,})(.*)\z/)
    return false unless match

    match[2].include?("`") ? false : true
  end

  def tilde_fence_opener?(chomp)
    fence_line_body(chomp).match?(/\A~{3,}/)
  end

  def fence_opener?(chomp)
    backtick_fence_opener?(chomp) || tilde_fence_opener?(chomp)
  end

  def fence_opener_marker(chomp)
    body = fence_line_body(chomp)
    if backtick_fence_opener?(chomp)
      len = body.match(/\A(`+)/)[1].length
      [ "`", len ]
    elsif tilde_fence_opener?(chomp)
      len = body.match(/\A(~+)/)[1].length
      [ "~", len ]
    end
  end

  def fence_closes?(chomp, marker_char, min_len)
    return false unless marker_char && min_len

    fence_line_body(chomp).match?(/\A#{Regexp.escape(marker_char)}{#{min_len},}\s*\z/)
  end
end
