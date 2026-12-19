# frozen_string_literal: true

# Every program the definitions extractor knows. Anything that needs the shared lock set
# (Rook::Definitions::Lock.shared_paths, from Extract.programs) loads this, so the set is the
# same in every process. Rook::Definitions itself names no program.
require "rook/definitions"
require "rook/crs/definitions"
require "rook/uds/definitions"
