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
    # active files, its +log+ is a RunLog, its +ledger+ is a new
    # LoadLedger (the given one is never changed), and its
    # +supplied_elements+ are those of the mappings with an active file and
    # no failed file or missing week (rook#158). A new file is read once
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
    # A file whose basename is in the ledger under a mapping name other than
    # the one now matching it (a renamed mapping, or one left out of the
    # run) fails ("already loaded under mapping <name>"), yields nothing and
    # is not added to the ledger. A file the ledger lists under more than
    # one mapping fails once ("claimed by more than one mapping in the
    # ledger (<names>)"), before any other ledger check, yields nothing and
    # is not added to the ledger.
    #
    # Before any phase, the ledger-verified files are read and validated
    # with nothing registered: each append mapping's ledger files placed on
    # the grid whose size and digest match, and each replace mapping's
    # newest ledger snapshot that does ("held"). An append ledger week
    # sharing a visit or id with an earlier such week kept in its mapping
    # fails there ("restates a visit already loaded from <file>") and
    # claims nothing. Each of these claims its
    # visits and ids in a claim index listing every claimant per key. Each
    # replace mapping with a held snapshot then chooses once, in name
    # order, the newest new snapshot that restates nothing another
    # mapping claims there, and a chosen one adds its own claims for the
    # mappings after it. A held snapshot takes part unless one is chosen to
    # supersede it. Files of different
    # mappings whose Encounters share a visit are all refused ("refused:
    # shares N visit(s) with <file>; neither file loads", never naming the
    # patient): each fails as a ledger file that changed after it loaded
    # would, and the ledger is left as it was. Their visits and ids stay
    # blocked for the run: any file sharing one, of any mapping, its own
    # included, fails ("restates a visit claimed by <file>, refused this
    # run"), yields nothing and is not added to the ledger.
    #
    # A run has three phases, mappings in name order and files in period
    # order within each: (1) every append mapping's ledger files not
    # refused are verified and their visits and ids registered; (2) each
    # replace mapping's chosen snapshot, or with none its held snapshot not
    # refused, has its visits and ids reserved under it;
    # then each replace mapping with a held snapshot settles: its chosen
    # snapshot, which restates nothing registered or reserved by another
    # mapping, supersedes the held one, else the held one stays and is
    # registered, and its reservation is dropped; (3) new append files and the chosen
    # new snapshots of replace mappings with nothing held are judged
    # together in mapping name order, so new files of different mappings
    # meet in name order. One visit is counted once: a file whose
    # Encounters share a visit (Rook::Ingest.visit_key) or whose resources
    # share a (resourceType, id) with a file registered earlier in the run,
    # in any mapping, or with another mapping's reserved held snapshot,
    # fails as restating it, yields nothing and is not added to the ledger,
    # so a file of one mapping never displaces another mapping's verified
    # snapshot.
    #
    # +append+: every loaded period stays active, and every period lies on
    # the PERIOD_DAYS grid of the mapping's earliest period among its ledger
    # entries (missing, changed or unreadable ones included) and the files
    # accepted this run. A period off that grid, or on a week already taken,
    # fails ("overlaps or is off the weekly grid"); a ledger entry doing so
    # yields nothing. Every grid week with no active file between the
    # earliest and latest of the grid-placed ledger weeks (missing, changed
    # or unreadable ones included) and the new weeks accepted is reported
    # missing.
    # +replace+: the newest file that loads (or verifies) is the only active
    # one; a new snapshot newer than the newest ledger period that loads
    # supersedes the ledger snapshot (it may restate that snapshot's visits
    # and no others), and anything else is skipped as superseded without
    # being validated. The newest ledger period is taken over all the mapping's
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
      # Rook::Ingest.load. +supplied_elements+ (rook#158) is the data
      # elements of the mappings with at least one active file in this run,
      # no failed file in this run's log and no missing period, in
      # Rook::SourceCoverage::ELEMENTS order: a mapping with no file loaded,
      # a failed file or a missing week supplies nothing.
      class Run
        attr_reader :source, :log, :ledger

        def initialize(source:, log:, ledger:, resources:, mappings:)
          @source = source
          @log = log
          @ledger = ledger
          @resources = resources.freeze
          @mappings = mappings
        end

        def each_resource(&block)
          return enum_for(:each_resource) unless block

          @resources.each(&block)
        end

        def supplied_elements
          complete = @mappings.select { |mapping| complete?(mapping.name) }
          Rook::SourceCoverage.ordered(complete.flat_map(&:supplied_elements))
        end

        private

        def complete?(name)
          !log.active(name).empty? &&
            log.entries.none? { |entry| entry.status == :failed && entry.mapping == name } &&
            log.missing_periods.none? { |gap| gap[:mapping] == name }
        end
      end

      Candidate = Data.define(:file, :mapping, :period)
      Accepted = Data.define(:entry, :resources)
      # One mapping's run: +ledgered+ are its ledger entries whose period is
      # the one their name carries, +fresh+ its candidates not in the ledger,
      # and +newest+ (replace only) the ledger entry at +bound+, the newest
      # ledger period.
      Plan = Data.define(:mapping, :ledgered, :fresh, :newest, :bound)
      # The ledger side of an append Plan: the ledger entries placed on the
      # grid, and those that checked (after the first phase, those that
      # verified and registered). Their "already loaded" lines are written
      # once the third phase knows they stay active.
      Verified = Data.define(:placed, :accepted)
      # A replace Plan after the second phase: +held+ the resources of its
      # newest ledger snapshot when that read and validated (never
      # registered), +chosen+ the newest new snapshot that may supersede it,
      # still unregistered, and +rest+ the newer snapshots not yet tried.
      Choice = Data.define(:plan, :newest, :held, :chosen, :rest, :older)
      private_constant :Candidate, :Accepted, :Plan, :Verified, :Choice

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
        @reserved = { ids: {}, visits: {} }
        @blocked = { ids: {}, visits: {} }
        resources = []
        by_mapping = match(names)

        plans = @mappings.map { |mapping| plan(mapping, by_mapping.fetch(mapping.name, []), names) }
        replace, append = plans.partition { |plan| plan.mapping.load_mode == "replace" }
        verified = append.to_h { |plan| [ plan.mapping.name, verify_append_ledger(plan, names) ] }
        held = replace.to_h { |plan| [ plan.mapping.name, hold(plan, names) ] }
        plans.each do |plan|
          verified.fetch(plan.mapping.name, nil)&.accepted&.each { |item| reserve(item.entry, item.resources) }
          newest, snapshot = held[plan.mapping.name]
          reserve(newest, snapshot) if snapshot
        end
        holding, rest = replace.partition { |plan| held[plan.mapping.name].last }
        choices = holding.to_h do |plan|
          choice = choose_replace(plan, *held[plan.mapping.name])
          reserve(choice.chosen.entry, choice.chosen.resources) if choice.chosen
          [ plan.mapping.name, choice ]
        end
        @reserved.each_value(&:clear)
        snapshots = choices.values.filter_map do |choice|
          Accepted.new(entry: choice.newest, resources: choice.held) unless choice.chosen
        end
        claimants = verified.values.flat_map(&:accepted) + snapshots
        refused = refuse_shared_visits(claimants)
        claimants.each { |item| reserve(item.entry, item.resources, @blocked) if refused.include?(item.entry) }
        append.each { |plan| verified[plan.mapping.name] = register_append_ledger(plan.mapping, verified[plan.mapping.name], refused) }
        held.transform_values! { |newest, snapshot| [ newest, (snapshot unless refused.include?(newest)) ] }
        held.each do |name, (newest, snapshot)|
          chosen = choices[name]&.chosen
          if chosen
            reserve(chosen.entry, chosen.resources)
          elsif snapshot
            reserve(newest, snapshot)
          end
        end
        accepted = {}
        pending = {}
        choices.each do |name, choice|
          accepted[name] = settle_replace(refused.include?(choice.newest) ? choice.with(held: nil) : choice)
        end
        rest.each do |plan|
          choice = choose_replace(plan, *held[plan.mapping.name])
          choice.chosen ? pending[plan.mapping.name] = choice : accepted[plan.mapping.name] = settle_replace(choice)
        end
        plans.each do |plan|
          name = plan.mapping.name
          accepted[name] ||= pending.key?(name) ? settle_replace(pending[name]) : judge_append(plan, verified[name])
        end
        @mappings.each do |mapping|
          kept = accepted.fetch(mapping.name)
          @active[mapping.name] = kept.map { |item| item.entry.file }
          kept.each { |item| resources.concat(item.resources) }
        end

        log = RunLog.new(
          folder: File.realpath(@folder), found: names, entries: ordered_entries,
          active: @active, missing_periods: @gaps
        )
        Run.new(source: @source, log: log, ledger: @ledger.with(@added), resources: resources, mappings: @mappings)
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

      # Candidates per mapping name; unmatched and ambiguous entries, files
      # the ledger lists under more than one mapping, ledger files their
      # mapping's pattern no longer matches, and files in the ledger under
      # another mapping name are logged here.
      def match(names)
        by_mapping = Hash.new { |hash, key| hash[key] = [] }
        names.each do |name|
          claims = @ledger.entries.filter_map { |entry| entry.mapping if entry.file == name }.uniq.sort
          if claims.size > 1
            log(name, nil, :failed, "claimed by more than one mapping in the ledger (#{claims.join(', ')})")
            next
          end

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
            other = @ledger.entries.find { |entry| entry.file == name && entry.mapping != mapping.name }
            if other
              log(name, mapping.name, :failed, "already loaded under mapping #{other.mapping}", period)
              next
            end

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

      # Places an append mapping's ledger weeks on the grid (the earliest
      # anchors it, and a later one off it or on a week already placed
      # fails) and checks them in period order; a checked week restating an
      # earlier one kept fails. Nothing is registered.
      def verify_append_ledger(plan, names)
        mapping = plan.mapping
        placed = []
        plan.ledgered.sort_by { |entry| [ entry.period, entry.file ] }.each do |entry|
          clash = grid_clash(placed.first, placed, entry.period)
          clash ? log_off_grid(mapping, entry.file, entry.period, clash) : placed << entry
        end
        checked = placed.filter_map do |entry|
          next log_missing(entry) unless names.include?(entry.file)

          resources = check(mapping, entry)
          Accepted.new(entry: entry, resources: resources) if resources
        end
        Verified.new(placed: placed, accepted: keep_unrestated(mapping, checked))
      end

      # The checked ledger weeks, in period order, that share no visit or
      # (resourceType, id) with an earlier week kept; the others fail.
      def keep_unrestated(mapping, checked)
        seen = {}
        checked.select do |item|
          entry = item.entry
          keys = claim_keys(item.resources)
          earlier = keys.lazy.filter_map { |key| seen[key] }.first
          next log(entry.file, mapping.name, :failed, "restates a visit already loaded from #{earlier.file}", entry.period) if earlier

          keys.each { |key| seen[key] ||= entry }
        end
      end

      # First phase: registers the checked ledger weeks not refused, in
      # period order; one restating an earlier file fails.
      def register_append_ledger(mapping, verified, refused)
        accepted = verified.accepted.filter_map do |item|
          entry = item.entry
          next if refused.include?(entry) || restated?(mapping, entry.file, entry.period, item.resources)

          accept(entry, item.resources)
        end
        verified.with(accepted: accepted)
      end

      # Ledger-verified files of different mappings sharing a visit are all
      # refused (logged once each, naming every other file and the count of
      # distinct visits shared, never the patient). Returns their entries.
      def refuse_shared_visits(files)
        visits = files.to_h { |item| [ item.entry, item.resources.filter_map { |resource| Ingest.visit_key(resource) }.uniq ] }
        files.each_with_object([]) do |item, refused|
          entry = item.entry
          shares = files.filter_map do |other|
            next if other.entry.mapping == entry.mapping

            count = (visits[entry] & visits[other.entry]).size
            [ other.entry.file, count ] if count.positive?
          end
          next if shares.empty?

          claims = shares.sort.map { |file, count| "shares #{count} #{count == 1 ? 'visit' : 'visits'} with #{file}" }
          log(entry.file, entry.mapping, :failed, "refused: #{claims.join(', ')}; neither file loads", entry.period)
          refused << entry
        end
      end

      # Third phase: new weeks run in period order; each must sit on the grid
      # of the earliest placed ledger week, or with none placed of the
      # earliest new week accepted, on a week not yet taken.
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
        spanned = verified.placed.map(&:period) + loaded.map { |item| item.entry.period }
        record_gaps(mapping, spanned, accepted.map { |item| item.entry.period })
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

      # The newest ledger snapshot (only when its period is the one its name
      # carries) and its resources when it reads and validates, or nil
      # (logged). Nothing is registered.
      def hold(plan, names)
        newest = plan.newest if plan.ledgered.include?(plan.newest)
        held = newest && (names.include?(newest.file) ? check(plan.mapping, newest) : log_missing(newest))
        [ newest, held ]
      end

      # Adds +entry+ to the list of entries claiming each visit and id of
      # its resources in +tables+ (the reserved tables unless given), so a
      # file of another mapping restating one fails.
      def reserve(entry, resources, tables = @reserved)
        claim_keys(resources).each { |table, key| tables[table][key] = tables[table].fetch(key, []) | [ entry ] }
      end

      # The [table, key] pairs for the ids and visits of +resources+, in
      # resource order, ids first.
      def claim_keys(resources)
        resources.flat_map { |resource| [ [ :ids, resource_key(resource) ], [ :visits, Ingest.visit_key(resource) ] ] }
          .select(&:last)
      end

      # New snapshots newer than the newest ledger period are admitted
      # newest first, against what is registered, reserved or claimed by
      # another mapping; the first admitted is chosen. Restating its own held
      # snapshot is allowed because that is never registered while a newer
      # snapshot is chosen.
      def choose_replace(plan, newest, held)
        newer, older = plan.fresh.sort_by { |candidate| [ candidate.period, candidate.file ] }.reverse
          .partition { |candidate| plan.bound.nil? || candidate.period > plan.bound }
        chosen = nil
        chosen = admit(plan.mapping, newer.shift) until chosen || newer.empty?
        Choice.new(plan: plan, newest: newest, held: held, chosen: chosen, rest: newer, older: older)
      end

      # A mapping with a held snapshot settles in the second phase, before
      # any new append file is judged, and its reservation is dropped for
      # what it registers. One with none and a chosen snapshot settles in
      # the third phase in mapping name order, meeting new append files of
      # earlier mappings as any new file does; if the chosen one now
      # restates one, the rest of the newer snapshots are tried. The winner
      # supersedes the held snapshot; with no winner that snapshot stays
      # active if it restates nothing registered. Nothing else at or before
      # the newest ledger period loads, so a failed newest snapshot never
      # brings back an older one.
      def settle_replace(choice)
        plan = choice.plan
        mapping = plan.mapping
        @reserved.each_value { |table| table.each_value { |entries| entries.reject! { |entry| entry.mapping == mapping.name } } }
        newest = choice.newest
        chosen = choice.chosen
        if chosen && !restated?(mapping, chosen.entry.file, chosen.entry.period, chosen.resources)
          winner = commit(mapping, chosen)
        end
        choice.rest.each do |candidate|
          if winner
            log(candidate.file, mapping.name, :skipped, "superseded by #{winner.entry.file}", candidate.period)
          else
            winner = load_new(mapping, candidate)
          end
        end
        if winner && choice.held
          log(newest.file, mapping.name, :skipped, "superseded by #{winner.entry.file}", newest.period)
        elsif choice.held && !restated?(mapping, newest.file, newest.period, choice.held)
          log_already_loaded(mapping, newest)
          winner = accept(newest, choice.held)
        end

        by = winner ? winner.entry.file : plan.newest&.file
        (choice.older + (plan.ledgered - [ plan.newest ])).each do |item|
          log(item.file, mapping.name, :skipped, "superseded by #{by}", item.period)
        end
        winner ? [ winner ] : []
      end

      def log_missing(entry)
        log(entry.file, entry.mapping, :failed, "no longer in the folder", entry.period)
      end

      # A present ledger file's resources when its size and digest match the
      # ledger and it validates, or nil (logged). Nothing is registered.
      def check(mapping, entry)
        bytes = read(entry.file, mapping, entry.period)
        return nil unless bytes

        unless bytes.bytesize == entry.size && Digest::SHA256.hexdigest(bytes) == entry.sha256
          return log(entry.file, mapping.name, :failed, "changed after it loaded", entry.period)
        end

        validate(mapping, entry.file, entry.size, entry.sha256, entry.period)
      end

      def log_already_loaded(mapping, entry)
        log(entry.file, mapping.name, :skipped, "already loaded", entry.period)
      end

      def load_new(mapping, candidate)
        admitted = admit(mapping, candidate)
        admitted && commit(mapping, admitted)
      end

      # A new file read, checked against same-content files, validated and
      # checked for restatement, as an unregistered Accepted not yet in the
      # ledger or the log; or nil (logged).
      def admit(mapping, candidate)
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
        return nil unless resources && !restated?(mapping, candidate.file, candidate.period, resources)

        entry = LoadLedger::Entry.new(
          mapping: mapping.name, file: candidate.file, size: size, sha256: sha256, period: candidate.period
        )
        Accepted.new(entry: entry, resources: resources)
      end

      def commit(mapping, admitted)
        entry = admitted.entry
        @added << entry
        log(entry.file, mapping.name, :loaded, "new file for period #{entry.period.iso8601}", entry.period)
        accept(entry, admitted.resources)
      end

      # True (logged) when a resource of +file+ shares a visit or a
      # (resourceType, id) with a file accepted earlier in the run, a file
      # another mapping reserves or claims, or a file of any mapping refused
      # this run. The reason names only that file, never the patient.
      def restated?(mapping, file, period, resources)
        reason = resources.lazy.filter_map do |resource|
          id = resource_key(resource)
          visit = Ingest.visit_key(resource)
          earlier = @ids[id] || @visits[visit] || claim(@reserved, :ids, id, mapping) || claim(@reserved, :visits, visit, mapping)
          next "already loaded from #{earlier.file}" if earlier

          blocked = claim(@blocked, :ids, id) || claim(@blocked, :visits, visit)
          "claimed by #{blocked.file}, refused this run" if blocked
        end.first
        return false unless reason

        log(file, mapping.name, :failed, "restates a visit #{reason}", period)
        true
      end

      # The first entry, by period then file, listed under +key+ in +tables+
      # (only those of a mapping other than +mapping+ when given), or nil.
      def claim(tables, table, key, mapping = nil)
        tables[table].fetch(key, []).reject { |entry| entry.mapping == mapping&.name }.min_by { |entry| [ entry.period, entry.file ] }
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

      # Grid weeks with no active file between the earliest and latest of
      # +spanned+ (the placed ledger weeks and the new weeks accepted), all
      # on one grid.
      def record_gaps(mapping, spanned, active)
        return if spanned.empty?

        (spanned.min..spanned.max).step(PERIOD_DAYS) do |week|
          @gaps << { mapping: mapping.name, period: week } unless active.include?(week)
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
