# frozen_string_literal: true

module Rook
  module Definitions
    # The extractor refuses its input: an unknown program or release, a
    # rendering that is not the pinned one, or text that does not match the
    # layout. The message names what is wrong; nothing is written.
    class ExtractionError < StandardError; end
  end
end
