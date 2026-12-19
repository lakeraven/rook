# frozen_string_literal: true

require "rook/definitions/extraction_error"

module Rook
  module Definitions
    # Reads the pinned sha256 of a committed text rendering out of a provenance note's
    # "## The committed text rendering" table. Shared by the program layouts, which stay
    # program-specific; this names no program.
    module RenderingProvenance
      RENDERING_HEADING = "## The committed text rendering"
      SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/

      # The rendering's sha256 from the provenance note's "committed text rendering" table.
      def recorded_sha256(provenance_text)
        lines = provenance_text.lines
        start = lines.index { |line| line.strip == RENDERING_HEADING } or
          raise ExtractionError, "the provenance note has no #{RENDERING_HEADING.inspect} heading"
        section = lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }.join
        row = section.match(SHA256_ROW) or
          raise ExtractionError, "the provenance note records no sha256 for the rendering"
        row[1]
      end
    end
  end
end
