# frozen_string_literal: true

module Rook
  module Runner
    # Reads every CSV file in a source folder through the folder's layout
    # (#162, folder source). It only reads: it never moves, renames or deletes
    # the site's files.
    #
    # Each file loads whole or not at all. When two files carry the same row
    # key (for example overlapping weekly pulls), the most recently modified
    # file wins and the superseded rows are counted in the file status.
    class FolderSource
      FileStatus = Data.define(:role, :file, :layout, :status, :reason, :rows, :superseded, :earliest, :latest)

      def initialize(source)
        @source = source
      end

      def files
        Dir.children(@source.folder)
           .select { |name| name.downcase.end_with?(".csv") && File.file?(File.join(@source.folder, name)) }
           .sort_by { |name| [ File.mtime(File.join(@source.folder, name)), name ] }
           .map { |name| File.join(@source.folder, name) }
      end

      # Returns [rows, statuses].
      def read
        layout = @source.layout
        merged = {}
        unkeyed = []
        statuses = []
        found = files
        if found.empty?
          statuses << status(nil, "rejected", "no CSV files in the folder", 0, 0, nil, nil)
          return [ [], statuses ]
        end

        found.each do |path|
          rows = layout.read(path)
          superseded = 0
          rows.each do |row|
            if layout.key
              superseded += 1 if merged.key?(row[layout.key])
              merged[row[layout.key]] = row
            else
              unkeyed << row
            end
          end
          dates = rows.filter_map { |r| r["visit_date"] || r["week_start"] }
          statuses << status(path, "loaded", nil, rows.size, superseded, dates.min, dates.max)
        rescue ExtractLayout::RejectedFile => e
          statuses << status(path, "rejected", e.message, 0, 0, nil, nil)
        end

        # A row superseded by a later file is replaced, not double-counted.
        [ merged.values + unkeyed, statuses ]
      end

      private

      def status(path, state, reason, rows, superseded, earliest, latest)
        FileStatus.new(role: @source.role, file: path ? File.basename(path) : "(none)", layout: @source.layout.name,
                       status: state, reason: reason, rows: rows, superseded: superseded,
                       earliest: earliest, latest: latest)
      end
    end
  end
end
