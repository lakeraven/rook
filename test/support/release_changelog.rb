# frozen_string_literal: true

require "date"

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
  NO_MATCH_STATEMENT = "No measure is yet shown to match CRS."
  ALLOWED_PHRASE = "not yet shown to match CRS"
  CANONICAL_MEASURES_BULLET =
    /\A- Rook::Crs measures \(built, not yet shown to match CRS\): (?<names>.+)\.\z/
  PROVENANCE_KEYS = %w[crs_version bgp_build twin_image].freeze
  PROVENANCE_BULLET =
    /\A(?<name>.+?) \(CRS (?<crs_version>.+?), BGP build (?<bgp_build>.+?), twin image (?<twin_image>.+)\)\z/
  ROOK_CRS_CONSTANT = /Rook::Crs(?:::[A-Za-z0-9_]+)*/
  HTML_ENTITY = /&(?:#\d+|#x[0-9A-Fa-f]+|\w+);/
  BACKSLASH_ESCAPE = /\\[^\s]/
  ALLOWED_SUBSECTION_NAMES = [
    "Added",
    "Changed",
    "Deprecated",
    "Removed",
    "Fixed",
    "Security",
    MATCHES_CRS_HEADING
  ].freeze

  class ValidationError < StandardError; end

  LineEntry = Data.define(:chomp, :lineno, :in_fence)

  def self.parse(text)
    new(text).parse
  end

  def self.validate!(
    text,
    proven_measures:,
    parity_measures:,
    golden_master: nil,
    current_version: Rook::VERSION
  )
    new(text).validate!(proven_measures: proven_measures,
                        parity_measures: parity_measures,
                        golden_master: golden_master,
                        current_version: current_version)
  end

  def self.validate_file!(
    path,
    proven_measures:,
    parity_measures:,
    golden_master: nil,
    current_version: Rook::VERSION
  )
    raise ValidationError, "CHANGELOG.md is missing at repository root" unless File.file?(path)

    validate!(
      File.read(path, encoding: "UTF-8"),
      proven_measures: proven_measures,
      parity_measures: parity_measures,
      golden_master: golden_master,
      current_version: current_version
    )
  end

  def self.validate_entry!(entry, proven_measures:, parity_measures:, golden_master: nil,
    current_version: Rook::VERSION)
    new("").validate_entry!(entry, proven_measures: proven_measures,
                                  parity_measures: parity_measures,
                                  golden_master: golden_master,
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

  # rook#255: the entry whose ### Matches CRS must list exactly the proven
  # measures. A released entry is history and is never rewritten, so when an
  # [Unreleased] entry comes first the current claims live there; otherwise
  # they live in the current-version entry.
  def self.claims_version(entries, current_version: Rook::VERSION)
    first = entries.first
    first && first[:version] == "Unreleased" ? "Unreleased" : current_version
  end

  def claims_entry(current_version: Rook::VERSION)
    entries = parse
    version = self.class.claims_version(entries, current_version: current_version)
    entries.find { |entry| entry[:version] == version }
  end

  def validate!(proven_measures:, parity_measures:, golden_master: nil, current_version: Rook::VERSION)
    physical_lines
    check_disallowed_markdown
    check_atx_headings
    entries = version_entries
    raise ValidationError, "CHANGELOG has no version entries" if entries.empty?

    check_version_headings(entries, current_version: current_version)
    claims_version = self.class.claims_version(entries, current_version: current_version)
    entries.each do |entry|
      validate_entry!(entry,
                      proven_measures: proven_measures,
                      parity_measures: parity_measures,
                      golden_master: golden_master,
                      current_version: current_version,
                      claims_version: claims_version)
    end
    check_preamble_blocks(parity_measures)
    entries
  end

  def validate_entry!(entry, proven_measures:, parity_measures:, current_version:, golden_master: nil,
    claims_version: current_version)
    proven = proven_measures.uniq
    if proven.size != proven_measures.size
      raise ValidationError, "proven measure list contains duplicates"
    end

    check_entry_subsections(entry)
    check_matches_crs_subsections(entry)

    matches_bullets = bullet_names_in_subsection(entry, MATCHES_CRS_LINE).map { |text| parse_claim(text).fetch(:name) }
    if matches_bullets.size != matches_bullets.uniq.size
      raise ValidationError, "CHANGELOG ### Matches CRS lists duplicate measure names"
    end

    validate_matches_crs_subsection(entry, proven_measures: proven, parity_measures: parity_measures,
                                           golden_master: golden_master, current_version: current_version,
                                           claims_version: claims_version)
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

      if chomp.match?(/[^\x00-\x7F]|\p{Cf}/)
        raise ValidationError, "CHANGELOG must be ASCII: non-ASCII or invisible character (line #{lineno})"
      end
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
      if chomp.include?("*")
        raise ValidationError, "CHANGELOG must not contain * (line #{lineno})"
      end
      if chomp.match?(HTML_ENTITY)
        raise ValidationError, "CHANGELOG must not contain HTML entities (line #{lineno})"
      end
      if chomp.match?(BACKSLASH_ESCAPE)
        raise ValidationError, "CHANGELOG must not contain backslash escapes (line #{lineno})"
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

  def check_atx_headings
    first_non_blank = false
    physical_lines.each do |entry|
      next if entry.in_fence

      chomp = entry.chomp
      next if chomp.strip.empty?

      if chomp.match?(/\A {1,3}#/)
        raise ValidationError,
              "CHANGELOG must not contain indented headings (line #{entry.lineno})"
      end

      unless first_non_blank
        first_non_blank = true
        unless chomp == TITLE_HEADING
          raise ValidationError,
                "CHANGELOG first non-blank line must be #{TITLE_HEADING.inspect} (line #{entry.lineno})"
        end
        next
      end

      idx = chomp.index(/[^\s]/)
      next unless idx && chomp[idx] == "#"

      rest = chomp[idx..]
      if rest == TITLE_HEADING
        raise ValidationError,
              "CHANGELOG #{TITLE_HEADING.inspect} must appear only as the first non-blank line " \
              "(line #{entry.lineno})"
      end
      next if rest.match?(VERSION_HEADING)
      next if rest.match?(LOOSE_VERSION_HEADING)
      next if rest.match?(SUBSECTION_HEADING)

      raise ValidationError,
            "CHANGELOG must not contain invalid heading #{rest.inspect} (line #{entry.lineno})"
    end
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

  def released_entries(entries)
    entries.reject { |e| e[:invalid_heading] || e[:version] == "Unreleased" }
  end

  def valid_release_date?(date_str)
    return false unless date_str&.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    year, month, day = date_str.split("-").map(&:to_i)
    return false unless Date.valid_date?(year, month, day)

    Date.strptime(date_str, "%Y-%m-%d")
    true
  rescue ArgumentError
    false
  end

  def check_version_headings(entries, current_version:)
    entries.each_with_index do |entry, idx|
      next unless entry[:version] == "Unreleased"

      if idx != 0
        raise ValidationError,
              "[Unreleased] may appear only as the first version entry (line #{entry[:start_lineno]})"
      end
    end

    released = released_entries(entries)
    current_count = released.count { |e| e[:version] == current_version }
    if current_count != 1
      raise ValidationError,
            "CHANGELOG must have exactly one entry for version #{current_version.inspect} (found #{current_count})"
    end

    first_released = released.first
    if first_released && first_released[:version] != current_version
      raise ValidationError,
            "first released CHANGELOG entry must be #{current_version.inspect} " \
            "(got #{first_released[:version].inspect})"
    end

    released.each_cons(2) do |newer, older|
      newer_v = gem_version_or_validation_error(newer[:version], newer[:start_lineno])
      older_v = gem_version_or_validation_error(older[:version], older[:start_lineno])
      next if newer_v > older_v

      raise ValidationError,
            "released CHANGELOG versions must be strictly descending " \
            "(#{newer[:version]} is not after #{older[:version]}, line #{older[:start_lineno]})"
    end

    entries.each do |entry|
      if entry[:invalid_heading]
        raise ValidationError,
              "invalid version heading #{entry[:loose].inspect} (line #{entry[:start_lineno]}): " \
              "expected ## [<semver>] - YYYY-MM-DD or ## [Unreleased]"
      end

      version = entry[:version]
      next if version == "Unreleased"

      gem_version_or_validation_error(version, entry[:start_lineno])

      heading_line = physical_lines.find { |e| e.lineno == entry[:start_lineno] }&.chomp
      unless heading_line&.match?(VERSION_HEADING_STRICT)
        raise ValidationError,
              "released version heading must be ## [<semver>] - YYYY-MM-DD (line #{entry[:start_lineno]})"
      end

      date = entry[:date]
      unless valid_release_date?(date)
        raise ValidationError,
              "released version #{version.inspect} has an invalid date #{date.inspect} " \
              "(line #{entry[:start_lineno]})"
      end
    end
  end

  def check_entry_subsections(entry)
    seen = []
    entry_lines(entry).each do |line_entry|
      chomp = line_entry.chomp
      match = chomp.match(SUBSECTION_HEADING)
      next unless match

      name = match[:name]
      unless ALLOWED_SUBSECTION_NAMES.include?(name)
        raise ValidationError,
              "CHANGELOG subsection ### #{name.inspect} is not allowed (line #{line_entry.lineno})"
      end
      if seen.include?(name)
        raise ValidationError,
              "CHANGELOG entry repeats subsection ### #{name} (line #{line_entry.lineno})"
      end

      seen << name
    end

    return if seen.include?(MATCHES_CRS_HEADING)

    raise ValidationError,
          "CHANGELOG entry #{entry[:version].inspect} must include ### Matches CRS " \
          "(line #{entry[:start_lineno]})"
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

  # A bullet is "<Measure> (CRS <v>, BGP build <b>, twin image <i>)". Anything
  # else is a bare measure name with no provenance.
  def parse_claim(text)
    match = text.match(PROVENANCE_BULLET)
    return { name: text, provenance: nil } unless match

    { name: match[:name], provenance: PROVENANCE_KEYS.to_h { |key| [ key, match[key] ] } }
  end

  def check_claim_provenance(claim, golden_master)
    name = claim.fetch(:name)
    expected = PROVENANCE_KEYS.to_h do |key|
      value = golden_master.respond_to?(:[]) ? golden_master[key] : nil
      if value.nil? || value.to_s.strip.empty?
        raise ValidationError,
              "CHANGELOG ### Matches CRS claims #{name.inspect} but the parity table golden_master has no #{key}"
      end

      [ key, value.to_s ]
    end

    provenance = claim.fetch(:provenance)
    if provenance.nil?
      raise ValidationError,
            "CHANGELOG ### Matches CRS bullet #{name.inspect} must name its recording: " \
            "(CRS #{expected["crs_version"]}, BGP build #{expected["bgp_build"]}, " \
            "twin image #{expected["twin_image"]})"
    end

    PROVENANCE_KEYS.each do |key|
      next if provenance.fetch(key) == expected.fetch(key)

      raise ValidationError,
            "CHANGELOG ### Matches CRS bullet #{name.inspect} #{key} #{provenance.fetch(key).inspect} " \
            "must equal the parity table's #{expected.fetch(key).inspect}"
    end
  end

  def validate_matches_crs_subsection(entry, proven_measures:, parity_measures:, current_version:,
    golden_master: nil, claims_version: current_version)
    proven_set = proven_measures.to_set
    parity_set = parity_measures.to_set
    claims = bullet_names_in_subsection(entry, MATCHES_CRS_LINE).map { |text| parse_claim(text) }
    matches_bullets = claims.map { |claim| claim.fetch(:name) }
    version = entry.fetch(:version)
    is_current = version == claims_version

    matches_bullets.each do |name|
      unless parity_set.include?(name)
        raise ValidationError,
              "CHANGELOG ### Matches CRS bullet #{name.inspect} is not a parity table measure"
      end
      next if proven_set.include?(name)

      raise ValidationError,
            "CHANGELOG ### Matches CRS bullet #{name.inspect} is not in the proven measure set"
    end

    claims.each { |claim| check_claim_provenance(claim, golden_master) }

    if is_current && proven_measures.sort != matches_bullets.sort
      raise ValidationError,
            "CHANGELOG ### Matches CRS bullets must equal parity-proven measures " \
            "(expected #{proven_measures.inspect}, got #{matches_bullets.inspect})"
    end

    non_bullet_lines = []
    each_line_in_subsection(entry, MATCHES_CRS_LINE) do |line_entry|
      chomp = line_entry.chomp
      next if chomp.strip.empty?
      next if chomp.match?(CANONICAL_BULLET)

      non_bullet_lines << line_entry
    end

    if matches_bullets.any?
      unless non_bullet_lines.empty?
        lineno = non_bullet_lines.first.lineno
        raise ValidationError,
              "CHANGELOG ### Matches CRS must not contain prose when listing bullets (line #{lineno})"
      end
      return
    end

    body_line_texts = []
    each_line_in_subsection(entry, MATCHES_CRS_LINE) do |line_entry|
      body_line_texts << line_entry.chomp
    end
    matches_body = join_non_blank_lines(body_line_texts)
    unless matches_body == NO_MATCH_STATEMENT
      raise ValidationError,
            "CHANGELOG ### Matches CRS must be canonical bullets or exactly #{NO_MATCH_STATEMENT.inspect}"
    end
  end

  def join_non_blank_lines(lines)
    normalize_whitespace(lines.reject { |line| line.strip.empty? }.join(" "))
  end

  def normalize_whitespace(text)
    text.gsub(/[\u00A0\u2007\u202F\s]+/, " ").strip
  end

  def measure_mentioned?(text, measure_name)
    normalized_text = normalize_whitespace(text).downcase
    normalized_measure = normalize_whitespace(measure_name).downcase
    normalized_text.include?(normalized_measure)
  end

  def scrub_block_for_crs(text)
    normalized = normalize_whitespace(text)
    scrubbed = normalized.gsub(ALLOWED_PHRASE, "")
    scrubbed = scrubbed.gsub(ROOK_CRS_CONSTANT, "")
    normalize_whitespace(scrubbed)
  end

  def canonical_measures_bullet?(normalized_text, parity_measures)
    match = normalized_text.match(CANONICAL_MEASURES_BULLET)
    return false unless match

    names = match[:names].split(",").map(&:strip)
    return false if names.empty?
    return false if names.size != names.uniq.size

    parity_set = parity_measures.to_set
    names.all? { |name| parity_set.include?(name) }
  end

  def check_logical_block(original_text, parity_measures, lineno)
    return if original_text.strip.empty?

    normalized = normalize_whitespace(original_text)
    scrubbed = scrub_block_for_crs(original_text)
    if scrubbed.match?(/crs/i)
      raise ValidationError, "claims a CRS match outside Matches CRS (line #{lineno})"
    end

    return if canonical_measures_bullet?(normalized, parity_measures)

    if parity_measures.any? { |name| measure_mentioned?(normalized, name) }
      raise ValidationError,
            "parity measure must use canonical Rook::Crs measures bullet outside Matches CRS (line #{lineno})"
    end
  end

  def gem_version_or_validation_error(version, lineno)
    Gem::Version.new(version)
  rescue ArgumentError
    raise ValidationError,
          "invalid CHANGELOG version #{version.inspect} (line #{lineno}): expected a semver string"
  end

  def each_logical_block_in_lines(line_entries)
    i = 0
    lines = line_entries
    while i < lines.size
      line_entry = lines[i]
      chomp = line_entry.chomp
      if chomp.strip.empty?
        i += 1
        next
      end

      if chomp.match?(CANONICAL_BULLET)
        parts = [ chomp ]
        start_lineno = line_entry.lineno
        j = i + 1
        while j < lines.size
          nxt = lines[j].chomp
          break if nxt.strip.empty?
          break if nxt.match?(CANONICAL_BULLET)
          break if nxt.match?(SUBSECTION_HEADING)
          break if nxt.match?(SECTION_END_ATX)

          parts << nxt
          j += 1
        end
        yield parts.join(" "), start_lineno
        i = j
        next
      end

      parts = [ chomp ]
      start_lineno = line_entry.lineno
      j = i + 1
      while j < lines.size
        nxt = lines[j].chomp
        break if nxt.strip.empty?
        break if nxt.match?(CANONICAL_BULLET)
        break if nxt.match?(SUBSECTION_HEADING)
        break if nxt.match?(SECTION_END_ATX)

        parts << nxt
        j += 1
      end
      yield parts.join(" "), start_lineno
      i = j
    end
  end

  def lines_outside_matches_crs(entry)
    in_matches = false
    collected = []
    entry_lines(entry).each do |line_entry|
      chomp = line_entry.chomp
      if chomp == MATCHES_CRS_LINE
        in_matches = true
        next
      end
      if chomp.match?(SUBSECTION_HEADING) || chomp.match?(SECTION_END_ATX)
        in_matches = false
        next
      end
      next if in_matches

      collected << line_entry
    end
    collected
  end

  def check_entry_outside_matches_crs(entry, parity_measures)
    each_logical_block_in_lines(lines_outside_matches_crs(entry)) do |block_text, lineno|
      check_logical_block(block_text, parity_measures, lineno)
    end
  end

  def check_preamble_blocks(parity_measures)
    each_logical_block_in_lines(preamble_lines) do |block_text, lineno|
      check_logical_block(block_text, parity_measures, lineno)
    end
  end

  def entry_lines(entry)
    entry.fetch(:lines)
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
