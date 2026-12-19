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
    # loaded in the run under the same mapping, at or before its period,
    # fails as the same content (a copy of a later file, or one across
    # mappings, meets the visit check below). A file already in the ledger
    # is re-read and re-validated every run and stays active while its
    # size and digest
    # match the ledger ("already loaded"); a mismatch fails it ("changed
    # after it loaded") and a missing file fails as no longer in the folder.
    # Its ledger entry is kept either way. A ledger file still in the folder
    # that its mapping's pattern no longer matches fails once ("no longer
    # matches the file pattern"), and one whose ledger period is not the
    # period its name carries fails ("ledger period does not match the file
    # name"); neither counts toward the weekly grid or gaps. Only
    # ExtractFailure, and SystemCallError or IOError while reading, become
    # per-file failures; anything else propagates.
    #
    # A run has two phases. First every ledger file of every mapping is
    # verified (mappings in name order, files in period order) and its
    # visits and ids registered; only then is any new file of any mapping
    # judged. One visit is counted once: a file whose Encounters share a
    # visit (Rook::Ingest.visit_key) or whose resources share a
    # (resourceType, id) with a file accepted earlier in the run, in any
    # mapping, fails as restating it, yields nothing and is not added to the
    # ledger, so a new file never displaces a verified ledger file.
    #
    # +append+: every loaded period stays active, and every period lies on
    # the PERIOD_DAYS grid of the mapping's earliest period among its ledger
    # entries (missing, changed or unreadable ones included) and the files
    # accepted this run. A period off that grid, or on a week already taken,
    # fails ("overlaps or is off the weekly grid"); a ledger entry doing so
    # yields nothing. Every grid week with no active file between the first
    # and last active period is reported missing.
    # +replace+: the newest file that loads (or verifies) is the only active
    # one; a new snapshot newer than the newest ledger period that loads
    # supersedes the verified ledger snapshot (restating its visits is
    # allowed), and anything else is skipped as superseded without being
    # validated. The newest ledger period is taken over all the mapping's
    # ledger entries (missing, mismatched or no longer matching ones
    # included), each at the later of its ledger period and the period its
    # name carries when the pattern still matches it. Nothing at or before
    # it loads or becomes active except that newest entry verifying itself,
    # so when it fails nothing older becomes active.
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
      # One mapping's run: +ledgered+ are its ledger entries whose period is
      # the one their name carries, +fresh+ its candidates not in the ledger,
      # and +newest+ (replace only) the ledger entry at +bound+, the newest
      # ledger period.
      Plan = Data.define(:mapping, :ledgered, :fresh, :newest, :bound)
      # The ledger side of a Plan after the first phase: the ledger entries
      # placed on the grid (append) or the newest one (replace), and those
      # that verified.
      Verified = Data.define(:placed, :accepted)
      private_constant :Candidate, :Accepted, :Plan, :Verified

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

        plans = @mappings.map { |mapping| plan(mapping, by_mapping.fetch(mapping.name, []), names) }
        verified = plans.map { |plan| verify_ledger(plan, names) }
        plans.zip(verified).each do |plan, ledger_side|
          accepted = judge_new(plan, ledger_side)
          @active[plan.mapping.name] = accepted.map { |item| item.entry.file }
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
      def plan(mapping, candidates, names)
        ledgered = []
        entries = @ledger.entries.select { |entry| entry.mapping == mapping.name }
        entries.each do |entry|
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
        newest = entries.max_by { |entry| [ counted_period(mapping, entry), entry.file ] }
        bound = newest && counted_period(mapping, newest)
        Plan.new(mapping: mapping, ledgered: ledgered, fresh: fresh, newest: newest, bound: bound)
      end

      # A ledger entry counts toward the newest replace snapshot at the later
      # of its ledger period and the period its name carries, when the
      # mapping's pattern still matches the name.
      def counted_period(mapping, entry)
        [ entry.period, mapping.period_for(entry.file) ].compact.max
      end

      # First phase, before any new file is judged: append places the ledger
      # weeks on the grid (the earliest anchors it, and a later one off it or
      # on a week already placed fails) and verifies them in period order;
      # replace verifies only its newest ledger snapshot, and only when that
      # entry's period is the one its name carries.
      def verify_ledger(plan, names)
        mapping = plan.mapping
        placed = []
        if mapping.load_mode == "replace"
          placed << plan.newest if plan.ledgered.include?(plan.newest)
        else
          plan.ledgered.sort_by { |entry| [ entry.period, entry.file ] }.each do |entry|
            clash = grid_clash(placed.first, placed, entry.period)
            clash ? log_off_grid(mapping, entry.file, entry.period, clash) : placed << entry
          end
        end
        accepted = placed.filter_map { |entry| names.include?(entry.file) ? verify(mapping, entry) : log_missing(entry) }
        Verified.new(placed: placed, accepted: accepted)
      end

      def judge_new(plan, verified)
        if plan.mapping.load_mode == "replace"
          judge_replace(plan, verified)
        else
          judge_append(plan, verified)
        end
      end

      # New weeks run in period order; each must sit on the grid of the
      # earliest placed ledger week, or with none placed of the earliest new
      # week accepted, on a week not yet taken.
      def judge_append(plan, verified)
        mapping = plan.mapping
        verified.accepted.each { |item| log_already_loaded(mapping, item.entry) }
        loaded = []
        plan.fresh.sort_by { |candidate| [ candidate.period, candidate.file ] }.each do |candidate|
          taken = verified.placed + loaded.map(&:entry)
          clash = grid_clash(verified.placed.first || loaded.first&.entry, taken, candidate.period)
          kept = clash ? log_off_grid(mapping, candidate.file, candidate.period, clash) : load_new(mapping, candidate)
          loaded << kept if kept
        end
        accepted = (verified.accepted + loaded).sort_by { |item| [ item.entry.period, item.entry.file ] }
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

      # New snapshots newer than the newest ledger period run newest first;
      # the first that loads wins and supersedes the verified ledger
      # snapshot, whose visits it may restate. Otherwise that snapshot stays
      # active. Nothing else at or before the newest ledger period loads, so
      # a failed newest snapshot never brings back an older one.
      def judge_replace(plan, verified)
        mapping = plan.mapping
        kept = verified.accepted.first
        newer, older = plan.fresh.sort_by { |candidate| [ candidate.period, candidate.file ] }.reverse
          .partition { |candidate| plan.bound.nil? || candidate.period > plan.bound }
        winner = nil
        newer.each do |candidate|
          if winner
            log(candidate.file, mapping.name, :skipped, "superseded by #{winner.entry.file}", candidate.period)
          else
            winner = load_new(mapping, candidate, superseding: kept&.entry)
          end
        end
        if winner && kept
          release(kept.entry)
          register(winner.entry, winner.resources)
          log(kept.entry.file, mapping.name, :skipped, "superseded by #{winner.entry.file}", kept.entry.period)
        elsif kept
          log_already_loaded(mapping, kept.entry)
          winner = kept
        end

        by = winner ? winner.entry.file : plan.newest&.file
        (older + (plan.ledgered - [ plan.newest ])).each do |item|
          log(item.file, mapping.name, :skipped, "superseded by #{by}", item.period)
        end
        winner ? [ winner ] : []
      end

      def log_missing(entry)
        log(entry.file, entry.mapping, :failed, "no longer in the folder", entry.period)
      end

      # A ledger file that is still in the folder. Its "already loaded" line
      # is written once the second phase knows it stays active.
      def verify(mapping, entry)
        bytes = read(entry.file, mapping, entry.period)
        return nil unless bytes

        unless bytes.bytesize == entry.size && Digest::SHA256.hexdigest(bytes) == entry.sha256
          return log(entry.file, mapping.name, :failed, "changed after it loaded", entry.period)
        end

        resources = validate(mapping, entry.file, entry.size, entry.sha256, entry.period)
        return nil unless resources && !restated?(mapping, entry.file, entry.period, resources)

        accept(entry, resources)
      end

      def log_already_loaded(mapping, entry)
        log(entry.file, mapping.name, :skipped, "already loaded", entry.period)
      end

      # +superseding+ is the ledger snapshot a new replace snapshot would
      # supersede; restating its visits is not a restatement.
      def load_new(mapping, candidate, superseding: nil)
        bytes = read(candidate.file, mapping, candidate.period)
        return nil unless bytes

        size = bytes.bytesize
        sha256 = Digest::SHA256.hexdigest(bytes)
        twin = (@ledger.entries + @added).find do |entry|
          entry.mapping == mapping.name && entry.period <= candidate.period && entry.sha256 == sha256 && entry.size == size
        end
        if twin
          return log(candidate.file, mapping.name, :failed, "same content as #{twin.file}", candidate.period)
        end

        resources = validate(mapping, candidate.file, size, sha256, candidate.period)
        return nil unless resources && !restated?(mapping, candidate.file, candidate.period, resources, superseding)

        entry = LoadLedger::Entry.new(
          mapping: mapping.name, file: candidate.file, size: size, sha256: sha256, period: candidate.period
        )
        @added << entry
        log(candidate.file, mapping.name, :loaded, "new file for period #{candidate.period.iso8601}", candidate.period)
        accept(entry, resources)
      end

      # True (logged) when a resource of +file+ shares a visit or a
      # (resourceType, id) with a file accepted earlier in the run, other
      # than +except+. The reason names only that file, never the patient.
      def restated?(mapping, file, period, resources, except = nil)
        earlier = resources.lazy
          .flat_map { |resource| [ @ids[resource_key(resource)], @visits[Ingest.visit_key(resource)] ] }
          .find { |owner| owner && owner != except }
        return false unless earlier

        log(file, mapping.name, :failed, "restates a visit already loaded from #{earlier.file}", period)
        true
      end

      def accept(entry, resources)
        register(entry, resources)
        Accepted.new(entry: entry, resources: resources)
      end

      # Registers the visits and ids of +entry+'s resources under +entry+,
      # leaving any already registered to their first file.
      def register(entry, resources)
        resources.each do |resource|
          @ids[resource_key(resource)] ||= entry
          visit = Ingest.visit_key(resource)
          @visits[visit] ||= entry if visit
        end
      end

      # Drops the visits and ids of a superseded snapshot.
      def release(entry)
        @ids.delete_if { |_, owner| owner == entry }
        @visits.delete_if { |_, owner| owner == entry }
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
