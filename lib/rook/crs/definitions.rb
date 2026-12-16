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
    # National GPRA/GPRAMA Report definitions documents (v26.0, v25.0), registered with the
    # program-neutral Rook::Definitions::Extract.
    module Definitions
      ExtractionError = Rook::Definitions::ExtractionError

      # One CRS release's layout: the committed `pdftotext -layout` rendering and the
      # provenance note that pins it by sha256, parsed by the one shared Parser. Releases
      # differ only in the source directory and the rendering's name.
      class Layout
        RENDERING_HEADING = "## The committed text rendering"
        SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/

        attr_reader :source_dir, :rendering_name

        def initialize(source_dir:, rendering_name:)
          @source_dir = source_dir
          @rendering_name = rendering_name
        end

        def default_rendering = File.join(source_dir, rendering_name)

        def default_provenance = File.join(source_dir, "PROVENANCE.md")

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

      # The CRS 2026 (v26.0) layout.
      V26 = Layout.new(source_dir: File.expand_path("../../../docs/measures/evidence/crs-v26/source", __dir__),
                       rendering_name: "GPRAMeasuresV260.txt")

      # The CRS 2025 (v25.0) layout. Where v25 differs from v26 is not known until its
      # rendering exists; the v26 parser's structure checks fail closed on any difference
      # they meet.
      V25 = Layout.new(source_dir: File.expand_path("../../../docs/measures/evidence/crs-v25/source", __dir__),
                       rendering_name: "GPRAMeasuresV250.txt")
    end
  end
end

Rook::Definitions::Extract.register(program: "ihs-crs", release: "26.0", layout: Rook::Crs::Definitions::V26)
# 25.0 is known to the extractor but its rendering and definitions are not committed yet (rook#233),
# so it has no lock to demand: committed: false.
Rook::Definitions::Extract.register(program: "ihs-crs", release: "25.0", layout: Rook::Crs::Definitions::V25,
                                    committed: false)
