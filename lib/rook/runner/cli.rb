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
      rescue StandardError => e
        # Anything unexpected is a run that could not finish (2), never Ruby's
        # default exit 1, which a scheduler would read as a partial load.
        @err.puts "#{command} failed: #{describe_error(e)}"
        FAILED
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
        publisher = config.publisher
        data, statuses = read_all(config)
        print_statuses(statuses)
        code = exit_code(statuses)
        if code == FAILED
          @out.puts "load: nothing published; the previous tables are unchanged"
          log_run(publisher, config, started, code, statuses)
          return code
        end

        report = WeeklyProviderReport.new(encounters: data["encounters"], appointments: data["appointments"], rules: config.rules)
        tables = Tables.build(report, data, statuses)
        begin
          where = publisher.publish(tables)
        rescue StandardError => e
          @err.puts "load failed: #{describe_error(e)}; the previous tables are unchanged"
          return FAILED
        end
        print_comparison(tables)
        @out.puts "load: published #{tables.size} tables to #{where}"
        log_run(publisher, config, started, code, statuses)
        code
      end

      def status(config)
        last = config.publisher.last_run
        unless last
          @out.puts "status: no runs yet"
          return OK
        end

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

      # The run log is written after the tables. When it cannot be written,
      # the tables (or their absence) stand and only the log is missing a line.
      def log_run(publisher, config, started, code, statuses)
        write_run_log(publisher, config, started, code, statuses)
      rescue StandardError => e
        @err.puts "warning: the run log could not be written (#{describe_error(e)}); the tables above stand as reported"
      end

      def describe_error(error)
        if defined?(PG::Error) && error.is_a?(PG::Error)
          "database error (#{error.class.name.split('::').last})"
        elsif error.is_a?(SystemCallError) || error.is_a?(PostgresPublisher::PublishError)
          error.message
        else
          error.class.name.split("::").last
        end
      end

      def write_run_log(publisher, config, started, code, statuses)
        publisher.append_run_log(
          started_at: started.iso8601, finished_at: Time.now.iso8601, site: config.site, command: "load",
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
