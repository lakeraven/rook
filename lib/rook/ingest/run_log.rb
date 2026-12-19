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
    # "missing week YYYY-MM-DD (<mapping>)" line per missing period. A file
    # name that is not valid UTF-8 or ASCII (as +Dir.children+ can return), or holds
    # any +\p{C}+ character (newline included) or U+2028 or U+2029, is
    # written as its +String#inspect+ form (of its bytes when the encoding
    # is invalid), so a name can never start a line of its own and +to_s+
    # never raises on one.
    # Reasons are fixed strings or ExtractFailure messages, so the text never
    # carries a data cell.
    #
    # +write+ refuses (ArgumentError, nothing written) a path that resolves
    # inside the run's folder, through +..+ or a symlink included: the nearest
    # existing ancestor is resolved with +File.realpath+ and its path
    # components compared with the folder's. It also refuses, leaving the
    # target unchanged, a final path component that is a symlink (never
    # followed: the file is opened with +File::NOFOLLOW+) or an existing
    # target that is not a regular file or has more than one link, checked
    # with +fstat+ on the opened file before it is truncated.
    class RunLog
      STATUSES = %i[loaded skipped failed].freeze
      # Unicode Other (control, format, surrogate, private use, unassigned)
      # and the line and paragraph separators.
      UNPRINTABLE = /[\p{C}\u2028\u2029]/
      # No truncation on open: the opened file is checked first. Nonblocking,
      # so a FIFO with no reader fails instead of hanging.
      WRITE_FLAGS = File::WRONLY | File::CREAT | File::NOFOLLOW | File::NONBLOCK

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
        entries.each { |entry| lines << "#{entry.status} #{printable(entry.file)}: #{entry.reason}" }
        missing_periods.each { |gap| lines << "missing week #{gap[:period].iso8601} (#{gap[:mapping]})" }
        lines.map { |line| "#{line}\n" }.join
      end

      def write(path)
        target = resolve(path.to_s)
        folder = components(@folder)
        if target.first(folder.size) == folder
          raise ArgumentError, "the run log must be written outside the folder it reports on"
        end

        File.open(path.to_s, WRITE_FLAGS, 0o666) do |file|
          stat = file.stat
          unless stat.file? && stat.nlink == 1
            raise ArgumentError, "run log path #{path} is not a regular file with one link"
          end

          file.truncate(0)
          file.write(to_s)
        end
      rescue Errno::ELOOP, Errno::EMLINK, Errno::EISDIR, Errno::ENXIO
        raise ArgumentError, "run log path #{path} is not a regular file with one link"
      end

      private

      def printable(file)
        utf8 = file.encoding == Encoding::UTF_8 || file.ascii_only?
        return file.b.inspect unless utf8 && file.valid_encoding?

        file.match?(UNPRINTABLE) ? file.inspect : file
      end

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
