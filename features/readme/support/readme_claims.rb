# frozen_string_literal: true

module ReadmeHarness
  # Machine-checks README.md measure claims against a parity table hash (rook#151).
  class ReadmeClaims
    HEADING_MATCHES = "## Matches CRS"
    HEADING_BUILT = "## Built, not yet shown to match CRS"
    HEADING_DESIGNED = "## Designed, not built"

    PARITY_TABLE_REF = "features/parity/report/parity_table.md"
    SECTION_END_HEADING = /\A(# |## )/
    # Mirrors ParityHarness::PopulationRenderer::PLATFORMS.
    PLATFORMS = %w[rpms epic greenway ecw nextgen cerner].freeze

    NUMBERED_LIST_ITEM = /\A\s*\d+[.)]\s+/
    INDENTED_DASH_ITEM = /\A\s+-\s+/
    STAR_OR_PLUS_ITEM = /\A\s*[*+]\s+/
    TABLE_ROW = /\A\|/
    OPEN_FENCE = /\A(`{3,}|~{3,})/

    CRS_WORD = /\bCRS\b/
    CLAIM_WORD_PATTERN = /
      \bmatch(?:es|ed|ing)?\b |
      \bagree(?:s|d|ing)?\b |
      \bidentical\b |
      \bequivalent\b |
      \bequal\b |
      \bsame\s+as\b |
      \bproven\b |
      \bproves\b |
      \bverified\b |
      \bfaithful\b |
      \bparity\s+with\b
    /ix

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

    def physical_lines
      @physical_lines ||= begin
        state = { in_fence: false, marker: nil }
        @readme.each_line.with_index(1).map do |line, lineno|
          chomp = line.chomp
          entry_in_fence = state[:in_fence]
          if state[:in_fence]
            if fence_closes?(chomp, state[:marker])
              state[:in_fence] = false
              state[:marker] = nil
            end
          elsif (m = chomp.match(OPEN_FENCE))
            state[:in_fence] = true
            state[:marker] = m[1][0]
          end
          { line: line, chomp: chomp, lineno: lineno, in_fence: entry_in_fence }
        end
      end
    end

    def fence_closes?(chomp, marker_char)
      return false unless marker_char

      chomp.match?(/\A#{Regexp.escape(marker_char)}{3,}\s*\z/)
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
          if line.match?(OPEN_FENCE) || line.match?(/\A(`{3,}|~{3,})\s*\z/)
            @matches_errors << "#{label} section must not contain fenced code blocks (line #{lineno})"
            next
          end
          next unless invalid_list_line?(line)

          @matches_errors << "#{label} section uses a list marker the checker does not count (line #{lineno}); " \
                             'use "- " bullets at column 0'
        end
      end
    end

    def check_measure_names_in_matches_section(matches_body)
      matches_body.each_line.with_index(1) do |line, offset|
        next if line.match?(/\A- /)
        next if line.strip.empty?

        table_measures.each do |name|
          next unless line.include?(name)

          @matches_errors << "Matches CRS section names parity table measure #{name.inspect} outside a bullet " \
                             "(line #{offset}); name claims only as bullets"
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
      text.gsub(/[*_`]/, "")
    end

    def paragraphs_outside_fences
      paragraphs = []
      current_lines = []
      in_fence = false
      fence_marker = nil

      physical_lines.each do |entry|
        chomp = entry[:chomp]
        if in_fence
          if fence_closes?(chomp, fence_marker)
            in_fence = false
            fence_marker = nil
          end
          next
        end

        if (m = chomp.match(OPEN_FENCE))
          in_fence = true
          fence_marker = m[1][0]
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

      paragraphs.map do |lines|
        text = lines.map { |entry| entry[:chomp].strip }.join(" ")
        { lineno: lines.first[:lineno], text: text, heading: lines.first[:chomp] }
      end
    end

    def matches_crs_body_line_range
      start_entry = physical_lines.find { |entry| !entry[:in_fence] && entry[:chomp] == HEADING_MATCHES }
      return nil..nil unless start_entry

      first_line = start_entry[:lineno]
      last_line = first_line - 1
      started = false
      physical_lines.each do |entry|
        started = true if entry.equal?(start_entry)
        next unless started
        next if entry.equal?(start_entry)

        if !entry[:in_fence] && entry[:chomp].match?(SECTION_END_HEADING)
          break
        end

        last_line = entry[:lineno] unless entry[:in_fence]
      end
      first_line..last_line
    end

    def check_hidden_crs_paragraphs
      allowed_body = matches_crs_body_line_range
      paragraphs_outside_fences.each do |paragraph|
        lineno = paragraph[:lineno]
        next if allowed_body.cover?(lineno)
        next if paragraph[:heading] == HEADING_BUILT

        plain = strip_inline_formatting(paragraph[:text])
        next unless plain.match?(CRS_WORD) && plain.match?(CLAIM_WORD_PATTERN)

        @matches_errors << "README must not claim CRS parity outside the Matches CRS section (line #{lineno})"
      end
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

      table_platforms = @table.fetch("platforms")
      unless table_platforms == PLATFORMS
        @matches_errors << "README claims #{name.inspect} matches CRS but parity table platforms must equal " \
                           "#{PLATFORMS.inspect}"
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

        mismatch_count = cell["mismatch_count"]
        unless mismatch_count.is_a?(Integer) && mismatch_count.zero?
          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} mismatch_count must be 0 " \
                             "(got #{mismatch_count.inspect})"
        end

        unless cell.key?("mismatches") && cell.fetch("mismatches").empty?
          @matches_errors << "README claims #{name.inspect} matches CRS but #{platform} must have no mismatches"
        end
      end
    end
  end
end
