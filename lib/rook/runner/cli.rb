# frozen_string_literal: true

require "time"

module Rook
  module Runner
    # The command-line runner (ADR 0003, #164). A batch job: it opens no
    # ports and reads only the configured folders.
    #
    #   rook check  <config>   validate every file; publish nothing
    #   rook load   <config>   validate, compute and publish the tables
    #   rook status <config>   show the last run from the run log
    #
    # Exit codes: 0 everything loaded, 1 some files rejected and the rest
    # loaded, 2 nothing loaded or the run could not finish, 3 configuration
    # error.
    class CLI
      OK = 0
      PARTIAL = 1
      FAILED = 2
      CONFIG_ERROR = 3

      USAGE = "usage: rook check|load|status <site-config.yml>"

      def self.start(argv, out: $stdout, err: $stderr) = new(out: out, err: err).run(argv)

      def initialize(out:, err:)
        @out = out
        @err = err
      end

      def run(argv)
        command, config_path = argv
        unless %w[check load status].include?(command) && config_path
          @err.puts USAGE
          return CONFIG_ERROR
        end

        config = SiteConfig.load(config_path)
        send(command, config)
      rescue SiteConfig::ConfigError, ExtractLayout::InvalidLayoutError => e
        @err.puts "configuration error: #{e.message}"
        CONFIG_ERROR
      end

      private

      def check(config)
        statuses = read_all(config).last
        print_statuses(statuses)
        code = exit_code(statuses)
        @out.puts(code == OK ? "check: every file is valid; nothing was published" : "check: see the rejected files above; nothing was published")
        code
      end

      def load(config)
        started = Time.now
        data, statuses = read_all(config)
        print_statuses(statuses)
        code = exit_code(statuses)
        if code == FAILED
          log_run(config, started, "load", code, statuses)
          @out.puts "load: nothing published; the previous tables are unchanged"
          return code
        end

        report = WeeklyProviderReport.new(encounters: data["encounters"], appointments: data["appointments"], rules: config.rules)
        tables = build_tables(report, data, statuses)
        path = Publisher.new(config.publish_folder).publish(tables)
        log_run(config, started, "load", code, statuses)
        print_comparison(tables)
        @out.puts "load: published #{tables.size} tables to #{path}"
        code
      rescue SystemCallError => e
        @err.puts "load failed: #{e.class.name.split('::').last}; the previous tables are unchanged"
        FAILED
      end

      def status(config)
        path = File.join(config.publish_folder, "run_log.csv")
        unless File.exist?(path)
          @out.puts "status: no runs yet"
          return OK
        end

        last = CSV.read(path, headers: true)[-1]
        @out.puts "last run: #{last['finished_at']} #{last['command']} exit #{last['exit_code']}: " \
                  "#{last['files_loaded']} files loaded, #{last['files_rejected']} rejected"
        Integer(last["exit_code"])
      end

      def read_all(config)
        data = {}
        statuses = []
        config.sources.each do |role, source|
          rows, file_statuses = FolderSource.new(source).read
          data[role] = rows
          statuses.concat(file_statuses)
        end
        [ data, statuses ]
      end

      # 0 when every file loaded; 2 when a required source has nothing loaded;
      # 1 otherwise.
      def exit_code(statuses)
        required_ok = SiteConfig::REQUIRED_ROLES.all? do |role|
          statuses.any? { |s| s.role == role && s.status == "loaded" }
        end
        return FAILED unless required_ok
        return PARTIAL if statuses.any? { |s| s.status == "rejected" }

        OK
      end

      def build_tables(report, data, statuses)
        tables = {
          "provider_week" => report.provider_weeks.map do |r|
            { week_start: r.week_start.iso8601, provider_id: r.provider_id, provider_name: r.provider_name,
              department: r.department, completed_visits: r.completed_visits, no_shows: r.no_shows,
              work_rvus: r.work_rvus.round(2) }
          end,
          "clinic_week" => report.clinic_weeks.map { |w| { week_start: w[:week_start].iso8601, completed_visits: w[:completed_visits] } },
          "file_status" => statuses.map do |s|
            { source: s.role, file: s.file, layout: s.layout, status: s.status, reason: s.reason, rows: s.rows,
              superseded_rows: s.superseded, earliest_date: s.earliest&.iso8601, latest_date: s.latest&.iso8601 }
          end
        }
        published = data["published_provider_week"]
        if published && !published.empty?
          tables["provider_week_check"] = report.compare_providers(published).map { |row| iso_dates(row) }
          clinic = data["published_clinic_week"]
          if clinic && !clinic.empty?
            tables["clinic_week_check"] = report.compare_clinic(clinic, published).map { |row| iso_dates(row) }
          end
        end
        tables
      end

      def iso_dates(row) = row.transform_values { |v| v.is_a?(Date) ? v.iso8601 : v }

      def log_run(config, started, command, code, statuses)
        Publisher.new(config.publish_folder).append_run_log(
          started_at: started.iso8601, finished_at: Time.now.iso8601, site: config.site, command: command,
          exit_code: code, files_loaded: statuses.count { |s| s.status == "loaded" },
          files_rejected: statuses.count { |s| s.status == "rejected" }, rook_version: Rook::VERSION
        )
      end

      def print_statuses(statuses)
        statuses.each do |s|
          line = "#{s.status.ljust(8)} #{s.role}/#{s.file}"
          line += s.status == "loaded" ? " (#{s.rows} rows#{s.superseded.positive? ? ", #{s.superseded} replaced by a later file" : ''})" : ": #{s.reason}"
          @out.puts line
        end
      end

      def print_comparison(tables)
        rows = tables["provider_week_check"]
        return unless rows

        %i[visits_check no_shows_check rvus_check].each do |check|
          matched = rows.count { |r| r[check] == WeeklyProviderReport::MATCH }
          @out.puts "#{check.to_s.sub('_check', '').tr('_', '-')}: #{matched} of #{rows.size} match"
        end
        clinic = tables["clinic_week_check"]
        return unless clinic

        matched = clinic.count { |r| r[:total_check] == WeeklyProviderReport::MATCH }
        @out.puts "clinic totals: #{matched} of #{clinic.size} weeks match"
      end
    end
  end
end
