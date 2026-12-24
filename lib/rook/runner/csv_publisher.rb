# frozen_string_literal: true

require "csv"
require "fileutils"
require "securerandom"

module Rook
  module Runner
    # Publishes the reporting tables as CSV files in a folder, for a BI tool's
    # folder or text connector. Needs no database.
    #
    # A run writes every table into a new folder first and swaps it in only
    # when all of them are written, so a failed run leaves the previous tables
    # in place (#161: each refresh is atomic per run). The run log sits beside
    # the tables and survives each swap.
    class CsvPublisher
      CURRENT = "current"

      def initialize(folder:)
        @folder = folder
      end

      def describe = File.join(@folder, CURRENT)

      def publish(tables)
        FileUtils.mkdir_p(@folder)
        staging = File.join(@folder, ".staging-#{SecureRandom.hex(6)}")
        FileUtils.mkdir_p(staging)
        tables.each { |name, rows| write_csv(File.join(staging, "#{name}.csv"), Tables::SCHEMA.fetch(name).keys, rows) }

        current = File.join(@folder, CURRENT)
        previous = File.join(@folder, ".previous-#{SecureRandom.hex(6)}")
        moved = File.directory?(current)
        File.rename(current, previous) if moved
        begin
          File.rename(staging, current)
        rescue SystemCallError
          File.rename(previous, current) if moved && !File.exist?(current)
          raise
        end
        FileUtils.rm_rf(previous)
        current
      ensure
        FileUtils.rm_rf(staging) if staging && File.directory?(staging)
      end

      def append_run_log(row)
        FileUtils.mkdir_p(@folder)
        path = run_log_path
        new_file = !File.exist?(path)
        CSV.open(path, "a") do |csv|
          csv << Tables::RUN_LOG.keys if new_file
          csv << Tables::RUN_LOG.keys.map { |k| Tables.text(row[k]) }
        end
      end

      def last_run
        return nil unless File.exist?(run_log_path)

        CSV.read(run_log_path, headers: true)[-1]&.to_h
      end

      private

      def run_log_path = File.join(@folder, "run_log.csv")

      def write_csv(path, columns, rows)
        CSV.open(path, "w") do |csv|
          csv << columns
          rows.each { |row| csv << columns.map { |c| Tables.text(row[c]) } }
        end
      end
    end
  end
end
