# frozen_string_literal: true

require "date"

module Rook
  module Ingest
    # What one FolderSource run found, loaded, skipped and failed (rook#288).
    #
    # +entries+ holds one Entry per file the run judged: every entry found in
    # the folder, plus each ledger file of a run mapping that is no longer
    # there. +status+ is +:loaded+, +:skipped+ or +:failed+; +mapping+ is the
    # matching mapping name, or nil when the entry matched none or more than
    # one; +reason+ is a String. +found+ lists the folder's entry basenames.
    # +active(name)+ lists, sorted, the files whose resources the run yields
    # for that mapping, and +missing_periods+ the weeks an append mapping
    # lacks between its first and last active period, as
    # <tt>{ mapping:, period: }</tt> hashes.
    #
    # +to_s+ is a counts line ("found N, loaded N, skipped N, failed N"), one
    # "<status> <file>: <reason>" line per entry in entry order, then one
    # "missing week YYYY-MM-DD (<mapping>)" line per missing period. Reasons
    # are fixed strings or ExtractFailure messages, so the text never carries
    # a data cell.
    #
    # +write+ refuses (ArgumentError, nothing written) a path that resolves
    # inside the run's folder, through +..+ or a symlink included: the nearest
    # existing ancestor is resolved with +File.realpath+ and its path
    # components compared with the folder's.
    class RunLog
      STATUSES = %i[loaded skipped failed].freeze

      Entry = Data.define(:file, :mapping, :status, :reason)

      attr_reader :entries, :found, :missing_periods

      # +folder+ is the folder's realpath; +active+ maps a mapping name to its
      # active file names.
      def initialize(folder:, found:, entries:, active:, missing_periods:)
        @folder = folder.dup.freeze
        @found = found.map { |name| name.dup.freeze }.freeze
        @entries = entries.dup.freeze
        @active = active.to_h { |name, files| [ name, files.sort.freeze ] }.freeze
        @missing_periods = missing_periods.map { |gap| gap.dup.freeze }.freeze
      end

      def loaded
        files_with(:loaded)
      end

      def skipped
        files_with(:skipped)
      end

      def failed
        files_with(:failed)
      end

      def active(mapping)
        @active.fetch(mapping, [].freeze)
      end

      def to_s
        lines = [ "found #{found.size}, loaded #{loaded.size}, skipped #{skipped.size}, failed #{failed.size}" ]
        entries.each { |entry| lines << "#{entry.status} #{entry.file}: #{entry.reason}" }
        missing_periods.each { |gap| lines << "missing week #{gap[:period].iso8601} (#{gap[:mapping]})" }
        lines.map { |line| "#{line}\n" }.join
      end

      def write(path)
        target = resolve(path.to_s)
        folder = components(@folder)
        if target.first(folder.size) == folder
          raise ArgumentError, "the run log must be written outside the folder it reports on"
        end

        File.write(path.to_s, to_s)
      end

      private

      def files_with(status)
        entries.select { |entry| entry.status == status }.map(&:file)
      end

      # Path components of +path+ with its nearest existing ancestor resolved.
      # The part below that ancestor does not exist yet, so a +.+ or +..+ in
      # it cannot be resolved and is refused.
      def resolve(path)
        raise ArgumentError, "run log path must not be empty" if path.empty?

        absolute = path.start_with?(File::SEPARATOR) ? path : File.join(Dir.pwd, path)
        parts = components(absolute)
        rest = []
        until exists?(File.join(File::SEPARATOR, *parts))
          rest.unshift(parts.pop)
        end
        if rest.any? { |part| [ ".", ".." ].include?(part) }
          raise ArgumentError, "run log path #{path} does not resolve"
        end

        components(File.realpath(File.join(File::SEPARATOR, *parts))) + rest
      rescue SystemCallError
        raise ArgumentError, "run log path #{path} does not resolve"
      end

      # Present without following a final symlink, so a dangling link is
      # resolved (and refused) rather than written through.
      def exists?(path)
        File.lstat(path)
        true
      rescue SystemCallError
        false
      end

      def components(path)
        path.split(File::SEPARATOR).reject(&:empty?)
      end
    end
  end
end
