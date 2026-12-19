# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module Rook
  # Measure definitions as data (rook#232, ADR 0004): a program-neutral
  # extractor, restricted-YAML writer, lock and self-containment check. Parsing
  # a published document into definitions sits behind one layout per program
  # and release, registered with Extract (the CRS v26 layout lives in
  # rook/crs/definitions). Needs no network and no PDF.
  module Definitions
    # Bump when the output the extractor writes for the same input changes.
    EXTRACTOR_VERSION = "1.0.0"
    EXTRACTOR_TOOL = "rook measure-definitions"
    SCHEMA_VERSION = "1"

    # The slug of a title: downcased, every run of characters outside a-z0-9
    # becomes "-", trimmed of "-".
    def self.slug(title)
      title.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
    end
  end
end

require "rook/measure_result"
require "rook/definitions/extraction_error"
require "rook/definitions/rendering_provenance"
require "rook/definitions/yaml_writer"
require "rook/definitions/lock"
require "rook/definitions/self_containment"
require "rook/definitions/fhir_measure"
require "rook/definitions/extract"
require "rook/definitions/cli"
require "rook/definitions/citation_lint"
