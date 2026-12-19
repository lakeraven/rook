# frozen_string_literal: true

require "rook/definitions"

module Rook
  module Uds
    # The HRSA UDS definitions as data (rook#241, first slice): the layout of the Uniform Data
    # System (UDS) Manual, registered with the program-neutral Rook::Definitions::Extract.
    # Only release 2025 is known, and it is pending: the manual's text rendering is not
    # committed, so the layout parses nothing yet.
    module Definitions
      ExtractionError = Rook::Definitions::ExtractionError

      # One UDS release's layout: the committed `pdftotext -layout` rendering and the
      # provenance note that pins it by sha256.
      class Layout
        include Rook::Definitions::RenderingProvenance

        attr_reader :source_dir, :rendering_name

        def initialize(source_dir:, rendering_name:)
          @source_dir = source_dir
          @rendering_name = rendering_name
        end

        def default_rendering = File.join(source_dir, rendering_name)

        def default_provenance = File.join(source_dir, "PROVENANCE.md")

        def hand_written = [ "source.yaml" ]

        # No parser for the UDS manual's text exists yet, so nothing is extracted.
        def parse(_text, program:, release:, source:) # rubocop:disable Lint/UnusedMethodArgument
          raise ExtractionError,
                "no parser for the UDS manual's text exists yet (rook#241): " \
                "#{program} #{release} cannot be extracted, so nothing is written"
        end
      end

      # The UDS 2025 manual layout.
      Y2025 = Layout.new(source_dir: File.expand_path("../../../docs/measures/evidence/hrsa-uds-2025/source", __dir__),
                         rendering_name: "2025-uds-manual.txt")
    end
  end
end

# 2025 is known to the extractor but its rendering and definitions are not committed yet (rook#241),
# so it has no lock to demand: committed: false.
Rook::Definitions::Extract.register(program: "hrsa-uds", release: "2025", layout: Rook::Uds::Definitions::Y2025,
                                    committed: false)
