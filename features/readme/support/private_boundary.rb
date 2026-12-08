# frozen_string_literal: true

module ReadmeHarness
  # Same boundary matching as .github/workflows/private-boundary.yml (rook#151).
  class PrivateBoundary
    def self.boundary_pattern_for(term)
      escaped = Regexp.escape(term)
      Regexp.new("(^|[^A-Za-z0-9])#{escaped}([^A-Za-z0-9]|$)", Regexp::IGNORECASE)
    end

    def self.terms_from_env
      raw = ENV.fetch("BLOCKLIST", "")
      raw = ENV.fetch("LAKERAVEN_BOUNDARY_BLOCKLIST", "") if raw.empty?
      raw.split("\n").map { |term| term.delete_suffix("\r") }.reject(&:empty?)
    end

    def self.blocklist_configured?
      terms_from_env.any?
    end

    def self.scan_text(text, terms, label:)
      hits = []
      text.each_line.with_index(1) do |line, lineno|
        terms.each do |term|
          next unless line.match?(boundary_pattern_for(term))

          hits << "#{label}:#{lineno}"
        end
      end
      hits
    end

    def self.scan_readme(path)
      terms = terms_from_env.map { |term| term.dup.force_encoding(Encoding::UTF_8) }
      raise ArgumentError, "private-boundary BLOCKLIST is not configured" if terms.empty?

      text = File.read(path)
      text = text.force_encoding(Encoding::UTF_8)
      scan_text(text, terms, label: File.basename(path))
    end
  end
end
