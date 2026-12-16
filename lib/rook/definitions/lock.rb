# frozen_string_literal: true

require "digest"
require "json"

module Rook
  module Definitions
    # The lock pins every file of a release by sha256, so a hand edit, a file
    # added or removed without the extractor, or a committed binary fails CI
    # naming the file. A lock lives beside its release:
    #
    #   <program>/<release>.lock.json  {"release": "26.0", "files": {"<path under <program>/>": "<sha256>"}}
    #
    # Paths in the lock are relative to <program>/ and sorted.
    module Lock
      LOCK_PATH = %r{\A(?<program>[^/]+)/(?<release>[^/]+)\.lock\.json\z}

      module_function

      # The lock text for a release. `files` maps each path under <program>/ to its bytes.
      def build(release:, files:)
        pinned = files.sort.to_h { |path, bytes| [ path, Digest::SHA256.hexdigest(bytes) ] }
        "#{JSON.pretty_generate({ "release" => release, "files" => pinned })}\n"
      end

      # Offenses (strings naming the file, relative to root) for a definitions/
      # directory: a pinned file that is missing or changed, a file of a locked
      # release that the lock does not list, a missing lock, and any binary file.
      def offenses(root)
        files = files_under(root)
        found = binary_offenses(root, files)
        locks = files.filter_map { |rel| LOCK_PATH.match(rel) }
        found << "no <program>/<release>.lock.json under #{File.basename(root)}/" if locks.empty?
        locks.each { |lock| found.concat(lock_offenses(root, files, lock)) }
        found
      end

      def files_under(root)
        Dir.glob("**/*", File::FNM_DOTMATCH, base: root)
           .select { |rel| File.file?(File.join(root, rel)) }
           .sort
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

      def lock_offenses(root, files, lock)
        program = lock[:program]
        lock_rel = lock[0]
        data = JSON.parse(File.read(File.join(root, lock_rel), encoding: "UTF-8"))
        pinned = data.fetch("files").transform_keys { |path| "#{program}/#{path}" }
        found = pinned.filter_map { |rel, sha| pin_offense(root, files, rel, sha) }
        prefix = "#{program}/#{lock[:release]}"
        (files.select { |rel| rel.start_with?("#{prefix}/") } | files.select { |rel| rel == "#{prefix}.json" })
          .reject { |rel| pinned.key?(rel) }
          .each { |rel| found << "#{rel}: is not listed in #{lock_rel}" }
        found
      rescue JSON::ParserError, KeyError, NoMethodError => e
        [ "#{lock_rel}: is not a lock file (#{e.class})" ]
      end

      def pin_offense(root, files, rel, sha)
        return "#{rel}: is listed in the lock but missing" unless files.include?(rel)
        return nil if Digest::SHA256.file(File.join(root, rel)).hexdigest == sha

        "#{rel}: differs from the checksum in the lock (edited by hand? re-run the extractor)"
      end
    end
  end
end
