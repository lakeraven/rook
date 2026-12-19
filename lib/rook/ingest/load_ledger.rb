# frozen_string_literal: true

require "date"

module Rook
  module Ingest
    # A load ledger handed to LoadLedger.from_h is not the shape LoadLedger#to_h
    # writes (wrong version, unknown or missing key, a mistyped value, or one
    # mapping and file listed twice).
    class InvalidLedgerError < StandardError; end

    # The files a FolderSource has accepted, which the caller persists between
    # runs (rook#288). Each entry is one (mapping, file) with the byte size and
    # SHA-256 hex digest the file had when it loaded and the period its name
    # carries. A ledger is immutable: a run returns a new one and never changes
    # the ledger it was given.
    #
    # +to_h+ is JSON-friendly: string keys, +version+ 1, and +entries+ in order,
    # each with exactly +mapping+, +file+, +size+, +sha256+ and +period+ (ISO
    # +YYYY-MM-DD+). +from_h+ accepts exactly that shape and raises
    # InvalidLedgerError for anything else, so a damaged ledger fails closed
    # rather than loading a file twice. +mapping+ and +file+ are non-empty
    # valid UTF-8 (or ASCII) strings with no +\p{C}+ character (newline
    # included), U+2028 or U+2029, and +file+ is a basename; +size+ is a
    # non-negative Integer;
    # +sha256+ is 64 lowercase hex characters. One mapping and file appear at
    # most once; the same file under two mappings is allowed. Neither method
    # aliases the caller's objects.
    class LoadLedger
      VERSION = 1
      TOP_LEVEL_KEYS = %w[version entries].freeze
      ENTRY_KEYS = %w[mapping file size sha256 period].freeze
      SHA256_HEX = /\A[0-9a-f]{64}\z/
      ISO_DATE = /\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/
      # Unicode Other (control, format, surrogate, private use, unassigned)
      # and the line and paragraph separators.
      UNPRINTABLE = /[\p{C}\u2028\u2029]/

      Entry = Data.define(:mapping, :file, :size, :sha256, :period)

      attr_reader :entries

      def self.from_h(data)
        unless exact_keys?(data, TOP_LEVEL_KEYS)
          raise InvalidLedgerError, "ledger must have exactly the keys #{TOP_LEVEL_KEYS.join(' and ')}"
        end
        unless data["version"].is_a?(Integer) && data["version"] == VERSION
          raise InvalidLedgerError, "ledger version must be #{VERSION}"
        end
        raise InvalidLedgerError, "ledger entries must be a list" unless data["entries"].is_a?(Array)

        new(data["entries"].map { |entry| parse_entry(entry) })
      end

      def self.parse_entry(entry)
        unless exact_keys?(entry, ENTRY_KEYS)
          raise InvalidLedgerError, "ledger entry must have exactly the keys #{ENTRY_KEYS.join(' ')}"
        end

        Entry.new(
          mapping: string_value(entry["mapping"], "mapping"),
          file: file_value(entry["file"]),
          size: size_value(entry["size"]),
          sha256: sha256_value(entry["sha256"]),
          period: period_value(entry["period"])
        )
      end

      # String keys only, so mixed String and Symbol keys never reach a sort.
      def self.exact_keys?(data, keys)
        data.is_a?(Hash) && data.keys.all?(String) && data.keys.sort == keys.sort
      end

      def self.string_value(value, what)
        raise InvalidLedgerError, "ledger #{what} must be a non-empty string" unless value.is_a?(String) && !value.empty?
        utf8 = value.encoding == Encoding::UTF_8 || value.ascii_only?
        unless utf8 && value.valid_encoding? && !value.match?(UNPRINTABLE)
          raise InvalidLedgerError, "ledger #{what} must be printable text"
        end

        value.dup.freeze
      end

      def self.file_value(value)
        file = string_value(value, "file")
        if file.include?("/") || [ ".", ".." ].include?(file)
          raise InvalidLedgerError, "ledger file must be a basename"
        end

        file
      end

      def self.size_value(value)
        raise InvalidLedgerError, "ledger size must be a non-negative integer" unless value.is_a?(Integer) && value >= 0

        value
      end

      def self.sha256_value(value)
        raise InvalidLedgerError, "ledger sha256 must be 64 lowercase hex characters" unless value.is_a?(String) && value.match?(SHA256_HEX)

        value.dup.freeze
      end

      def self.period_value(value)
        date = nil
        if value.is_a?(String) && value.match?(ISO_DATE)
          year, month, day = value.split("-").map { |part| Integer(part, 10) }
          date = Date.new(year, month, day) if Date.valid_date?(year, month, day)
        end
        raise InvalidLedgerError, "ledger period must be a YYYY-MM-DD date" unless date

        date
      end
      private_class_method :parse_entry, :exact_keys?, :string_value, :file_value, :size_value, :sha256_value, :period_value

      # +entries+ are Entry values; one mapping and file at most once.
      def initialize(entries = [])
        entries = entries.to_a
        unless entries.all?(Entry)
          raise InvalidLedgerError, "ledger entries must be LoadLedger::Entry values"
        end
        repeated = entries.map { |entry| [ entry.mapping, entry.file ] }.tally.find { |_, count| count > 1 }
        if repeated
          mapping, file = repeated.first
          raise InvalidLedgerError, "ledger lists #{file} under #{mapping} more than once"
        end

        @entries = entries.dup.freeze
      end

      # The entry for +file+ under +mapping+, or nil.
      def entry(mapping, file)
        @entries.find { |candidate| candidate.mapping == mapping && candidate.file == file }
      end

      # A new ledger with +added+ after this ledger's entries.
      def with(added)
        self.class.new(@entries + added.to_a)
      end

      def to_h
        {
          "version" => VERSION,
          "entries" => @entries.map do |entry|
            {
              "mapping" => entry.mapping.dup,
              "file" => entry.file.dup,
              "size" => entry.size,
              "sha256" => entry.sha256.dup,
              "period" => entry.period.iso8601
            }
          end
        }
      end
    end
  end
end
