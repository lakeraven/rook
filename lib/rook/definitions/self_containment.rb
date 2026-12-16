# frozen_string_literal: true

module Rook
  module Definitions
    # definitions/ stands alone: no file refers to a path outside it. URLs are
    # fine. A reference is a relative escape (../), an absolute path, or a path
    # into the rest of the repository (docs/, lib/, test/, bin/, features/, .github/).
    module SelfContainment
      URL = %r{\b[a-z][a-z0-9+.-]*://\S+}i
      ESCAPE = %r{\.\./\S*}
      ABSOLUTE = %r{(?<![\w.:/)\]%-])/(?:(?:home|usr|tmp|etc|var|opt|root|srv|mnt|Users)\b[^\s"']*|[\w.-]+(?:/[\w.-]+)+)}
      REPOSITORY = %r{(?<![\w./-])(?:docs|lib|test|bin|features|\.github)/\S*}
      PATTERNS = [ ESCAPE, ABSOLUTE, REPOSITORY ].freeze

      module_function

      # "<file>:<line>: <reference>" for each reference to a path outside root.
      def offenses(root)
        Dir.glob("**/*", File::FNM_DOTMATCH, base: root).sort.flat_map do |rel|
          path = File.join(root, rel)
          next [] unless File.file?(path)

          text = File.binread(path).force_encoding(Encoding::UTF_8)
          next [] unless text.valid_encoding? # binaries are the lock's business

          file_offenses(rel, text)
        end
      end

      def file_offenses(rel, text)
        text.each_line.with_index(1).flat_map do |line, number|
          visible = line.gsub(URL, " ")
          references = PATTERNS.flat_map { |pattern| visible.to_enum(:scan, pattern).map { Regexp.last_match[0] } }
          references.uniq.map { |reference| "#{rel}:#{number}: refers to #{reference} outside definitions/" }
        end
      end
    end
  end
end
