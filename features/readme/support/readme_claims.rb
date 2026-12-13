# frozen_string_literal: true

module ReadmeHarness
  # Machine-checks README.md measure claims against a parity table hash (rook#151).
  #
  # Threat model (rook#207): this guards against an honest overclaim by a
  # maintainer. Markup crafted to hide a claim is out of scope.
  #
  # Known limit: a measure named only in a link destination (for example
  # `[this one](#controlling-high-blood-pressure)`) followed by a claim word
  # split by markup may not be read as a claim of that measure by the
  # per-section check.
  class ReadmeClaims
    HEADING_MATCHES = "## Matches CRS"
    HEADING_BUILT = "## Built, not yet shown to match CRS"
    HEADING_DESIGNED = "## Designed, not built"

    CANONICAL_HEADINGS = [ HEADING_MATCHES, HEADING_BUILT, HEADING_DESIGNED ].freeze

    PARITY_TABLE_REF = "features/parity/report/parity_table.md"
    SECTION_END_ATX = /\A(?:# |## )/
    CANONICAL_BULLET = /\A- [^\s].*\z/
    PRINTABLE_ASCII = /\A[ -~]+\z/
    NUMBERED_LIST_ITEM = /\A\d+[.)](?:\s|\z)/
    LINK_REFERENCE_DEF = /\A\[[^\]]+\]:/
    PROSE_FORBIDDEN_START = /\A(?:>|\||<|\[|-|\*|\+|#|=|_|~|```)/
    HTML_ENTITY = /&(?:#\d+|#x[0-9a-fA-F]+|[a-zA-Z]+);/

    # The golden master source the generator writes for a CRS recording.
    CRS_SOURCES = %w[crs].freeze
    # rook#207: a claim names the recording the table was compared against.
    PROVENANCE_KEYS = %w[crs_version bgp_build twin_image].freeze
    MATCHES_CRS = "matches CRS"
    CLAIM_BULLET =
      /\A(?<name>.+?) \(CRS (?<crs_version>.+?), BGP build (?<bgp_build>.+?), twin image (?<twin_image>.+)\)\z/
    NOT_YET_PHRASE = "not yet shown to match CRS"
    CLAIM_WORD = /\b(?:match(?:es|ed|ing)?|agree(?:s|d|ing)?|identical|equals?)\b/i
    CRS_WORD = /\bCRS\b/i
    NON_ASCII_OR_INVISIBLE = /[^\x00-\x7F]|\p{Cf}/
    LINK_SYNTAX = /!?\[([^\]]*)\]\([^)]*\)/
    SETEXT_UNDERLINE = /\A\s{0,3}(?:=+|-+)\s*\z/
    BULLET_LINE = /\A\s*- /
    NEVER_CRS_SOURCES = %w[fixture].freeze
    # Mirrors ParityHarness::PopulationRenderer::PLATFORMS.
    PLATFORMS = %w[rpms epic greenway ecw nextgen cerner].freeze

    HTML_COMMENT_OPEN = /<!--/
    HTML_COMMENT_CLOSE = /-->/
    HTML_TAG = /<\/?[a-zA-Z]/
    RAW_HTML_MSG = "README must not contain raw HTML"

    FENCE_INDENT = /\A {0,3}/

    class Error < StandardError; end

    class ValidationResult
      include Enumerable

      def initialize(matches_errors:, designed_errors:)
        @matches_errors = matches_errors
        @designed_errors = designed_errors
      end

      attr_reader :matches_errors, :designed_errors

      def each(&block)
        all_errors.each(&block)
      end

      def all_errors
        @matches_errors + @designed_errors
      end

      def empty?
        all_errors.empty?
      end

      def any?
        all_errors.any?
      end

      def join(separator = $,)
        all_errors.join(separator)
      end
    end

    def self.validate!(readme_text, table_hash, crs_sources: [])
      result = validate(readme_text, table_hash, crs_sources: crs_sources)
      raise Error, result.join("\n") if result.any?
    end

    def self.validate(readme_text, table_hash, crs_sources: [])
      new(readme_text, table_hash, crs_sources: crs_sources).run
    end

    # The measures a release may claim as matching CRS, in table order. This is
    # the one definition of "proven"; README validation uses it too.
    def self.proven_measures(table_hash, crs_sources:)
      new("", table_hash, crs_sources: crs_sources).proven_measures
    end

    def initialize(readme_text, table_hash, crs_sources: [])
      @readme = readme_text
      @table = table_hash
      @crs_sources = crs_sources
      @matches_errors = []
      @designed_errors = []
    end

    def run
      check_headings
      check_heading_order
      check_raw_html
      check_empty_measures
      check_duplicate_table_measures
      check_section_structure
      check_claims_outside_matches_bullets
      check_html_entities
      check_section_claims
      return result if @matches_errors.any?

      matches_body = section_body(HEADING_MATCHES)
      built_body = section_body(HEADING_BUILT)
      designed_body = section_body(HEADING_DESIGNED)

      claims = bullet_names(matches_body).map { |text| parse_claim(text) }
      matches_measures = claims.map { |claim| claim.fetch(:name) }
      built_measures = bullet_names(built_body)
      designed_bullets = bullet_names(designed_body)

      check_matches_section_metadata(matches_body)
      check_designed_bullet_prefixes(designed_bullets)
      check_designed_section_presence(designed_bullets)
      check_measure_partition(matches_measures, built_measures)
      check_proven_measures_listed(matches_measures)
      claims.each do |claim|
        check_claimed_measure(claim.fetch(:name))
        check_claim_provenance(claim)
      end

      result
    end

    def proven_measures
      table_measures.uniq.select { |name| claim_blockers(name).empty? }
    end

    private

    def result
      ValidationResult.new(matches_errors: @matches_errors, designed_errors: @designed_errors)
    end

    def normalized_heading_map
      @normalized_heading_map ||= CANONICAL_HEADINGS.to_h { |heading| [ normalize_heading_line(heading), heading ] }
    end

    NAMED_ENTITIES = { "&nbsp;" => "\u00A0", "&amp;" => "&", "&lt;" => "<", "&gt;" => ">",
                       "&quot;" => '"', "&apos;" => "'" }.freeze

    def decode_html_entities(text)
      text = text.gsub(/&#x([0-9a-fA-F]+);/) { [ ::Regexp.last_match(1).to_i(16) ].pack("U") }
      text = text.gsub(/&#(\d+);/) { [ ::Regexp.last_match(1).to_i ].pack("U") }
      text.gsub(/&[a-zA-Z]+;/) { |entity| NAMED_ENTITIES.fetch(entity.downcase, entity) }
    end

    # The one normalizer: entities decoded, links reduced to their text, markup
    # characters and escapes dropped, whitespace collapsed.
    def normalize_text(text, extra_delete: "")
      stripped = decode_html_entities(text).gsub(LINK_SYNTAX, "\\1")
      stripped = stripped.delete("\\")
      stripped = stripped.delete("*`_#{extra_delete}")
      stripped = stripped.gsub(/\p{Cf}/, "")
      stripped.gsub(/[\t\s\u00A0]+/, " ").strip
    end

    def normalize_heading_line(chomp)
      normalize_text(chomp, extra_delete: "#=").downcase
    end

    def check_headings
      counts = CANONICAL_HEADINGS.to_h { |heading| [ heading, 0 ] }

      physical_lines.each do |entry|
        norm = normalize_heading_line(entry[:chomp])
        canonical = normalized_heading_map[norm]
        next unless canonical

        if entry[:chomp] == canonical
          counts[canonical] += 1
        else
          @matches_errors << "README line #{entry[:lineno]} normalizes to measure heading #{canonical.inspect} " \
                             "but must match that heading exactly"
        end
      end

      CANONICAL_HEADINGS.each do |heading|
        count = counts[heading]
        if count.zero?
          @matches_errors << "README is missing heading #{heading.inspect}"
        elsif count > 1
          @matches_errors << "README heading #{heading.inspect} must appear exactly once (found #{count})"
        end
      end
    end

    def check_heading_order
      positions = CANONICAL_HEADINGS.filter_map do |heading|
        entry = physical_lines.find { |e| e[:chomp] == heading }
        entry&.dig(:lineno)
      end
      return unless positions.size == 3

      return if positions[0] < positions[1] && positions[1] < positions[2]

      @matches_errors << "README measure headings must appear in order: Matches CRS, then " \
                          "Built, not yet shown to match CRS, then Designed, not built"
    end

    def check_raw_html
      physical_lines.each do |entry|
        next if entry[:in_fence]

        chomp = entry[:chomp]
        next unless chomp.match?(HTML_COMMENT_OPEN) || chomp.match?(HTML_COMMENT_CLOSE) || chomp.match?(HTML_TAG)

        @matches_errors << "#{RAW_HTML_MSG} (line #{entry[:lineno]})"
      end
    end

    def check_empty_measures
      return unless @table.fetch("measures").empty?

      @matches_errors << "parity table measures must not be empty"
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

    def physical_lines
      @physical_lines ||= begin
        state = { in_fence: false, marker: nil, fence_len: nil }
        @readme.each_line.with_index(1).map do |line, lineno|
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
          { line: line, chomp: chomp, lineno: lineno, in_fence: entry_in_fence }
        end
      end
    end

    def section_boundary?(chomp)
      chomp.match?(SECTION_END_ATX)
    end

    def section_body(heading_line)
      start_entry = physical_lines.find { |entry| entry[:chomp] == heading_line }
      return "" unless start_entry

      body = []
      started = false
      physical_lines.each do |entry|
        started = true if entry.equal?(start_entry)
        next unless started
        next if entry.equal?(start_entry)

        break if section_boundary?(entry[:chomp])

        body << entry[:line]
      end
      body.join
    end

    def each_line_in_section(heading_line)
      start_entry = physical_lines.find { |entry| entry[:chomp] == heading_line }
      return unless start_entry

      started = false
      physical_lines.each do |entry|
        started = true if entry.equal?(start_entry)
        next unless started
        next if entry.equal?(start_entry)

        break if section_boundary?(entry[:chomp])

        yield entry[:chomp], entry[:lineno]
      end
    end

    def canonical_bullet?(chomp)
      chomp.match?(CANONICAL_BULLET) && chomp.match?(PRINTABLE_ASCII)
    end

    def prose_line?(chomp)
      return false if chomp.empty?
      return false if chomp.include?("\t") || chomp.match?(/\p{Cf}/)
      return false unless chomp.match?(PRINTABLE_ASCII)
      return false unless chomp.match?(/\A[a-zA-Z0-9`]/)
      return false if chomp.match?(NUMBERED_LIST_ITEM)
      return false if chomp.match?(PROSE_FORBIDDEN_START)
      return false if chomp.match?(LINK_REFERENCE_DEF)

      true
    end

    def section_display_name(heading_line)
      case heading_line
      when HEADING_MATCHES then "Matches CRS"
      when HEADING_BUILT then "Built, not yet shown to match CRS"
      when HEADING_DESIGNED then "Designed, not built"
      else heading_line
      end
    end

    def check_section_structure
      CANONICAL_HEADINGS.each do |heading|
        label = section_display_name(heading)
        seen_bullets = {}
        prev_nonblank_was_bullet = false
        each_line_in_section(heading) do |chomp, lineno|
          if chomp.strip.empty?
            prev_nonblank_was_bullet = false
            next
          end

          if fence_opener?(chomp)
            @matches_errors << "#{label} section must not contain fenced code blocks (line #{lineno})"
            prev_nonblank_was_bullet = false
            next
          end

          if chomp.include?("<") || chomp.match?(HTML_ENTITY)
            @matches_errors << "#{label} section must not contain HTML or entities (line #{lineno})"
            prev_nonblank_was_bullet = false
            next
          end

          if canonical_bullet?(chomp)
            name = chomp.sub(/\A- /, "")
            if seen_bullets[name]
              @matches_errors << "#{label} section lists #{name.inspect} more than once (line #{lineno})"
            else
              seen_bullets[name] = lineno
            end
            prev_nonblank_was_bullet = true
            next
          end

          if prose_line?(chomp)
            if prev_nonblank_was_bullet
              @matches_errors << "#{label} section must not use lazy line continuation after a bullet " \
                                 "(line #{lineno})"
            end
            prev_nonblank_was_bullet = false
            next
          end

          @matches_errors << "#{label} section has a line the checker does not allow (line #{lineno})"
          prev_nonblank_was_bullet = false
        end
      end
    end

    # rook#207: a match claim is only accepted as a bullet under "## Matches CRS".
    # Anywhere else, a logical block (normalized text) with a claim word and CRS
    # that names a parity table measure or carries a bullet, a stray "matches CRS"
    # heading, or a provenance-shaped bullet is an error. Non-ASCII or invisible
    # characters anywhere are an error.
    def check_claims_outside_matches_bullets
      exempt = {}
      each_line_in_section(HEADING_MATCHES) do |chomp, lineno|
        exempt[lineno] = true if chomp.start_with?("- ")
      end

      physical_lines.each do |entry|
        lineno = entry[:lineno]
        if entry[:chomp].match?(NON_ASCII_OR_INVISIBLE)
          @matches_errors << "README line #{lineno} contains a non-ASCII or invisible character"
        end
        next if exempt[lineno]

        check_rogue_heading(entry[:chomp], lineno)
        check_rogue_provenance_bullet(entry[:chomp], lineno)
      end

      logical_blocks(exempt).each { |block| check_outside_match_claim(block) }
    end

    # rook#207 round 3: any HTML entity anywhere in the README is an error.
    def check_html_entities
      physical_lines.each do |entry|
        next unless entry[:chomp].match?(HTML_ENTITY)

        @matches_errors << "README line #{entry[:lineno]} contains an HTML entity"
      end
    end

    CLAIM_PREFIX = /\b(?:match|agree|identical|equal)\w*/i
    LIST_ITEM_LINE = /\A\s*(?:[-*+]|\d+[.)])(?:\s|\z)/
    LINK_FULL = /!?\[([^\]]*)\]\(([^)]*)\)/

    # Links become their text plus destination and title, entities decoded.
    def expand_links(text)
      decode_html_entities(text).gsub(LINK_FULL) do
        dest = ::Regexp.last_match(2).gsub(/%20|-/, " ")
        " #{::Regexp.last_match(1)} #{dest} "
      end
    end

    # Markup becomes spaces, link destinations and titles stay as text. This
    # decides which measures are named; the claim word and CRS are tested on
    # markup-deleted text as well (see check_section_claim).
    def claim_text(text)
      out = expand_links(text)
      out = out.gsub("%20", " ").gsub(/[*_`\\\[\]()"'‘’“”]/, " ")
      out.gsub(/\p{Cf}/, "").gsub(/[\t\s ]+/, " ").strip
    end

    # Entities decoded, then only lowercase letters and digits kept, so no markup,
    # punctuation or line break can split a name.
    def squash(text)
      decode_html_entities(text).downcase.gsub(/[^a-z0-9]/, "")
    end

    def squashed_measures
      @squashed_measures ||= table_measures.uniq.to_h { |name| [ name, squash(name) ] }
    end

    # The one predicate for "this text names a measure": over-matching is fine.
    def named_measures(text)
      squashed = squash(text)
      squashed_measures.select { |_, norm| !norm.empty? && squashed.include?(norm) }.keys
    end

    # (title, lines) per section: "## " to the next "# " or "## ".
    def readme_sections
      sections = [ [ "(text before the first ## heading)", [] ] ]
      physical_lines.each do |entry|
        chomp = entry[:chomp]
        if !entry[:in_fence] && section_boundary?(chomp)
          sections << [ chomp, [] ]
        else
          sections.last[1] << chomp
        end
      end
      sections
    end

    def check_section_claims
      readme_sections.each do |title, lines|
        if title == HEADING_MATCHES
          check_matches_prose_names_no_measure(title, lines)
        else
          check_section_claim(title, lines)
        end
      end
    end

    def check_matches_prose_names_no_measure(title, lines)
      named = named_measures(lines.reject { |line| canonical_bullet?(line) }.join("\n"))
      return if named.empty?

      @matches_errors << "#{title.inspect} names #{named.map(&:inspect).join(", ")} outside its bullets"
    end

    def check_section_claim(title, lines)
      # The claim word and CRS are tested on markup-deleted text (normalize_text)
      # as well as on claim_text, so "ma*tch*es" and "C*RS*" are still seen;
      # word boundaries stay. For the claim-word test only, "_" becomes a space
      # instead of being deleted: CommonMark does not treat an intraword "_" as
      # emphasis, so "crs_match" and "exact_match" must not fuse into one word.
      not_yet = /#{Regexp.escape(NOT_YET_PHRASE)}/i
      joined = lines.join("\n")
      deleted = normalize_text(expand_links(joined)).gsub(not_yet, " ")
      claim_deleted = normalize_text(expand_links(joined).tr("_", " ")).gsub(not_yet, " ")
      remaining = claim_text(joined).gsub(not_yet, " ")
      return unless claim_deleted.match?(CLAIM_PREFIX) && "#{deleted}\n#{remaining}".match?(CRS_WORD)

      named = named_measures(remaining)
      return if named.empty? && lines.none? { |line| line.match?(LIST_ITEM_LINE) }

      subject = named.empty? ? "a list" : named.map(&:inspect).join(", ")
      @matches_errors << "README section #{title.inspect} claims #{subject} matches CRS outside the bullets " \
                         "under #{HEADING_MATCHES.inspect}"
    end

    # Runs of consecutive non-blank lines. A run ending in a heading (ATX or
    # setext) or a label line ending in ":" joins the run that follows it.
    def logical_blocks(exempt)
      runs = []
      current = []
      physical_lines.each do |entry|
        next if exempt[entry[:lineno]]

        if entry[:chomp].strip.empty?
          runs << current unless current.empty?
          current = []
        else
          # A top-level heading always starts a block of its own.
          if section_boundary?(entry[:chomp]) && !current.empty?
            runs << current
            current = []
          end
          current << entry
        end
      end
      runs << current unless current.empty?

      blocks = []
      carried = []
      runs.each do |run|
        carried += run
        next if carries_to_next_block?(carried)

        blocks << build_block(carried)
        carried = []
      end
      blocks << build_block(carried) unless carried.empty?
      blocks
    end

    def carries_to_next_block?(lines)
      last = lines.last[:chomp]
      return true if last.match?(/\A\s{0,3}\#{1,6}(?:\s|\z)/)
      return true if lines.size > 1 && last.match?(SETEXT_UNDERLINE)

      normalize_text(last).end_with?(":")
    end

    def build_block(lines)
      {
        lineno: lines.first[:lineno],
        text: normalize_text(lines.map { |entry| entry[:chomp] }.join(" ")),
        bullet: lines.any? { |entry| entry[:chomp].match?(BULLET_LINE) }
      }
    end

    def check_rogue_heading(chomp, lineno)
      return unless chomp.start_with?("## ") && !CANONICAL_HEADINGS.include?(chomp)
      return unless chomp.match?(/matches crs/i)

      @matches_errors << "README heading #{chomp.inspect} (line #{lineno}) claims a match outside the canonical " \
                         "#{HEADING_MATCHES.inspect} section"
    end

    def check_rogue_provenance_bullet(chomp, lineno)
      return unless chomp.start_with?("- ")

      match = chomp.sub(/\A- /, "").match(CLAIM_BULLET)
      return unless match

      @matches_errors << "README bullet for #{match[:name].inspect} (line #{lineno}) has claim provenance " \
                         "outside #{HEADING_MATCHES.inspect}"
    end

    def check_outside_match_claim(block)
      remaining = block[:text].gsub(/#{Regexp.escape(NOT_YET_PHRASE)}/i, "")
      return unless remaining.match?(CLAIM_WORD) && remaining.match?(CRS_WORD)

      named = named_measures(block[:text])
      return if named.empty? && !block[:bullet]

      subject = named.empty? ? "a list" : named.map(&:inspect).join(", ")
      @matches_errors << "README line #{block[:lineno]} claims #{subject} matches CRS outside the bullets " \
                         "under #{HEADING_MATCHES.inspect}"
    end

    def bullet_names(section_text)
      section_text.each_line.filter_map do |line|
        match = line.match(/\A- (.+?)\s*\z/)
        match&.[](1)
      end
    end

    def table_measures
      @table_measures ||= @table.fetch("measures").map { |row| row.fetch("measure") }
    end

    def measure_row(name)
      @table.fetch("measures").find { |row| row.fetch("measure") == name }
    end

    def check_duplicate_table_measures
      seen = {}
      @table.fetch("measures").each do |row|
        name = row.fetch("measure")
        seen[name] ||= 0
        seen[name] += 1
      end
      seen.each do |name, count|
        next if count == 1

        @matches_errors << "parity table lists measure #{name.inspect} in #{count} rows (must appear once)"
      end
    end

    def check_designed_bullet_prefixes(designed_bullets)
      designed_bullets.each do |bullet|
        next if bullet.match?(/\A#\d+/)

        @designed_errors << "Designed, not built bullet #{bullet.inspect} must start with an issue reference " \
                            'like "#123"'
      end
    end

    def check_matches_section_metadata(matches_body)
      unless matches_body.match?(/synthetic/i)
        @matches_errors << "Matches CRS section must mention that the population is synthetic"
      end
      return if matches_body.include?(PARITY_TABLE_REF)

      @matches_errors << "Matches CRS section must reference committed table path #{PARITY_TABLE_REF.inspect}"
    end

    def check_designed_section_presence(designed_bullets)
      return if designed_bullets.any?

      @designed_errors << "Designed, not built section must list at least one roadmap capability"
    end

    def check_measure_partition(matches_measures, built_measures)
      unknown = (matches_measures + built_measures) - table_measures
      unknown.each do |name|
        @matches_errors << "README lists #{name.inspect} but it is not a parity table measure"
      end

      overlap = matches_measures & built_measures
      overlap.each do |name|
        @matches_errors << "README lists #{name.inspect} under both Matches CRS and Built, not yet shown to match CRS"
      end

      listed = matches_measures | built_measures
      table_measures.each do |name|
        next if listed.include?(name)

        @matches_errors << "parity table measure #{name.inspect} is not listed under Matches CRS or " \
                            "Built, not yet shown to match CRS"
      end
    end

    def parse_claim(text)
      match = text.match(CLAIM_BULLET)
      return { name: text, provenance: nil } unless match

      { name: match[:name], provenance: PROVENANCE_KEYS.to_h { |key| [ key, match[key] ] } }
    end

    def golden_value(key)
      value = @table.dig("golden_master", key)
      value.nil? || value.to_s.strip.empty? ? nil : value.to_s
    end

    # An empty Matches CRS list while the table proves a measure under-reports
    # the release, so it fails. A partly filled list is held to the per-bullet
    # checks only: a proven measure may still sit under Built.
    def check_proven_measures_listed(matches_measures)
      return unless matches_measures.empty?

      proven_measures.each do |name|
        @matches_errors << "parity table proves #{name.inspect} matches CRS but README does not list it " \
                           "under Matches CRS"
      end
    end

    def check_claim_provenance(claim)
      name = claim.fetch(:name)
      return unless measure_row(name)

      provenance = claim.fetch(:provenance)
      if provenance.nil?
        @matches_errors << "README claims #{name.inspect} matches CRS but names no CRS version, BGP build " \
                           "and twin image: (CRS #{golden_value("crs_version").inspect}, " \
                           "BGP build #{golden_value("bgp_build").inspect}, " \
                           "twin image #{golden_value("twin_image").inspect})"
        return
      end

      PROVENANCE_KEYS.each do |key|
        expected = golden_value(key)
        next if expected.nil? || provenance.fetch(key) == expected

        @matches_errors << "README claims #{name.inspect} matches CRS but #{key} #{provenance.fetch(key).inspect} " \
                           "must equal the parity table's #{expected.inspect}"
      end
    end

    def check_claimed_measure(name)
      if measure_row(name)
        claim_blockers(name).each { |reason| @matches_errors << "README claims #{name.inspect} matches CRS but #{reason}" }
      else
        @matches_errors << "README claims #{name.inspect} matches CRS but it is not in the parity table"
      end
    end

    # Why the table does not prove a measure; empty when it does.
    def claim_blockers(name)
      row = measure_row(name)
      return [ "it is not in the parity table" ] unless row

      blockers = []

      source = @table.dig("golden_master", "source")
      if source.nil? || source.to_s.empty?
        blockers << "golden_master.source is missing"
      elsif !@crs_sources.include?(source.to_s)
        blockers << "golden_master.source #{source.inspect} " \
                           "is not an accepted CRS source"
      elsif NEVER_CRS_SOURCES.include?(source.to_s)
        blockers << "golden_master.source #{source.inspect} " \
                           "is never an accepted CRS source"
      end

      unless @table.fetch("complete") == true
        blockers << "the parity table is not complete"
      end

      incomplete_reasons = @table.fetch("incomplete_reasons")
      unless incomplete_reasons.is_a?(Array) && incomplete_reasons.empty?
        blockers << "parity table incomplete_reasons " \
                            "must be an empty Array"
      end

      table_platforms = @table.fetch("platforms")
      unless table_platforms == PLATFORMS
        blockers << "parity table platforms must equal " \
                           "#{PLATFORMS.inspect}"
      end

      if row["crs_parity"] != MATCHES_CRS
        blockers << "crs_parity is #{row["crs_parity"].inspect}, not #{MATCHES_CRS.inspect}"
      end

      PROVENANCE_KEYS.each do |key|
        blockers << "golden_master.#{key} is missing" if golden_value(key).nil?
      end

      golden = row["golden"]
      if golden.nil?
        blockers << "golden counts are missing"
      else
        %w[numerator denominator].each do |key|
          if golden[key].nil?
            blockers << "golden #{key} is missing"
          end
        end
      end

      cells = row.fetch("cells")
      unless cells.keys.sort == PLATFORMS.sort
        blockers << "measure cells must include exactly " \
                           "#{PLATFORMS.inspect}"
      end

      PLATFORMS.each do |platform|
        cell = cells[platform]
        unless cell
          blockers << "#{platform} cell is missing"
          next
        end

        status = cell.fetch("status")
        unless status == "determined"
          blockers << "#{platform} status is #{status.inspect}"
        end

        mismatches = cell["mismatches"]
        unless mismatches.is_a?(Array)
          blockers << "#{platform} mismatches must be an Array"
          next
        end

        mismatch_count = cell["mismatch_count"]
        unless mismatch_count.is_a?(Integer) && mismatch_count == mismatches.size
          blockers << "#{platform} mismatch_count must equal " \
                             "mismatches.size (got mismatch_count=#{mismatch_count.inspect}, " \
                             "mismatches.size=#{mismatches.size})"
        end

        unless mismatch_count.is_a?(Integer) && mismatch_count.zero? && mismatches.empty?
          blockers << "#{platform} must have no mismatches"
        end

        next unless status == "determined" && golden

        golden_exclusion = golden["exclusion"]
        if cell["exclusion"] != golden_exclusion
          blockers << "#{platform} exclusion " \
                             "#{cell["exclusion"].inspect} must match golden #{golden_exclusion.inspect}"
        end

        %w[numerator denominator].each do |key|
          next unless golden[key].nil? || cell[key] != golden[key]

          blockers << "#{platform} #{key} " \
                             "#{cell[key].inspect} must match golden #{golden[key].inspect}"
        end
      end

      blockers
    end
  end
end
