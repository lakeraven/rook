# frozen_string_literal: true

require "digest"
require "json"

module Rook
  module Definitions
    # Two kinds of lock pin every file of definitions/ by sha256, so a hand edit, a file added
    # or removed without the tool, or a committed binary fails CI naming the file:
    #
    #   <program>/<release>.lock.json  {"release": "26.0", "files": {"<path under <program>/>": "<sha256>"}}
    #   definitions.lock.json          {"files": {"<path under definitions/>": "<sha256>"}}
    #
    # A release lock pins the files of that release, which the extractor writes (and the
    # hand-written ones it names). The shared lock pins a fixed set: LICENSE, README.md, the schema
    # and the program.yaml of each registered program, never anything else. A release lock exists
    # only for a registered (program, release) pair whose definitions are committed. The only files no lock pins are the locks so
    # named; a file named like a lock anywhere else, or a lock of an unregistered release, is an
    # ordinary unlisted file. Paths in a lock are sorted.
    module Lock
      SHARED_LOCK = "definitions.lock.json"
      SHARED_FILES = [ "LICENSE", "README.md", "schema/definition-1.json" ].freeze

      module_function

      # The lock text for a release. `files` maps each path under <program>/ to its bytes.
      def build(release:, files:)
        pinned = files.sort.to_h { |path, bytes| [ path, Digest::SHA256.hexdigest(bytes) ] }
        "#{JSON.pretty_generate({ "release" => release, "files" => pinned })}\n"
      end

      # The files the shared lock pins, sorted, relative to definitions/.
      def shared_paths
        (SHARED_FILES + Extract.programs.map { |program| "#{program}/program.yaml" }).sort
      end

      # The release locks that may exist, sorted: one per registered release whose definitions are
      # committed (Extract.register's `committed:`); a registered release still pending has none, relative to definitions/.
      def release_locks
        Extract.committed.map { |program, release| "#{program}/#{release}.lock.json" }.sort
      end

      # The shared lock text for a definitions/ directory: its fixed set of files, each as it is.
      def build_shared(root)
        pinned = shared_paths.to_h do |rel|
          path = File.join(root, rel)
          raise ExtractionError, "#{rel} is missing from #{root}; the shared lock pins it" unless File.file?(path)

          [ rel, Digest::SHA256.file(path).hexdigest ]
        end
        "#{JSON.pretty_generate({ "files" => pinned })}\n"
      end

      # Writes definitions.lock.json under `root` and returns its path.
      def write_shared(root)
        text = build_shared(root)
        path = File.join(root, SHARED_LOCK)
        File.write(path, text)
        path
      end

      # Offenses (strings naming the file, relative to root) for a definitions/
      # directory: a pinned file that is missing or changed, a file that no lock
      # pins, a missing or unreadable lock, a shared lock that pins other than its
      # fixed set, and any binary file.
      def offenses(root)
        files = files_under(root)
        found = binary_offenses(root, files)
        pinned = []
        (release_locks + [ SHARED_LOCK ]).each do |lock_rel|
          unless files.include?(lock_rel)
            found << "#{lock_rel}: is missing"
            next
          end

          paths, problems = read_lock(root, lock_rel)
          found.concat(problems)
          found.concat(paths.filter_map { |rel, sha| pin_offense(root, files, rel, sha, lock_rel) })
          found.concat(shared_set_offenses(paths)) if lock_rel == SHARED_LOCK && problems.empty?
          pinned.concat(paths.keys)
        end
        (files.reject { |rel| lock_file?(rel) } - pinned).each { |rel| found << "#{rel}: is not listed in any lock" }
        found
      end

      def files_under(root)
        Dir.glob("**/*", File::FNM_DOTMATCH, base: root)
           .select { |rel| File.file?(File.join(root, rel)) }
           .sort
      end

      # Only the shared lock and the release locks of registered releases are locks.
      def lock_file?(rel) = rel == SHARED_LOCK || release_locks.include?(rel)

      def shared_set_offenses(paths)
        extra = paths.keys - shared_paths
        missing = shared_paths - paths.keys
        extra.map { |rel| "#{SHARED_LOCK}: pins #{rel}, which is not one of the shared files" } +
          missing.map { |rel| "#{SHARED_LOCK}: does not pin #{rel}" }
      end

      def binary_offenses(root, files)
        files.filter_map do |rel|
          bytes = File.binread(File.join(root, rel))
          if rel.downcase.end_with?(".pdf") || bytes.start_with?("%PDF")
            "#{rel}: is a PDF; no binary is committed under definitions/"
          elsif bytes.include?("\x00".b)
            "#{rel}: holds a NUL byte; no binary is committed under definitions/"
          elsif !bytes.dup.force_encoding(Encoding::UTF_8).valid_encoding?
            "#{rel}: is not valid UTF-8; no binary is committed under definitions/"
          end
        end
      end

      # [{ path relative to root => sha256 }, problems] of the lock at lock_rel. A release lock's
      # paths are relative to its program directory and are returned relative to root.
      def read_lock(root, lock_rel)
        data = JSON.parse(File.read(File.join(root, lock_rel), encoding: "UTF-8"))
        prefix = lock_rel == SHARED_LOCK ? "" : "#{lock_rel.split('/').first}/"
        [ data.fetch("files").transform_keys { |path| "#{prefix}#{path}" }, [] ]
      rescue JSON::ParserError, KeyError, NoMethodError, TypeError => e
        [ {}, [ "#{lock_rel}: is not a lock file (#{e.class})" ] ]
      end

      def pin_offense(root, files, rel, sha, lock_rel)
        return "#{rel}: is listed in #{lock_rel} but missing" unless files.include?(rel)
        return nil if Digest::SHA256.file(File.join(root, rel)).hexdigest == sha

        "#{rel}: differs from the checksum in #{lock_rel} (edited by hand? re-run the tool that writes it)"
      end
    end
  end
end
