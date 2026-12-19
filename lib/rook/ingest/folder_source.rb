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
    # loading. A file whose bytes equal those of a ledger file or a file
    # loaded in the run under the same mapping fails (across mappings the
    # visit check below applies). A file already in the ledger is re-read and
    # re-validated every run and stays active while its size and digest
    # match the ledger ("already loaded"); a mismatch fails it ("changed
    # after it loaded") and a missing file fails as no longer in the folder.
    # Its ledger entry is kept either way. A ledger file still in the folder
    # that its mapping's pattern no longer matches fails once ("no longer
    # matches the file pattern"), and one whose ledger period is not the
    # period its name carries fails ("ledger period does not match the file
    # name"); neither counts toward the weekly grid, gaps or the newest
    # snapshot. Only ExtractFailure, and SystemCallError or IOError while
    # reading, become per-file failures; anything else propagates.
    #
    # One visit is counted once: a file whose Encounters share a visit
    # (Rook::Ingest.visit_key) or whose resources share a (resourceType, id)
    # with a file accepted earlier in the run, in any mapping, fails as
    # restating it, yields nothing and is not added to the ledger.
    #
    # +append+: every loaded period stays active, and every period lies on
    # the PERIOD_DAYS grid of the mapping's earliest period among its ledger
    # entries (missing, changed or unreadable ones included) and the files
    # accepted this run. A period off that grid, or on a week already taken,
    # fails ("overlaps or is off the weekly grid"); a ledger entry doing so
    # yields nothing. Every grid week with no active file between the first
    # and last active period is reported missing.
    # +replace+: the newest file that loads (or verifies) is the only active
    # one; anything older is skipped as superseded without being validated.
    # No file at or before the newest ledger period loads except that ledger
    # snapshot itself, so when it fails nothing older becomes active.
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
        @visits = {}
        @ids = {}
        resources = []
        by_mapping = match(names)

        @mappings.each do |mapping|
          accepted = run_mapping(mapping, by_mapping.fetch(mapping.name, []), names)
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

      # Candidates per mapping name; unmatched and ambiguous entries, and
      # ledger files their mapping's pattern no longer matches, are logged
      # here.
      def match(names)
        by_mapping = Hash.new { |hash, key| hash[key] = [] }
        names.each do |name|
          stale = stale_entry(name)
          if stale
            log(name, stale.mapping, :failed, "no longer matches the file pattern", stale.period)
            next
          end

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

      # A ledger entry of a run mapping for +name+ whose pattern no longer
      # matches +name+, or nil.
      def stale_entry(name)
        @ledger.entries.find do |entry|
          mapping = @mappings.find { |candidate| candidate.name == entry.mapping }
          entry.file == name && mapping && mapping.period_for(name).nil?
        end
      end

      # Ledger entries whose period is the one their file name carries go on
      # to the mode; a present file whose ledger period is not is failed
      # here, and an absent one is no longer in the folder. A present ledger
      # file that is not a candidate of this mapping was logged by +match+.
      def run_mapping(mapping, candidates, names)
        ledgered = []
        @ledger.entries.each do |entry|
          next unless entry.mapping == mapping.name

          present = names.include?(entry.file)
          next if present && candidates.none? { |candidate| candidate.file == entry.file }

          if mapping.period_for(entry.file) == entry.period
            ledgered << entry
          elsif present
            log(entry.file, mapping.name, :failed, "ledger period does not match the file name", mapping.period_for(entry.file))
          else
            log_missing(entry)
          end
        end
        fresh = candidates.reject { |candidate| @ledger.entry(mapping.name, candidate.file) }

        if mapping.load_mode == "replace"
          run_replace(mapping, ledgered, fresh, names)
        else
          run_append(mapping, ledgered, fresh, names)
        end
      end

      # The ledger weeks are placed on the grid first: the earliest anchors
      # it, and a later one off it or on a week already placed fails. Then
      # every placed and new week runs in period order (a ledger week before
      # a new one of the same period); a new week must sit on the grid of
      # the earliest placed week, or with none placed of the earliest new
      # week accepted, on a week not yet taken.
      def run_append(mapping, ledgered, fresh, names)
        placed = []
        ledgered.sort_by { |entry| [ entry.period, entry.file ] }.each do |entry|
          clash = grid_clash(placed.first, placed, entry.period)
          clash ? log_off_grid(mapping, entry.file, entry.period, clash) : placed << entry
        end

        accepted = []
        (placed + fresh).sort_by { |item| [ item.period, item.is_a?(LoadLedger::Entry) ? 0 : 1, item.file ] }.each do |item|
          kept =
            if item.is_a?(LoadLedger::Entry)
              names.include?(item.file) ? verify(mapping, item) : log_missing(item)
            else
              taken = placed + accepted.map(&:entry)
              clash = grid_clash(placed.first || accepted.first&.entry, taken, item.period)
              clash ? log_off_grid(mapping, item.file, item.period, clash) : load_new(mapping, item)
            end
          accepted << kept if kept
        end
        record_gaps(mapping, accepted.map { |item| item.entry.period })
        accepted
      end

      # The entry +period+ clashes with: +anchor+ when it is off the anchor's
      # grid, else a taken entry of the same period, else nil.
      def grid_clash(anchor, taken, period)
        return nil unless anchor
        return anchor unless (period - anchor.period).to_i % PERIOD_DAYS == 0

        taken.find { |entry| entry.period == period }
      end

      def log_off_grid(mapping, file, period, clash)
        log(file, mapping.name, :failed, "period #{period.iso8601} overlaps or is off the weekly grid of #{clash.file}", period)
      end

      # Newest first; the first file that loads or verifies wins. Nothing at
      # or before the newest ledger period loads except that ledger snapshot
      # itself, so a failed newest snapshot never brings back an older one.
      def run_replace(mapping, ledgered, fresh, names)
        newest = ledgered.max_by { |entry| [ entry.period, entry.file ] }
        winner = nil
        (ledgered + fresh).sort_by { |item| [ item.period, item.file ] }.reverse_each do |item|
          if winner
            log(item.file, mapping.name, :skipped, "superseded by #{winner.entry.file}", item.period)
          elsif newest && item != newest && item.period <= newest.period
            log(item.file, mapping.name, :skipped, "superseded by #{newest.file}", item.period)
          elsif item.is_a?(LoadLedger::Entry)
            winner = names.include?(item.file) ? verify(mapping, item) : log_missing(item)
          else
            winner = load_new(mapping, item)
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
        return nil unless resources && !restated?(mapping, entry.file, entry.period, resources)

        log(entry.file, mapping.name, :skipped, "already loaded", entry.period)
        accept(entry, resources)
      end

      def load_new(mapping, candidate)
        bytes = read(candidate.file, mapping, candidate.period)
        return nil unless bytes

        size = bytes.bytesize
        sha256 = Digest::SHA256.hexdigest(bytes)
        twin = (@ledger.entries + @added).find do |entry|
          entry.mapping == mapping.name && entry.sha256 == sha256 && entry.size == size
        end
        if twin
          return log(candidate.file, mapping.name, :failed, "same content as #{twin.file}", candidate.period)
        end

        resources = validate(mapping, candidate.file, size, sha256, candidate.period)
        return nil unless resources && !restated?(mapping, candidate.file, candidate.period, resources)

        entry = LoadLedger::Entry.new(
          mapping: mapping.name, file: candidate.file, size: size, sha256: sha256, period: candidate.period
        )
        @added << entry
        log(candidate.file, mapping.name, :loaded, "new file for period #{candidate.period.iso8601}", candidate.period)
        accept(entry, resources)
      end

      # True (logged) when a resource of +file+ shares a visit or a
      # (resourceType, id) with a file accepted earlier in the run. The
      # reason names only that file, never the patient.
      def restated?(mapping, file, period, resources)
        earlier = resources.lazy.filter_map { |resource| @ids[resource_key(resource)] || @visits[Ingest.visit_key(resource)] }.first
        return false unless earlier

        log(file, mapping.name, :failed, "restates a visit already loaded from #{earlier}", period)
        true
      end

      def accept(entry, resources)
        resources.each do |resource|
          @ids[resource_key(resource)] ||= entry.file
          visit = Ingest.visit_key(resource)
          @visits[visit] ||= entry.file if visit
        end
        Accepted.new(entry: entry, resources: resources)
      end

      def resource_key(resource)
        [ resource["resourceType"], resource["id"] ]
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
