# frozen_string_literal: true

require "bigdecimal"
require "date"

module Rook
  module Runner
    # The reporting tables the runner publishes, with fixed column names and
    # types (#161). Every publisher writes the same tables, so a site can move
    # from the CSV folder to the database without changing its BI model.
    #
    # Types: text, integer, decimal, date. A display column that may hold
    # "fewer than 11" is text; its exact_ twin is the number.
    module Tables
      SCHEMA = {
        "provider_week" => {
          week_start: :date, provider_id: :text, provider_name: :text, department: :text,
          completed_visits: :integer, no_shows: :integer, work_rvus: :decimal
        },
        "clinic_week" => { week_start: :date, completed_visits: :integer },
        "file_status" => {
          source: :text, file: :text, layout: :text, status: :text, reason: :text, rows: :integer,
          superseded_rows: :integer, earliest_date: :date, latest_date: :date
        },
        "provider_week_check" => {
          week_start: :date, provider_id: :text, provider_name: :text,
          published_visits: :decimal, our_visits: :text, visits_check: :text,
          published_no_shows: :decimal, our_no_shows: :text, no_shows_check: :text,
          published_rvus: :decimal, our_rvus: :text, rvus_check: :text,
          exact_visits: :integer, exact_no_shows: :integer, exact_rvus: :decimal
        },
        "clinic_week_check" => {
          week_start: :date, our_all_visits: :text, our_listed_visits: :text, our_not_listed_visits: :text,
          published_total: :decimal, total_check: :text, exact_all_visits: :integer, exact_not_listed_visits: :integer
        }
      }.freeze

      RUN_LOG = {
        started_at: :text, finished_at: :text, site: :text, command: :text, exit_code: :integer,
        files_loaded: :integer, files_rejected: :integer, rook_version: :text
      }.freeze

      module_function

      # Returns { table name => rows }, each row a Hash keyed by the schema's
      # columns in order. Comparison tables appear only when published
      # numbers are configured.
      def build(report, data, statuses)
        tables = {
          "provider_week" => report.provider_weeks.map do |r|
            { week_start: r.week_start, provider_id: r.provider_id, provider_name: r.provider_name,
              department: r.department, completed_visits: r.completed_visits, no_shows: r.no_shows,
              work_rvus: r.work_rvus.round(2) }
          end,
          "clinic_week" => report.clinic_weeks,
          "file_status" => statuses.map do |s|
            { source: s.role, file: s.file, layout: s.layout, status: s.status, reason: s.reason, rows: s.rows,
              superseded_rows: s.superseded, earliest_date: s.earliest, latest_date: s.latest }
          end
        }
        published = data["published_provider_week"]
        if published && !published.empty?
          tables["provider_week_check"] = report.compare_providers(published)
          clinic = data["published_clinic_week"]
          tables["clinic_week_check"] = report.compare_clinic(clinic, published) if clinic && !clinic.empty?
        end
        tables.to_h { |name, rows| [ name, rows.map { |row| shape(name, row) } ] }
      end

      def shape(name, row)
        SCHEMA.fetch(name).to_h { |column, type| [ column, cast(row.fetch(column), type) ] }
      end

      # Display text for a cell, the same for every publisher.
      def text(value)
        case value
        when nil then nil
        when BigDecimal then value.frac.zero? ? value.to_i.to_s : value.to_s("F")
        when Date then value.iso8601
        else value.to_s
        end
      end

      def cast(value, type)
        return nil if value.nil?

        case type
        when :text then text(value)
        when :integer, :date then value
        when :decimal then BigDecimal(value.to_s)
        end
      end
    end
  end
end
