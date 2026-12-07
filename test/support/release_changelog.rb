# frozen_string_literal: true

# Machine-checks CHANGELOG.md for rook#152 (test-only).
class ReleaseChangelog
  TITLE_HEADING = "# Changelog"
  VERSION_HEADING = /\A## \[(?<version>[^\]]+)\](?:\s*-\s*(?<date>\d{4}-\d{2}-\d{2}))?\s*\z/
  VERSION_HEADING_STRICT =
    /\A## \[(?<version>[^\]]+)\]\s*-\s*(?<date>\d{4}-\d{2}-\d{2})\s*\z/
  LOOSE_VERSION_HEADING = /\A## (?<rest>.+)\z/
  SUBSECTION_HEADING = /\A### (?<name>.+)\z/
  SECTION_END_ATX = /\A(?:# |## )/
  MATCHES_CRS_HEADING = "Matches CRS"
  MATCHES_CRS_LINE = "### Matches CRS"
  CANONICAL_BULLET = /\A- (?<name>[^\s].*)\s*\z/
  FENCE_INDENT = /\A {0,3}/
  NUMBERED_LIST_ITEM = /\A\d+[.)](?:\s|\z)/
  SETEXT_UNDERLINE = /\A(?:=|-){3,}\s*\z/
  CRS_MATCH_PHRASE = /\bmatch(?:es|ed|ing)?\s+CRS\b/i
  NOT_YET_SHOWN = /not yet shown to /i
  NOT_YET_MATCH_CRS = /not yet shown to match CRS/i

  class ValidationError < StandardError; end

  LineEntry = Data.define(:chomp, :lineno, :in_fence)

  def self.parse(text)
    new(text).parse
  end

  def self.validate!(
    text,
    proven_measures:,
    parity_measures:,
    current_version: Rook::VERSION
  )
    new(text).validate!(proven_measures: proven_measures,
                        parity_measures: parity_measures,
                        current_version: current_version)
  end

  def self.validate_file!(
    path,
    proven_measures:,
    parity_measures:,
    current_version: Rook::VERSION
  )
    raise ValidationError, "CHANGELOG.md is missing at repository root" unless File.file?(path)

    validate!(
      File.read(path, encoding: "UTF-8"),
      proven_measures: proven_measures,
      parity_measures: parity_measures,
      current_version: current_version
    )
  end

  def self.validate_entry!(entry, proven_measures:, parity_measures:, current_version: Rook::VERSION)
    new("").validate_entry!(entry, proven_measures: proven_measures,
                                  parity_measures: parity_measures,
                                  current_version: current_version)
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
    parse.find { |entry| entry.fetch(:version) != "Unreleased" } || parse.first
  end

  def validate!(proven_measures:, parity_measures:, current_version: Rook::VERSION)
    physical_lines
    check_disallowed_markdown
    check_title_heading
    entries = version_entries
    raise ValidationError, "CHANGELOG has no version entries" if entries.empty?

    check_version_headings(entries, current_version: current_version)
    entries.each do |entry|
      validate_entry!(entry,
                      proven_measures: proven_measures,
                      parity_measures: parity_measures,
                      current_version: current_version)
    end
    check_preamble_crs_claims(parity_measures)
    entries
  end

  def validate_entry!(entry, proven_measures:, parity_measures:, current_version:)
    proven = proven_measures.uniq
    if proven.size != proven_measures.size
      raise ValidationError, "proven measure list contains duplicates"
    end

    check_matches_crs_subsections(entry)
    matches_sections = matches_crs_subsection_indices(entry)
    if entry.fetch(:version) == current_version && matches_sections.size != 1
      raise ValidationError,
            "CHANGELOG entry #{current_version.inspect} must have exactly one ### Matches CRS " \
            "(found #{matches_sections.size})"
    end

    matches_bullets = bullet_names_in_subsection(entry, MATCHES_CRS_LINE)
    if matches_bullets.size != matches_bullets.uniq.size
      raise ValidationError, "CHANGELOG ### Matches CRS lists duplicate measure names"
    end

    is_current = entry.fetch(:version) == current_version
    is_unreleased = entry.fetch(:version) == "Unreleased"
    has_matches = matches_sections.any?

    if (is_current || is_unreleased) && has_matches
      if is_current
        if proven.sort != matches_bullets.sort
          raise ValidationError,
                "CHANGELOG ### Matches CRS bullets must equal parity-proven measures " \
                "(expected #{proven.inspect}, got #{matches_bullets.inspect})"
        end
      elsif (matches_bullets - proven).any?
        raise ValidationError,
              "CHANGELOG [Unreleased] ### Matches CRS bullets must be a subset of proven measures"
      end

      if proven.empty? && matches_bullets.any?
        raise ValidationError, "CHANGELOG ### Matches CRS must have no bullets when no measure is proven"
      end

      if matches_bullets.empty?
        body = subsection_body(entry, MATCHES_CRS_LINE)
        unless body.match?(/No measure/i)
          raise ValidationError,
                "CHANGELOG ### Matches CRS must state absence of proof (sentence containing \"No measure\")"
        end
      end

      validate_matches_crs_body(entry, parity_measures)
    end

    check_entry_outside_matches_crs(entry, parity_measures)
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

  def check_disallowed_markdown
    physical_lines.each do |entry|
      chomp = entry.chomp
      lineno = entry.lineno

      if fence_opener?(chomp)
        raise ValidationError, "CHANGELOG must not contain fenced code blocks (line #{lineno})"
      end

      next if entry.in_fence

      if chomp.include?("<!--") || chomp.match?(/<\/?[a-zA-Z]/)
        raise ValidationError, "CHANGELOG must not contain HTML (line #{lineno})"
      end
      if chomp.match?(/\A\|/)
        raise ValidationError, "CHANGELOG must not contain table rows (line #{lineno})"
      end
      if chomp.match?(SETEXT_UNDERLINE)
        raise ValidationError, "CHANGELOG must not contain setext heading underlines (line #{lineno})"
      end
      if chomp.match?(NUMBERED_LIST_ITEM)
        raise ValidationError, "CHANGELOG must not contain ordered list items (line #{lineno})"
      end
      if chomp.match?(/\A[\*\+] /)
        raise ValidationError, "CHANGELOG must not contain * or + bullets (line #{lineno})"
      end
      if chomp.match?(/\A +\* /) || chomp.match?(/\A +- /)
        raise ValidationError, "CHANGELOG must not contain indented bullets (line #{lineno})"
      end
      if chomp.match?(/\A>/)
        raise ValidationError, "CHANGELOG must not contain block quotes (line #{lineno})"
      end
      if chomp.match?(/\A#{Regexp.escape("#" * 4)} /)
        raise ValidationError, "CHANGELOG must not use headings deeper than ### (line #{lineno})"
      end
    end
  end

  def check_title_heading
    title_lines = physical_lines.select { |e| e.chomp == TITLE_HEADING }
    if title_lines.size != 1
      raise ValidationError,
            "CHANGELOG must contain exactly one #{TITLE_HEADING.inspect} heading (found #{title_lines.size})"
    end
    return if title_lines.first.lineno == 1

    raise ValidationError,
          "CHANGELOG #{TITLE_HEADING.inspect} must be the first line (found line #{title_lines.first.lineno})"
  end

  def version_entries
    entries = []
    current = nil
    preamble = []
    seen_version = false

    physical_lines.each do |entry|
      chomp = entry.chomp
      if (match = chomp.match(VERSION_HEADING))
        seen_version = true
        entries << current if current
        current = {
          version: match[:version],
          date: match[:date],
          start_lineno: entry.lineno,
          lines: [],
          preamble: false
        }
        next
      end

      if (loose = chomp.match(LOOSE_VERSION_HEADING)) && !chomp.match?(VERSION_HEADING)
        seen_version = true
        entries << current if current
        current = {
          version: nil,
          loose: loose[:rest],
          start_lineno: entry.lineno,
          lines: [],
          preamble: false,
          invalid_heading: true
        }
        next
      end

      if current
        current[:lines] << entry
      elsif !seen_version && chomp != TITLE_HEADING && !chomp.match?(/\A# /)
        preamble << entry
      end
    end
    entries << current if current
    @preamble_lines = preamble
    entries
  end

  def preamble_lines
    version_entries unless @preamble_lines
    @preamble_lines
  end

  def check_version_headings(entries, current_version:)
    entries.each_with_index do |entry, idx|
      next unless entry[:version] == "Unreleased"

      if idx != 0
        raise ValidationError,
              "[Unreleased] may appear only as the first version entry (line #{entry[:start_lineno]})"
      end
    end

    first_released = entries.find { |e| !e[:invalid_heading] && e[:version] != "Unreleased" }
    if first_released && first_released[:version] != current_version
      raise ValidationError,
            "first released CHANGELOG entry must be #{current_version.inspect} " \
            "(got #{first_released[:version].inspect})"
    end

    entries.each do |entry|
      if entry[:invalid_heading]
        raise ValidationError,
              "invalid version heading #{entry[:loose].inspect} (line #{entry[:start_lineno]}): " \
              "expected ## [<semver>] - YYYY-MM-DD or ## [Unreleased]"
      end

      version = entry[:version]
      next if version == "Unreleased"

      heading_line = physical_lines.find { |e| e.lineno == entry[:start_lineno] }&.chomp
      unless heading_line&.match?(VERSION_HEADING_STRICT)
        raise ValidationError,
              "released version heading must be ## [<semver>] - YYYY-MM-DD (line #{entry[:start_lineno]})"
      end
    end
  end

  def check_matches_crs_subsections(entry)
    indices = matches_crs_subsection_indices(entry)
    if indices.size > 1
      lineno = entry_lines(entry)[indices[1]].lineno
      raise ValidationError, "CHANGELOG entry must have at most one ### Matches CRS (line #{lineno})"
    end

    entry_lines(entry).each do |line_entry|
      chomp = line_entry.chomp
      if chomp.match?(/\A#{Regexp.escape("#" * 4)} /)
        raise ValidationError, "CHANGELOG must not use headings deeper than ### (line #{line_entry.lineno})"
      end
      next unless chomp == "#### Matches CRS" || chomp.match?(/\A#### /)

      raise ValidationError, "CHANGELOG must not use headings deeper than ### (line #{line_entry.lineno})"
    end
  end

  def matches_crs_subsection_indices(entry)
    entry_lines(entry).each_with_index.filter_map do |line_entry, idx|
      idx if line_entry.chomp == MATCHES_CRS_LINE
    end
  end

  def validate_matches_crs_body(entry, parity_measures)
    parity_set = parity_measures.to_set
    each_line_in_subsection(entry, MATCHES_CRS_LINE) do |line_entry|
      chomp = line_entry.chomp
      next if chomp.strip.empty?

      if (match = chomp.match(CANONICAL_BULLET))
        name = match[:name]
        unless parity_set.include?(name)
          raise ValidationError,
                "CHANGELOG ### Matches CRS bullet #{name.inspect} is not a parity table measure " \
                "(line #{line_entry.lineno})"
        end
        next
      end

      unless prose_line?(chomp)
        raise ValidationError,
              "CHANGELOG ### Matches CRS has a line the checker does not allow (line #{line_entry.lineno})"
      end

      parity_measures.each do |measure|
        next unless chomp.include?(measure)

        raise ValidationError,
              "CHANGELOG ### Matches CRS prose must not name parity measures (line #{line_entry.lineno})"
      end
    end
  end

  def check_entry_outside_matches_crs(entry, parity_measures)
    in_matches = false
    entry_lines(entry).each do |line_entry|
      chomp = line_entry.chomp
      if chomp == MATCHES_CRS_LINE
        in_matches = true
        next
      end
      if chomp.match?(SUBSECTION_HEADING) || chomp.match?(SECTION_END_ATX)
        in_matches = false
      end
      next if in_matches
      next if chomp.strip.empty?

      check_crs_claim_line(chomp, line_entry.lineno, parity_measures)
    end
  end

  def check_preamble_crs_claims(parity_measures)
    preamble_lines.each do |line_entry|
      chomp = line_entry.chomp
      next if chomp.strip.empty?

      check_crs_claim_line(chomp, line_entry.lineno, parity_measures)
    end
  end

  def check_crs_claim_line(chomp, lineno, parity_measures)
    has_measure = parity_measures.any? { |name| chomp.include?(name) }
    has_crs_phrase = chomp.match?(CRS_MATCH_PHRASE)
    return unless has_measure || has_crs_phrase

    if has_crs_phrase && !crs_match_phrases_allowed?(chomp)
      raise ValidationError, "claims a CRS match outside Matches CRS (line #{lineno})"
    end

    return unless has_measure && !chomp.match?(NOT_YET_MATCH_CRS)

    raise ValidationError, "claims a CRS match outside Matches CRS (line #{lineno})"
  end

  def crs_match_phrases_allowed?(chomp)
    chomp.scan(CRS_MATCH_PHRASE) do
      match = Regexp.last_match
      prefix = chomp[0...match.begin(0)]
      return false unless prefix.match?(NOT_YET_SHOWN)
    end
    true
  end

  def prose_line?(chomp)
    return false if chomp.empty?
    return false if chomp.match?(CANONICAL_BULLET)
    return false if chomp.match?(NUMBERED_LIST_ITEM)
    return false if chomp.match?(/\A[\*\+>-]/)
    return false if chomp.match?(/\A\|/)
    return false if chomp.match?(SETEXT_UNDERLINE)
    return false if fence_opener?(chomp)

    true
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

      match = line_entry.chomp.match(CANONICAL_BULLET)
      next unless match

      names << match[:name]
    end
    names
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
