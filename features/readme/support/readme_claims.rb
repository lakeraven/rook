# frozen_string_literal: true

module ReadmeHarness
  # Machine-checks README.md measure claims against a parity table hash (rook#151).
  class ReadmeClaims
    HEADING_MATCHES = "## Matches CRS"
    HEADING_BUILT = "## Built, not yet shown to match CRS"
    HEADING_DESIGNED = "## Designed, not built"

    PARITY_TABLE_REF = "features/parity/report/parity_table.md"
    CRS_PHRASE = /match(?:es|ed|ing)?(?:\s+the)?\s+crs/i
    SECTION_END_HEADING = /\A(# |## )/
    INVALID_LIST_ITEM = /\A\s*(?:[*+]|\d+[.)])\s+/

    class Error < StandardError; end

    def self.validate!(readme_text, table_hash)
      errors = validate(readme_text, table_hash)
      raise Error, errors.join("\n") if errors.any?
    end

    def self.validate(readme_text, table_hash)
      new(readme_text, table_hash).run
    end

    def initialize(readme_text, table_hash)
      @readme = readme_text
      @table = table_hash
      @errors = []
    end

    attr_reader :errors

    def run
      check_headings
      return @errors if @errors.any?

      matches_body = section_body(HEADING_MATCHES)
      built_body = section_body(HEADING_BUILT)
      designed_body = section_body(HEADING_DESIGNED)

      matches_measures = bullet_names(matches_body)
      built_measures = bullet_names(built_body)
      designed_bullets = bullet_names(designed_body)

      check_matches_section_metadata(matches_body)
      check_list_markers
      check_hidden_crs_phrases
      check_designed_section(designed_bullets)
      check_measure_partition(matches_measures, built_measures)
      matches_measures.each { |name| check_claimed_measure(name) }

      @errors
    end

    private

    def check_headings
      [ HEADING_MATCHES, HEADING_BUILT, HEADING_DESIGNED ].each do |heading|
        count = @readme.each_line.count { |line| line.chomp == heading }
        if count.zero?
          @errors << "README is missing heading #{heading.inspect}"
        elsif count > 1
          @errors << "README heading #{heading.inspect} must appear exactly once (found #{count})"
        end
      end
    end

    def section_body(heading_line)
      lines = @readme.lines
      start_idx = lines.index { |line| line.chomp == heading_line }
      return "" unless start_idx

      body = []
      lines[(start_idx + 1)..].each do |line|
        break if line.match?(SECTION_END_HEADING)

        body << line
      end
      body.join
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

    def each_line_in_section(heading_line)
      lines = @readme.lines
      start_idx = lines.index { |line| line.chomp == heading_line }
      return unless start_idx

      lines[(start_idx + 1)..].each_with_index do |line, offset|
        lineno = start_idx + offset + 2
        break if line.match?(SECTION_END_HEADING)

        yield line, lineno
      end
    end

    def check_list_markers
      [ HEADING_MATCHES, HEADING_BUILT, HEADING_DESIGNED ].each do |heading|
        label = section_display_name(heading)
        each_line_in_section(heading) do |line, lineno|
          next unless line.match?(INVALID_LIST_ITEM)

          @errors << "#{label} section uses a list marker the checker does not count (line #{lineno}); use \"- \" bullets"
        end
      end
    end

    def check_matches_section_metadata(matches_body)
      unless matches_body.match?(/synthetic/i)
        @errors << "Matches CRS section must mention that the population is synthetic"
      end
      return if matches_body.include?(PARITY_TABLE_REF)

      @errors << "Matches CRS section must reference committed table path #{PARITY_TABLE_REF.inspect}"
    end

    def check_hidden_crs_phrases
      allowed = matches_crs_allowed_region
      @readme.each_line.with_index(1) do |line, lineno|
        next unless line.match?(CRS_PHRASE)
        next if allowed.cover?(lineno)
        next if line.chomp == HEADING_BUILT

        @errors << "README must not claim CRS parity outside the Matches CRS section (line #{lineno})"
      end
    end

    def matches_crs_allowed_region
      lines = @readme.lines
      start_idx = lines.index { |line| line.chomp == HEADING_MATCHES }
      return 1..0 unless start_idx

      first_line = start_idx + 1
      last_line = first_line
      lines[(start_idx + 1)..].each_with_index do |line, offset|
        lineno = start_idx + offset + 2
        if line.match?(SECTION_END_HEADING)
          last_line = lineno - 1
          break
        end
        last_line = lineno
      end
      first_line..last_line
    end

    def check_designed_section(designed_bullets)
      return if designed_bullets.any?

      @errors << "Designed, not built section must list at least one roadmap capability"
    end

    def check_measure_partition(matches_measures, built_measures)
      unknown = (matches_measures + built_measures) - table_measures
      unknown.each do |name|
        @errors << "README lists #{name.inspect} but it is not a parity table measure"
      end

      overlap = matches_measures & built_measures
      overlap.each do |name|
        @errors << "README lists #{name.inspect} under both Matches CRS and Built, not yet shown to match CRS"
      end

      listed = matches_measures | built_measures
      table_measures.each do |name|
        next if listed.include?(name)

        @errors << "parity table measure #{name.inspect} is not listed under Matches CRS or " \
                    "Built, not yet shown to match CRS"
      end
    end

    def check_claimed_measure(name)
      row = measure_row(name)
      unless row
        @errors << "README claims #{name.inspect} matches CRS but it is not in the parity table"
        return
      end

      source = @table.dig("golden_master", "source").to_s
      if source.empty?
        @errors << "README claims #{name.inspect} matches CRS but golden_master.source is missing"
      elsif source == "fixture"
        @errors << "README claims #{name.inspect} matches CRS but golden_master.source is fixture (not CRS output)"
      end

      unless @table.fetch("complete")
        @errors << "README claims #{name.inspect} matches CRS but the parity table is not complete"
      end

      platforms = @table.fetch("platforms")
      cells = row.fetch("cells")
      platforms.each do |platform|
        cell = cells.fetch(platform)
        status = cell.fetch("status")
        unless status == "determined"
          @errors << "README claims #{name.inspect} matches CRS but #{platform} status is #{status.inspect}"
        end
        cell.fetch("mismatches", []).each do |mismatch|
          cause = mismatch.fetch("cause", "").to_s
          next unless cause.empty?

          @errors << "README claims #{name.inspect} matches CRS but #{platform} has a mismatch with no recorded cause"
        end
      end
    end
  end
end
