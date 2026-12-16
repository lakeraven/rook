# frozen_string_literal: true

module Rook
  module Definitions
    # definitions/ stands alone: no file refers to a path outside it. Web URLs are
    # fine; a file:// URL is a path. A reference is a relative escape (../), an
    # absolute path, a file:// URL, or a path into the rest of the repository
    # (docs/, lib/, test/, bin/, features/, etc/, spec/, config/, script/, vendor/, .github/, at
    # the start of a path or anywhere inside one). Other spellings count too: a single-slash
    # file: URL, a home path (~/), a Windows drive path (C:\) and a backslash escape (..\).
    module SelfContainment
      URL = %r{\b[a-z][a-z0-9+.-]*://\S+}i
      FILE_URL = %r{\Afile://}i
      FILE_REFERENCE = %r{\bfile:/\S*}i
      ESCAPE = %r{\.\.[/\\]\S*}
      HOME = %r{(?<![\w.~/-])~/\S*}
      WINDOWS = /(?<![\w])[A-Za-z]:\\\S*/
      ABSOLUTE = %r{(?<![\w.:/)\]%-])/(?:(?:home|usr|tmp|etc|var|opt|root|srv|mnt|Users)\b[^\s"']*|[\w.-]+(?:/[\w.-]+)+)}
      REPOSITORY = %r{(?<![\w.-])(?:[\w.-]+/)*(?:docs|lib|test|bin|features|etc|spec|config|script|vendor|\.github)/\S*}
      PATTERNS = [ FILE_REFERENCE, ESCAPE, HOME, WINDOWS, ABSOLUTE, REPOSITORY ].freeze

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
          visible = line.gsub(URL) { |url| url.match?(FILE_URL) ? url : " " }
          references = PATTERNS.flat_map { |pattern| visible.to_enum(:scan, pattern).map { Regexp.last_match[0] } }
          references.uniq.map { |reference| "#{rel}:#{number}: refers to #{reference} outside definitions/" }
        end
      end
    end
  end
end
