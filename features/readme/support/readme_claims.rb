# frozen_string_literal: true

module ReadmeHarness
  # Machine-checks README.md measure claims against a parity table hash (rook#151).
  class ReadmeClaims
    HEADING_MATCHES = "## Matches CRS"
    HEADING_BUILT = "## Built, not yet shown to match CRS"
    HEADING_DESIGNED = "## Designed, not built"

    PARITY_TABLE_REF = "features/parity/report/parity_table.md"
    SECTION_END_HEADING = /\A {0,3}(?:#(?!#)(?:[ \t]|$)|##(?:[ \t]|$))/
    ATX_LEVEL_3_PLUS = /\A {0,3}\#{3,}(?:[ \t]|$)/
    SETEXT_UNDERLINE = /\A {0,3}(?:=+|-+)\s*\z/
    THEMATIC_BREAK = /\A {0,3}(?:\s*[-_*]\s*){3,}\z/
    HEADING_LEADING = /\A {0,3}/
    # #148 adds the recorded-CRS source name here when the generator accepts it.
    CRS_SOURCES = [].freeze
    # Mirrors ParityHarness::PopulationRenderer::PLATFORMS.
    PLATFORMS = %w[rpms epic greenway ecw nextgen cerner].freeze

    NUMBERED_LIST_ITEM = /\A\s*\d+[.)]\s+/
    INDENTED_DASH_ITEM = /\A\s+-\s+/
    STAR_OR_PLUS_ITEM = /\A\s*[*+]\s+/
    TABLE_ROW = /\A\|/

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
      check_designed_bullet_prefixes(designed_bullets)
      check_designed_section_presence(designed_bullets)
      check_measure_partition(matches_measures, built_measures)
      matches_measures.each { |name| check_claimed_measure(name) }

      result
    end

    private

    def result
      ValidationResult.new(matches_errors: @matches_errors, designed_errors: @designed_errors)
    end

    def normalize_measure_heading(chomp)
      stripped = chomp.sub(HEADING_LEADING, "")
      stripped = stripped.sub(/\s+#+\s*\z/, "")
      stripped.rstrip
    end

    def measure_heading?(chomp, canonical)
      normalize_measure_heading(chomp) == canonical
    end

    def measure_heading_title(canonical)
      canonical.sub(/\A#+\s*/, "")
    end

    def thematic_break?(chomp)
      chomp.match?(THEMATIC_BREAK)
    end

    def setext_title_line?(chomp)
      return false if chomp.strip.empty?
      return false if chomp.match?(SECTION_END_HEADING)
      return false if chomp.match?(ATX_LEVEL_3_PLUS)
      return false if thematic_break?(chomp)
      return false if chomp.match?(/\A- /)
      return false if invalid_list_line?(chomp)

      true
    end

    def setext_heading?(index)
      entry = physical_lines[index]
      return false if entry[:in_fence]
      return false unless setext_title_line?(entry[:chomp])

      next_entry = physical_lines[index + 1]
      return false unless next_entry && !next_entry[:in_fence]
      return false unless next_entry[:chomp].match?(SETEXT_UNDERLINE)

      true
    end

    def setext_measure_heading?(index, canonical)
      setext_heading?(index) &&
        normalize_measure_heading(physical_lines[index][:chomp]) == measure_heading_title(canonical)
    end

    def section_boundary?(entry, index)
      return false if entry[:in_fence]
      return true if entry[:chomp].match?(SECTION_END_HEADING)
      return true if setext_heading?(index)

      false
    end

    def check_headings
      [ HEADING_MATCHES, HEADING_BUILT, HEADING_DESIGNED ].each do |heading|
        count = physical_lines.each_with_index.count do |entry, index|
          next false if entry[:in_fence]

          measure_heading?(entry[:chomp], heading) || setext_measure_heading?(index, heading)
        end
        if count.zero?
          @matches_errors << "README is missing heading #{heading.inspect}"
        elsif count > 1
          @matches_errors << "README heading #{heading.inspect} must appear exactly once (found #{count})"
        end
      end
    end

    def check_heading_order
      positions = [ HEADING_MATCHES, HEADING_BUILT, HEADING_DESIGNED ].filter_map do |heading|
        entry = physical_lines.find { |e| !e[:in_fence] && measure_heading?(e[:chomp], heading) }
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

    def section_body(heading_line)
      start_entry = physical_lines.find { |entry| !entry[:in_fence] && measure_heading?(entry[:chomp], heading_line) }
      return "" unless start_entry

      body = []
      started = false
      physical_lines.each_with_index do |entry, index|
        started = true if entry.equal?(start_entry)
        next unless started
        next if entry.equal?(start_entry)

        break if section_boundary?(entry, index)

        body << entry[:line]
      end
      body.join
    end

    def each_line_in_section(heading_line)
      start_entry = physical_lines.find { |entry| !entry[:in_fence] && measure_heading?(entry[:chomp], heading_line) }
      return unless start_entry

      started = false
      physical_lines.each_with_index do |entry, index|
        started = true if entry.equal?(start_entry)
        next unless started
        next if entry.equal?(start_entry)

        break if section_boundary?(entry, index)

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
          if line.chomp.match?(ATX_LEVEL_3_PLUS)
            @matches_errors << "#{label} section must not contain ATX headings below level 2 (line #{lineno})"
            next
          end
          if thematic_break?(line.chomp)
            @matches_errors << "#{label} section must not contain a thematic break (line #{lineno})"
            next
          end
          next unless invalid_list_line?(line)

          @matches_errors << "#{label} section uses a list marker the checker does not count (line #{lineno}); " \
                             'use "- " bullets at column 0'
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
