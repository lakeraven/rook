# frozen_string_literal: true

# Rook::Crs — the CRS-faithful measure engine (rook#2).
#
# Targets IHS CRS 26.0. GPRA measure logic is encoded from the v25 evidence
# (the published measure definitions and the BGP v25.1 M source, superseded by
# 26.0 — docs/measures/). The 26.0 text delta changes no encoded rule (see the
# dossiers' CRS 26.0 delta). M evidence is still v25.1 (superseded). Evaluated over FHIR
# resources shaped per docs/measures/fhir-mapping.md. Verified by the parity
# features (features/parity/), which the #99 harness also runs against real
# CRS. Deliberately DISTINCT from the UDS/eCQM-shaped Rook::Demo measures:
# same clinical topics, different programs, different logic — see the
# divergence flags in each dossier.
require "rook/crs/terminology"
require "rook/crs/population"
require "rook/crs/measures"
require "rook/crs/national_gpra_report"
require "rook/crs/report_renderer"
require "rook/crs/definitions" # rook#232: the v26.0 definitions as data

module Rook
  module Crs
  end
end
