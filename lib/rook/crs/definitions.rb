# frozen_string_literal: true

require "pathname"
require "rook/definitions"
require "rook/crs/definitions/page_text"
require "rook/crs/definitions/codes"
require "rook/crs/definitions/clauses"
require "rook/crs/definitions/parser"

module Rook
  module Crs
    # The CRS definitions as data (rook#232): the layout of the IHS CRS 2026
    # (v26.0) National GPRA/GPRAMA Report definitions document, registered with the
    # program-neutral Rook::Definitions::Extract.
    module Definitions
      ExtractionError = Rook::Definitions::ExtractionError

      # The CRS 2026 (v26.0) layout: the committed `pdftotext -layout` rendering and
      # the provenance note that pins it by sha256.
      module V26
        SOURCE_DIR = File.expand_path("../../../docs/measures/evidence/crs-v26/source", __dir__)
        RENDERING_NAME = "GPRAMeasuresV260.txt"
        RENDERING_HEADING = "## The committed text rendering"
        SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/

        module_function

        def default_rendering = File.join(SOURCE_DIR, RENDERING_NAME)

        def default_provenance = File.join(SOURCE_DIR, "PROVENANCE.md")

        def rendering_name = RENDERING_NAME

        def hand_written = [ "source.yaml" ]

        # The rendering's sha256 from the provenance note's "committed text rendering" table.
        def recorded_sha256(provenance_text)
          lines = provenance_text.lines
          start = lines.index { |line| line.strip == RENDERING_HEADING } or
            raise Rook::Definitions::ExtractionError, "the provenance note has no #{RENDERING_HEADING.inspect} heading"
          section = lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }.join
          row = section.match(SHA256_ROW) or
            raise Rook::Definitions::ExtractionError, "the provenance note records no sha256 for the rendering"
          row[1]
        end

        def parse(text, program:, release:, source:)
          Parser.new(text, program: program, release: release, source: source).parse
        end
      end
    end
  end
end

Rook::Definitions::Extract.register(program: "ihs-crs", release: "26.0", layout: Rook::Crs::Definitions::V26)
