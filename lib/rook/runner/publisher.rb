# frozen_string_literal: true

require "csv"
require "fileutils"
require "securerandom"

module Rook
  module Runner
    # Writes the reporting tables a BI tool reads, as CSV files in the publish
    # folder. A run writes every table into a new folder first and swaps it in
    # only when all of them are written, so a failed run leaves the previous
    # tables in place (#161: each refresh is atomic per run).
    #
    # Power BI Desktop reads these with its Folder or Text/CSV connector. The
    # same tables are meant to move into a localhost database later (ADR 0003);
    # the table names and columns stay the same.
    class Publisher
      CURRENT = "current"

      def initialize(folder)
        @folder = folder
      end

      def current_path = File.join(@folder, CURRENT)

      # +tables+ maps table name to an array of hashes (same keys in each row).
      def publish(tables)
        FileUtils.mkdir_p(@folder)
        staging = File.join(@folder, ".staging-#{SecureRandom.hex(6)}")
        FileUtils.mkdir_p(staging)
        tables.each { |name, rows| write_csv(File.join(staging, "#{name}.csv"), rows) }

        previous = File.join(@folder, ".previous-#{SecureRandom.hex(6)}")
        File.rename(current_path, previous) if File.directory?(current_path)
        File.rename(staging, current_path)
        FileUtils.rm_rf(previous)
        current_path
      ensure
        FileUtils.rm_rf(staging) if staging && File.directory?(staging)
      end

      # Appends one line per run to the run log, which lives beside the
      # published tables and survives each swap.
      def append_run_log(row)
        FileUtils.mkdir_p(@folder)
        path = File.join(@folder, "run_log.csv")
        new_file = !File.exist?(path)
        CSV.open(path, "a") do |csv|
          csv << row.keys if new_file
          csv << row.values
        end
      end

      private

      def write_csv(path, rows)
        CSV.open(path, "w") do |csv|
          next if rows.empty?

          csv << rows.first.keys
          rows.each { |row| csv << row.values.map { |v| v.is_a?(BigDecimal) ? v.to_s("F") : v } }
        end
      end
    end
  end
end
