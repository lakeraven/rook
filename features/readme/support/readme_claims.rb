# frozen_string_literal: true

module ReadmeHarness
  # Machine-checks README.md measure claims against a parity table hash (rook#151).
  class ReadmeClaims
    HEADING_MATCHES = "## Matches CRS"
    HEADING_BUILT = "## Built, not yet shown to match CRS"
    HEADING_DESIGNED = "## Designed, not built"

    PARITY_TABLE_REF = "features/parity/report/parity_table.md"
    SECTION_END_HEADING = /\A(# |## )/
    # #148 adds the recorded-CRS source name here when the generator accepts it.
    CRS_SOURCES = [].freeze
    # Mirrors ParityHarness::PopulationRenderer::PLATFORMS.
    PLATFORMS = %w[rpms epic greenway ecw nextgen cerner].freeze

    NUMBERED_LIST_ITEM = /\A\s*\d+[.)]\s+/
    INDENTED_DASH_ITEM = /\A\s+-\s+/
    STAR_OR_PLUS_ITEM = /\A\s*[*+]\s+/
    TABLE_ROW = /\A\|/

    CRS_WORD = /\bcrs\b/i
    CLINICAL_REPORTING_SYSTEM = /clinical reporting system/i
    ROOK_CRS = /Rook::Crs(?:::\w+)*/i
    PATH_STRIP_PATTERN =
      /\b(?:features|lib|docs|test|examples|bin|etc)\/\S+|\b[\w.-]+\.(?:md|json|yml|rb)\b/i
    EXEMPT_CODE_SPAN = /\A(?:Rook|ParityHarness|ReadmeHarness)(?:::\w+)+(?:[#.]\w+[?!]?)?\z/
    INLINE_CODE_SPAN = /`([^`]+)`/
    HTML_COMMENT_OPEN = /<!--/
    HTML_COMMENT_CLOSE = /-->/
    HTML_TAG = /<\/?[a-zA-Z]/
    RAW_HTML_MSG = "README must not contain raw HTML"

    CLAIM_WORD_PATTERN = /
      \bmatch(?:es|ed|ing)?\b |
      \bagree(?:s|d|ing|ment)?\b |
      \bidentical\b |
      \bequivalen\w*\b |
      \bequal\b |
      \bsame\s+as\b |
      \bprove(?:n|s|d)?\b |
      \bproof\b |
      \bverif\w*\b |
      \bvalidat\w*\b |
      \bfaithful\b |
      \bparity\b |
      \bconsistent\w*\b |
      \bmirror(?:s|ed|ing)?\b |
      \breproduc\w*\b |
      \baccura\w*\b |
      \bexact\b |
      \bcertif\w*\b |
      \bno\s+difference(?:s)?\b |
      \bconform(?:s|ed|ing)?\b
    /ix

    HIDDEN_CLAIM_MSG = "README must not claim CRS parity"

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
      return result if @matches_errors.any?

      matches_body = section_body(HEADING_MATCHES)
      built_body = section_body(HEADING_BUILT)
      designed_body = section_body(HEADING_DESIGNED)

      matches_measures = bullet_names(matches_body)
      built_measures = bullet_names(built_body)
      designed_bullets = bullet_names(designed_body)

      check_matches_section_metadata(matches_body)
      check_section_structure
      check_measure_names_in_matches_section(matches_body)
      check_measure_names_outside_sections
      check_measure_names_in_designed_section(designed_body)
      check_designed_bullet_prefixes(designed_bullets)
      check_hidden_crs_paragraphs
      check_designed_section_presence(designed_bullets)
      check_measure_partition(matches_measures, built_measures)
      matches_measures.each { |name| check_claimed_measure(name) }

      result
    end

    private

    def result
      ValidationResult.new(matches_errors: @matches_errors, designed_errors: @designed_errors)
    end

    def check_headings
      [ HEADING_MATCHES, HEADING_BUILT, HEADING_DESIGNED ].each do |heading|
        count = physical_lines.count { |entry| !entry[:in_fence] && entry[:chomp] == heading }
        if count.zero?
          @matches_errors << "README is missing heading #{heading.inspect}"
        elsif count > 1
          @matches_errors << "README heading #{heading.inspect} must appear exactly once (found #{count})"
        end
      end
    end

    def check_heading_order
      positions = [ HEADING_MATCHES, HEADING_BUILT, HEADING_DESIGNED ].filter_map do |heading|
        entry = physical_lines.find { |e| !e[:in_fence] && e[:chomp] == heading }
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

    def backtick_fence_opener?(chomp)
      match = chomp.match(/\A(`{3,})(.*)\z/)
      return false unless match

      match[2].include?("`") ? false : true
    end

    def tilde_fence_opener?(chomp)
      chomp.match?(/\A~{3,}/)
    end

    def fence_opener?(chomp)
      backtick_fence_opener?(chomp) || tilde_fence_opener?(chomp)
    end

    def fence_opener_marker(chomp)
      if backtick_fence_opener?(chomp)
        len = chomp.match(/\A(`+)/)[1].length
        [ "`", len ]
      elsif tilde_fence_opener?(chomp)
        len = chomp.match(/\A(~+)/)[1].length
        [ "~", len ]
      end
    end

    def fence_closes?(chomp, marker_char, min_len)
      return false unless marker_char && min_len

      chomp.match?(/\A#{Regexp.escape(marker_char)}{#{min_len},}\s*\z/)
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

    def section_body(heading_line)
      start_entry = physical_lines.find { |entry| !entry[:in_fence] && entry[:chomp] == heading_line }
      return "" unless start_entry

      body = []
      started = false
      physical_lines.each do |entry|
        started = true if entry.equal?(start_entry)
        next unless started
        next if entry.equal?(start_entry)

        break if !entry[:in_fence] && entry[:chomp].match?(SECTION_END_HEADING)

        body << entry[:line]
      end
      body.join
    end

    def section_line_range(heading_line)
      start_entry = physical_lines.find { |entry| !entry[:in_fence] && entry[:chomp] == heading_line }
      return nil..nil unless start_entry

      first_line = start_entry[:lineno]
      last_line = first_line
      started = false
      physical_lines.each do |entry|
        started = true if entry.equal?(start_entry)
        next unless started
        next if entry.equal?(start_entry)

        break if !entry[:in_fence] && entry[:chomp].match?(SECTION_END_HEADING)

        last_line = entry[:lineno] unless entry[:in_fence]
      end
      first_line..last_line
    end

    def each_line_in_section(heading_line)
      start_entry = physical_lines.find { |entry| !entry[:in_fence] && entry[:chomp] == heading_line }
      return unless start_entry

      started = false
      physical_lines.each do |entry|
        started = true if entry.equal?(start_entry)
        next unless started
        next if entry.equal?(start_entry)

        break if !entry[:in_fence] && entry[:chomp].match?(SECTION_END_HEADING)

        yield entry[:line], entry[:lineno]
      end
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

    def section_display_name(heading_line)
      case heading_line
      when HEADING_MATCHES then "Matches CRS"
      when HEADING_BUILT then "Built, not yet shown to match CRS"
      when HEADING_DESIGNED then "Designed, not built"
      else heading_line
      end
    end

    def invalid_list_line?(line)
      return true if line.match?(INDENTED_DASH_ITEM)
      return true if line.match?(STAR_OR_PLUS_ITEM)
      return true if line.match?(NUMBERED_LIST_ITEM)
      return true if line.match?(TABLE_ROW)

      false
    end

    def check_section_structure
      [ HEADING_MATCHES, HEADING_BUILT, HEADING_DESIGNED ].each do |heading|
        label = section_display_name(heading)
        each_line_in_section(heading) do |line, lineno|
          if fence_opener?(line.chomp)
            @matches_errors << "#{label} section must not contain fenced code blocks (line #{lineno})"
            next
          end
          next unless invalid_list_line?(line)

          @matches_errors << "#{label} section uses a list marker the checker does not count (line #{lineno}); " \
                             'use "- " bullets at column 0'
        end
      end
    end

    def matches_section_range
      @matches_section_range ||= section_line_range(HEADING_MATCHES)
    end

    def built_section_range
      @built_section_range ||= section_line_range(HEADING_BUILT)
    end

    def designed_section_range
      @designed_section_range ||= section_line_range(HEADING_DESIGNED)
    end

    def in_checked_section?(lineno)
      matches_section_range.cover?(lineno) ||
        built_section_range.cover?(lineno) ||
        designed_section_range.cover?(lineno)
    end

    def normalized_measure_token(text)
      text.gsub(/\s+/, " ").strip.downcase
    end

    def prose_line_names_measure?(line, name)
      normalized_measure_token(line).include?(normalized_measure_token(name))
    end

    def check_measure_names_in_matches_section(matches_body)
      matches_body.each_line.with_index(1) do |line, offset|
        next if line.match?(/\A- /)
        next if line.strip.empty?

        table_measures.each do |name|
          next unless prose_line_names_measure?(line, name)

          @matches_errors << "Matches CRS section names parity table measure #{name.inspect} outside a bullet " \
                             "(line #{offset}); name claims only as bullets"
        end
      end
    end

    def check_measure_names_outside_sections
      physical_lines.each do |entry|
        next if entry[:in_fence]
        next if in_checked_section?(entry[:lineno])

        table_measures.each do |name|
          next unless entry[:chomp].include?(name)

          @matches_errors << "README names parity table measure #{name.inspect} outside the measure sections " \
                             "(line #{entry[:lineno]}); claims by name belong in Matches CRS or Built sections"
        end
      end
    end

    def check_measure_names_in_designed_section(designed_body)
      designed_body.each_line.with_index(1) do |line, offset|
        table_measures.each do |name|
          next unless line.include?(name)

          @designed_errors << "Designed, not built section must not name parity table measure #{name.inspect} " \
                              "(line #{offset}); built measures are not unbuilt"
        end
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

    def strip_inline_formatting(text)
      text.gsub(ROOK_CRS, "")
          .gsub(/[_*]/, " ")
          .gsub("`", "")
    end

    def strip_exempt_inline_code_spans(text)
      text.gsub(INLINE_CODE_SPAN) do |_span|
        content = Regexp.last_match(1)
        content.match?(EXEMPT_CODE_SPAN) ? " " : content
      end
    end

    def strip_path_like_tokens(text)
      text.gsub(PATH_STRIP_PATTERN) do |token|
        token.match?(/crs/i) ? token : " "
      end
    end

    def plain_for_hidden_claim_scan(text)
      stripped = strip_exempt_inline_code_spans(text)
      stripped = strip_path_like_tokens(stripped)
      strip_inline_formatting(stripped)
    end

    def crs_mention?(plain)
      plain.match?(CLINICAL_REPORTING_SYSTEM) || plain.match?(CRS_WORD)
    end

    def hidden_claim?(plain)
      crs_mention?(plain) && plain.match?(CLAIM_WORD_PATTERN)
    end

    def exempt_heading_line?(chomp)
      chomp == HEADING_MATCHES || chomp == HEADING_BUILT
    end

    def paragraphs_outside_fences
      paragraphs = []
      current_lines = []
      in_fence = false
      fence_marker = nil
      fence_len = nil

      physical_lines.each do |entry|
        chomp = entry[:chomp]
        if in_fence
          if fence_closes?(chomp, fence_marker, fence_len)
            in_fence = false
            fence_marker = nil
            fence_len = nil
          end
          next
        end

        if fence_opener?(chomp)
          marker, len = fence_opener_marker(chomp)
          in_fence = true
          fence_marker = marker
          fence_len = len
          next
        end

        if chomp.strip.empty?
          paragraphs << current_lines if current_lines.any?
          current_lines = []
          next
        end

        current_lines << entry
      end
      paragraphs << current_lines if current_lines.any?

      paragraphs
    end

    def check_hidden_crs_paragraphs
      paragraphs_outside_fences.each do |lines|
        scan_lines = lines.reject { |entry| exempt_heading_line?(entry[:chomp]) }
        next if scan_lines.empty?

        lineno = scan_lines.first[:lineno]
        text = scan_lines.map { |entry| entry[:chomp].strip }.join(" ")
        plain = plain_for_hidden_claim_scan(text)

        if matches_section_paragraph?(scan_lines)
          prose_lines = scan_lines.reject { |entry| entry[:chomp].match?(/\A- /) }
          next if prose_lines.empty?

          prose_plain = plain_for_hidden_claim_scan(prose_lines.map { |e| e[:chomp].strip }.join(" "))
          if prose_plain.match?(CLAIM_WORD_PATTERN)
            @matches_errors << "#{HIDDEN_CLAIM_MSG} (line #{prose_lines.first[:lineno]})"
          end
          next
        end

        next unless hidden_claim?(plain)

        @matches_errors << "#{HIDDEN_CLAIM_MSG} (line #{lineno})"
      end
    end

    def matches_section_paragraph?(lines)
      lines.all? { |entry| matches_section_range.cover?(entry[:lineno]) }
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

    def check_claimed_measure(name)
      row = measure_row(name)
      unless row
        @matches_errors << "README claims #{name.inspect} matches CRS but it is not in the parity table"
        return
      end

      source = @table.dig("golden_master", "source")
      if source.nil? || source.to_s.empty?
        @matches_errors << "README claims #{name.inspect} matches CRS but golden_master.source is missing"
      elsif !@crs_sources.include?(source.to_s)
        @matches_errors << "README claims #{name.inspect} matches CRS but golden_master.source #{source.inspect} " \
                           "is not an accepted CRS source"
      end

      unless @table.fetch("complete") == true
        @matches_errors << "README claims #{name.inspect} matches CRS but the parity table is not complete"
      end

      incomplete_reasons = @table.fetch("incomplete_reasons")
      unless incomplete_reasons.is_a?(Array) && incomplete_reasons.empty?
        @matches_errors << "README claims #{name.inspect} matches CRS but parity table incomplete_reasons " \
                            "must be an empty Array"
      end

      table_platforms = @table.fetch("platforms")
      unless table_platforms == PLATFORMS
        @matches_errors << "README claims #{name.inspect} matches CRS but parity table platforms must equal " \
                           "#{PLATFORMS.inspect}"
      end

      golden = row["golden"]
      if golden.nil?
        @matches_errors << "README claims #{name.inspect} matches CRS but golden counts are missing"
      else
        %w[numerator denominator].each do |key|
          if golden[key].nil?
            @matches_errors << "README claims #{name.inspect} matches CRS but golden #{key} is missing"
          end
        end
      end

      cells = row.fetch("cells")
      unless cells.keys.sort == PLATFORMS.sort
        @matches_errors << "README claims #{name.inspect} matches CRS but measure cells must include exactly " \
                           "#{PLATFORMS.inspect}"
      end

      PLATFORMS.each do |platform|
        cell = cells[platform]
        unless cell
          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} cell is missing"
          next
        end

        status = cell.fetch("status")
        unless status == "determined"
          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} status is #{status.inspect}"
        end

        mismatches = cell["mismatches"]
        unless mismatches.is_a?(Array)
          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} mismatches must be an Array"
          next
        end

        mismatch_count = cell["mismatch_count"]
        unless mismatch_count.is_a?(Integer) && mismatch_count == mismatches.size
          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} mismatch_count must equal " \
                             "mismatches.size (got mismatch_count=#{mismatch_count.inspect}, " \
                             "mismatches.size=#{mismatches.size})"
        end

        unless mismatch_count.is_a?(Integer) && mismatch_count.zero? && mismatches.empty?
          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} must have no mismatches"
        end

        next unless status == "determined" && golden

        golden_exclusion = golden["exclusion"]
        if cell["exclusion"] != golden_exclusion
          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} exclusion " \
                             "#{cell["exclusion"].inspect} must match golden #{golden_exclusion.inspect}"
        end

        %w[numerator denominator].each do |key|
          next unless golden[key].nil? || cell[key] != golden[key]

          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} #{key} " \
                             "#{cell[key].inspect} must match golden #{golden[key].inspect}"
        end
      end
    end
  end
end
