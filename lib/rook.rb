# frozen_string_literal: true

require "rook/version"
require "rook/result"
require "rook/source_descriptor"
require "rook/source_coverage" # rook#158: which source supplies each data element
require "rook/ports"
require "rook/extracted_evidence"
require "rook/ingest"
# site profile applied at the ingest seam, rook#138
require "rook/site_profile"
require "rook/crs"
require "rook/definitions" # rook#232: measure definitions as data
require "rook/vfc_eligibility_enforcement_service"
require "rook/reportable_condition_service"

# Engine-neutral measure core: measure definitions, reporting periods,
# value-set resolution, and MeasureReport-backed results (rook#92). Every
# evaluation engine — the demo below today, the production ViewDefinition
# engine (rook#59) — lands results in these shapes.
require "rook/reporting_period"
require "rook/value_set_resolver"
require "rook/in_memory_value_set_resolver"
require "rook/measure_result"
require "rook/measure_definition"
require "rook/measure_trend" # rook#124: monthly trend against a baseline

# Migration continuity (rook#141): compare two runs of the same measures.
# The report page is a later issue; this only computes the comparison.
require "rook/continuity"

# Demo / reference asset (synthetic UDS quality report) — NOT the production
# measure engine. It uses the neutral interfaces above; see lib/rook/demo.rb.
require "rook/demo"

module Rook
  class Error < StandardError; end
end
