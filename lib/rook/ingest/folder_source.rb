# frozen_string_literal: true

require "date"
require "digest"
require_relative "load_ledger"
require_relative "report_mapping"
require_relative "run_log"
require_relative "tabular_feed"

module Rook
  module Ingest
    # A folder of report extracts that a site drops files into, read as one
    # declared +:report_extract+ source (rook#288). Each ReportMapping carries
    # +load_mode+ and +file_pattern+; a file belongs to the one mapping whose
    # pattern its basename matches, and the pattern's period is the file's
    # week.
    #
    # The folder is read only: +Dir.children+, +File.lstat+ and +File.binread+.
    # Nothing in it is written, renamed, moved, deleted, chmodded or touched,
    # and only its direct entries are considered. An entry that is not a
    # regular file (a directory or any symlink, which is never followed)
    # fails. An entry matching no mapping is skipped; one matching several
    # fails.
    #
    # +run+ returns a Run: its +each_resource+ yields the resources of the
    # active files, its +log+ is a RunLog, and its +ledger+ is a new
    # LoadLedger (the given one is never changed). A new file is read once
    # (size and SHA-256 recorded), validated in full by TabularFeed, then
    # re-hashed; a different size or digest fails it as changed while
    # loading. A file whose bytes equal a ledger file's or another file
    # loaded in the run fails. A file already in the ledger is re-read and
    # re-validated every run and stays active while its size and digest
    # match the ledger ("already loaded"); a mismatch fails it ("changed
    # after it loaded") and a missing file fails as no longer in the folder.
    # Its ledger entry is kept either way. Only ExtractFailure, and
    # SystemCallError or IOError while reading, become per-file failures;
    # anything else propagates.
    #
    # +append+: every loaded period stays active. A new period within
    # PERIOD_DAYS of an active one fails as overlapping, and whole weeks
    # missing between the first and last active period are reported.
    # +replace+: the newest file that loads (or verifies) is the only active
    # one; anything older is skipped as superseded without being validated.
    #
    # Mappings run in name order and files in period order, so the log does
    # not depend on the order mappings are given in.
    class FolderSource
      PERIOD_DAYS = 7

      # One run's outcome. +each_resource+ makes it a feed for
      # Rook::Ingest.load.
      class Run
        attr_reader :source, :log, :ledger

        def initialize(source:, log:, ledger:, resources:)
          @source = source
          @log = log
          @ledger = ledger
          @resources = resources.freeze
        end

        def each_resource(&block)
          return enum_for(:each_resource) unless block

          @resources.each(&block)
        end
      end

      Candidate = Data.define(:file, :mapping, :period)
      Accepted = Data.define(:entry, :resources)
      private_constant :Candidate, :Accepted

      attr_reader :source

      def initialize(folder:, mappings:, source:, ledger: LoadLedger.new)
        @folder = folder.to_s
        raise ArgumentError, "folder #{@folder} is not a directory" unless File.directory?(@folder)
        unless source.respond_to?(:report_extract?) && source.report_extract?
          raise ArgumentError, "source channel must be report_extract"
        end
        raise ArgumentError, "ledger must be a LoadLedger" unless ledger.is_a?(LoadLedger)

        @mappings = validate_mappings(mappings)
        @source = source
        @ledger = ledger
      end

      def run
        names = Dir.children(@folder).sort
        @entries = []
        @added = []
        @active = {}
        @gaps = []
        resources = []
        by_mapping = match(names)

        @mappings.each do |mapping|
          accepted = run_mapping(mapping, by_mapping.fetch(mapping.name, []))
          @active[mapping.name] = accepted.map { |item| item.entry.file }
          accepted.each { |item| resources.concat(item.resources) }
        end

        log = RunLog.new(
          folder: File.realpath(@folder), found: names, entries: ordered_entries,
          active: @active, missing_periods: @gaps
        )
        Run.new(source: @source, log: log, ledger: @ledger.with(@added), resources: resources)
      end

      private

      def validate_mappings(mappings)
        unless mappings.is_a?(Array) && !mappings.empty? && mappings.all?(ReportMapping)
          raise ArgumentError, "mappings must be a non-empty list of ReportMapping"
        end
        undeclared = mappings.find { |mapping| mapping.load_mode.nil? || mapping.file_pattern.nil? }
        raise ArgumentError, "mapping #{undeclared.name} declares no load_mode and file_pattern" if undeclared

        repeated = mappings.map(&:name).tally.find { |_, count| count > 1 }
        raise ArgumentError, "two mappings are named #{repeated.first}" if repeated

        mappings.sort_by(&:name).freeze
      end

      # Candidates per mapping name; unmatched and ambiguous entries are
      # logged here.
      def match(names)
        by_mapping = Hash.new { |hash, key| hash[key] = [] }
        names.each do |name|
          matches = @mappings.filter_map { |mapping| [ mapping, mapping.period_for(name) ] if mapping.period_for(name) }
          case matches.size
          when 0 then log(name, nil, :skipped, "matches no mapping")
          when 1
            mapping, period = matches.first
            by_mapping[mapping.name] << Candidate.new(file: name, mapping: mapping, period: period)
          else
            log(name, nil, :failed, "matches more than one mapping (#{matches.map { |item| item.first.name }.join(', ')})")
          end
        end
        by_mapping
      end

      def run_mapping(mapping, candidates)
        ledgered = @ledger.entries.select { |entry| entry.mapping == mapping.name }
        fresh = candidates.reject { |candidate| @ledger.entry(mapping.name, candidate.file) }
        present = candidates.map(&:file)
        missing = ledgered.reject { |entry| present.include?(entry.file) }

        if mapping.load_mode == "replace"
          run_replace(mapping, candidates, missing)
        else
          run_append(mapping, ledgered - missing, fresh, missing)
        end
      end

      # Ledger files first, so a new period is checked against every active one.
      def run_append(mapping, ledgered, fresh, missing)
        missing.each { |entry| log_missing(entry) }
        accepted = ledgered.sort_by(&:period).filter_map { |entry| verify(mapping, entry) }
        fresh.sort_by(&:period).each do |candidate|
          overlap = accepted.find { |item| (item.entry.period - candidate.period).abs < PERIOD_DAYS }
          if overlap
            log(candidate.file, mapping.name, :failed, "period #{candidate.period.iso8601} overlaps #{overlap.entry.file}", candidate.period)
            next
          end

          item = load_new(mapping, candidate)
          accepted = (accepted + [ item ]).sort_by { |kept| kept.entry.period } if item
        end
        record_gaps(mapping, accepted.map { |item| item.entry.period })
        accepted
      end

      # Newest first; the first file that loads or verifies wins.
      def run_replace(mapping, candidates, missing)
        pending = (candidates.map { |candidate| [ candidate.period, candidate ] } +
                   missing.map { |entry| [ entry.period, entry ] }).sort_by { |period, item| [ period, item.file ] }.reverse
        winner = nil
        pending.each do |period, item|
          if winner
            log(item.file, mapping.name, :skipped, "superseded by #{winner.entry.file}", period)
          elsif item.is_a?(LoadLedger::Entry)
            log_missing(item)
          else
            entry = @ledger.entry(mapping.name, item.file)
            winner = entry ? verify(mapping, entry) : load_new(mapping, item)
          end
        end
        winner ? [ winner ] : []
      end

      def log_missing(entry)
        log(entry.file, entry.mapping, :failed, "no longer in the folder", entry.period)
      end

      # A ledger file that is still in the folder.
      def verify(mapping, entry)
        bytes = read(entry.file, mapping, entry.period)
        return nil unless bytes

        unless bytes.bytesize == entry.size && Digest::SHA256.hexdigest(bytes) == entry.sha256
          return log(entry.file, mapping.name, :failed, "changed after it loaded", entry.period)
        end

        resources = validate(mapping, entry.file, entry.size, entry.sha256, entry.period)
        return nil unless resources

        log(entry.file, mapping.name, :skipped, "already loaded", entry.period)
        Accepted.new(entry: entry, resources: resources)
      end

      def load_new(mapping, candidate)
        bytes = read(candidate.file, mapping, candidate.period)
        return nil unless bytes

        size = bytes.bytesize
        sha256 = Digest::SHA256.hexdigest(bytes)
        twin = (@ledger.entries + @added).find { |entry| entry.sha256 == sha256 && entry.size == size }
        if twin
          return log(candidate.file, mapping.name, :failed, "same content as #{twin.file}", candidate.period)
        end

        resources = validate(mapping, candidate.file, size, sha256, candidate.period)
        return nil unless resources

        entry = LoadLedger::Entry.new(
          mapping: mapping.name, file: candidate.file, size: size, sha256: sha256, period: candidate.period
        )
        @added << entry
        log(candidate.file, mapping.name, :loaded, "new file for period #{candidate.period.iso8601}", candidate.period)
        Accepted.new(entry: entry, resources: resources)
      end

      # The file's bytes, or nil (logged) when it is not a regular file or
      # cannot be read.
      def read(file, mapping, period)
        path = File.join(@folder, file)
        unless File.lstat(path).file?
          return log(file, mapping.name, :failed, "not a regular file", period)
        end

        File.binread(path)
      rescue SystemCallError, IOError
        log(file, mapping.name, :failed, "could not read #{file}", period)
      end

      # Validates the whole file, then confirms it still has the bytes read
      # before validation. Returns the resources, or nil (logged).
      def validate(mapping, file, size, sha256, period)
        path = File.join(@folder, file)
        resources = TabularFeed.new(path: path, mapping: mapping, source: @source).each_resource.to_a
        after = read(file, mapping, period)
        return nil unless after
        return resources if after.bytesize == size && Digest::SHA256.hexdigest(after) == sha256

        log(file, mapping.name, :failed, "changed while loading", period)
      rescue ExtractFailure => error
        log(file, mapping.name, :failed, error.message, period)
      end

      # Whole weeks with no active file between the first and last active
      # period.
      def record_gaps(mapping, periods)
        periods.each_cons(2) do |earlier, later|
          week = earlier + PERIOD_DAYS
          while week + PERIOD_DAYS <= later
            @gaps << { mapping: mapping.name, period: week }
            week += PERIOD_DAYS
          end
        end
      end

      # Returns nil, so a failing step can +return log(...)+.
      def log(file, mapping, status, reason, period = nil)
        order = [ mapping ? 0 : 1, mapping.to_s, period || Date.new(0), file ]
        @entries << [ order, RunLog::Entry.new(file: file, mapping: mapping, status: status, reason: reason) ]
        nil
      end

      # Matched entries by mapping name then period, then the rest by name.
      def ordered_entries
        @entries.sort_by(&:first).map(&:last)
      end
    end
  end
end
