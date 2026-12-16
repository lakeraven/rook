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
    # hand-written ones it names). The shared lock pins every other file: the README, the LICENSE,
    # the schema and each program's program.yaml. The locks themselves are the only files no lock
    # pins. Paths in a lock are sorted.
    module Lock
      LOCK_PATH = %r{\A(?<program>[^/]+)/(?<release>[^/]+)\.lock\.json\z}
      SHARED_LOCK = "definitions.lock.json"

      module_function

      # The lock text for a release. `files` maps each path under <program>/ to its bytes.
      def build(release:, files:)
        pinned = files.sort.to_h { |path, bytes| [ path, Digest::SHA256.hexdigest(bytes) ] }
        "#{JSON.pretty_generate({ "release" => release, "files" => pinned })}\n"
      end

      # The shared lock text for a definitions/ directory: every file that is not a lock and
      # that no release lock pins.
      def build_shared(root)
        files = files_under(root)
        covered = release_pins(root, files).values.flatten
        shared = files.reject { |rel| lock_file?(rel) || covered.include?(rel) }
        pinned = shared.to_h { |rel| [ rel, Digest::SHA256.file(File.join(root, rel)).hexdigest ] }
        "#{JSON.pretty_generate({ "files" => pinned })}\n"
      end

      # Writes definitions.lock.json under `root` and returns its path.
      def write_shared(root)
        path = File.join(root, SHARED_LOCK)
        File.write(path, build_shared(root))
        path
      end

      # Offenses (strings naming the file, relative to root) for a definitions/
      # directory: a pinned file that is missing or changed, a file that no lock
      # pins, a missing or unreadable lock, and any binary file.
      def offenses(root)
        files = files_under(root)
        found = binary_offenses(root, files)
        releases = files.select { |rel| LOCK_PATH.match?(rel) }
        found << "no <program>/<release>.lock.json under #{File.basename(root)}/" if releases.empty?
        pinned = []
        (releases + [ SHARED_LOCK ]).each do |lock_rel|
          unless files.include?(lock_rel)
            found << "#{lock_rel}: is missing" if lock_rel == SHARED_LOCK
            next
          end

          paths, problems = read_lock(root, lock_rel)
          found.concat(problems)
          found.concat(paths.filter_map { |rel, sha| pin_offense(root, files, rel, sha, lock_rel) })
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

      def lock_file?(rel) = rel == SHARED_LOCK || LOCK_PATH.match?(rel)

      # { release lock path => [the files it pins, relative to root] } for every release lock under root.
      def release_pins(root, files)
        files.select { |rel| LOCK_PATH.match?(rel) }.to_h do |lock_rel|
          paths, = read_lock(root, lock_rel)
          [ lock_rel, paths.keys ]
        end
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
        match = LOCK_PATH.match(lock_rel)
        prefix = match ? "#{match[:program]}/" : ""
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
