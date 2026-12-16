# frozen_string_literal: true

require "rook/version"

module Rook
  # The site runner (ADR 0003): loads a site's report extracts from folders on
  # the analyst's workstation and publishes reporting tables a BI tool reads.
  # It is a batch job over local files. It opens no ports and sends nothing
  # anywhere.
  module Runner
  end
end

require "rook/runner/extract_layout"
require "rook/runner/site_config"
require "rook/runner/folder_source"
require "rook/runner/weekly_provider_report"
require "rook/runner/tables"
require "rook/runner/csv_publisher"
require "rook/runner/postgres_publisher"
require "rook/runner/cli"
