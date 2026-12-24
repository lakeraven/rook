# frozen_string_literal: true

require "csv"
require "date"
require "yaml"
require "bigdecimal"

module Rook
  module Runner
    # A declared layout for one kind of site report extract (ADR 0003, #162).
    #
    # A layout names the headers a file must carry, which of them are dates or
    # numbers, the banner lines a host may put above the header, and the key
    # that identifies a row. A file is read whole and checked before any row
    # is used: one bad header, date or number rejects the whole file, and the
    # rejection names the column and row without repeating the cell's text.
    class ExtractLayout
      class InvalidLayoutError < StandardError; end

      # Raised when a file does not match its layout. +column+ and +row+ say
      # where; the message never includes a cell value.
      class RejectedFile < StandardError
        attr_reader :column, :row

        def initialize(message, column: nil, row: nil)
          super(message)
          @column = column
          @row = row
        end
      end

      Column = Data.define(:field, :header, :occurrence, :type, :format, :blank)

      LAYOUT_KEYS = %w[name version description banner_lines key columns].freeze
      COLUMN_KEYS = %w[field header occurrence type format blank].freeze
      TYPES = %w[text date decimal].freeze

      attr_reader :name, :version, :description, :banner_lines, :key, :columns

      def self.load(path)
        data = YAML.safe_load(File.binread(path).force_encoding(Encoding::UTF_8), permitted_classes: [], aliases: false)
        new(data)
      rescue SystemCallError, Psych::Exception => e
        raise InvalidLayoutError, "#{File.basename(path)}: #{e.class.name.split('::').last}"
      end

      # The layouts shipped with Rook, by name.
      def self.shipped
        Dir[File.join(__dir__, "layouts", "*.yml")].sort.to_h do |path|
          layout = load(path)
          [ layout.name, layout ]
        end
      end

      def initialize(data)
        raise InvalidLayoutError, "layout must be a mapping" unless data.is_a?(Hash)

        unknown = data.keys - LAYOUT_KEYS
        raise InvalidLayoutError, "unknown layout keys: #{unknown.join(', ')}" unless unknown.empty?

        @name = required_string(data, "name")
        @version = required_string(data, "version")
        @description = data["description"].to_s
        @banner_lines = Array(data["banner_lines"]).map(&:to_s).freeze
        @columns = build_columns(data["columns"])
        @key = data["key"]&.to_s
        if @key && !@columns.key?(@key)
          raise InvalidLayoutError, "#{@name}: key #{@key} is not a declared field"
        end
        freeze
      end

      # Reads +path+ and returns rows as hashes keyed by field name, with
      # dates as Date and decimals as BigDecimal (nil when blank and allowed).
      # Raises RejectedFile when the file does not match.
      def read(path)
        text = read_text(path)
        table = parse(text)
        header_index = header_row_index(table)
        positions = locate_columns(table[header_index])
        last_position = positions.values.max
        rows = []
        seen_keys = {}
        table.drop(header_index + 1).each_with_index do |cells, offset|
          next if cells.all? { |c| c.nil? || c.strip.empty? }

          row_number = offset + 1
          if cells.size <= last_position
            raise RejectedFile.new("row #{row_number}: fewer cells than the header (the line may be cut short)", row: row_number)
          end
          row = convert_row(cells, positions, row_number)
          if @key
            key_value = row[@key]
            raise RejectedFile.new("row #{row_number}: blank #{@key}", column: header_for(@key), row: row_number) if key_value.nil? || key_value.to_s.empty?
            if seen_keys.key?(key_value)
              raise RejectedFile.new("row #{row_number}: duplicate #{header_for(@key)} (first on row #{seen_keys[key_value]})",
                                     column: header_for(@key), row: row_number)
            end
            seen_keys[key_value] = row_number
          end
          rows << row
        end
        rows
      end

      # True when the header line of +path+ carries every declared column.
      def matches_header?(path)
        table = parse(read_text(path))
        locate_columns(table[header_row_index(table)])
        true
      rescue RejectedFile
        false
      end

      def header_for(field) = @columns.fetch(field).header

      private

      def required_string(data, key)
        value = data[key]
        raise InvalidLayoutError, "layout #{key} must be a non-empty string" unless value.is_a?(String) && !value.strip.empty?

        value.strip.freeze
      end

      def build_columns(list)
        raise InvalidLayoutError, "#{@name}: columns must be a non-empty list" unless list.is_a?(Array) && !list.empty?

        list.to_h do |entry|
          raise InvalidLayoutError, "#{@name}: each column must be a mapping" unless entry.is_a?(Hash)

          unknown = entry.keys - COLUMN_KEYS
          raise InvalidLayoutError, "#{@name}: unknown column keys: #{unknown.join(', ')}" unless unknown.empty?

          type = (entry["type"] || "text").to_s
          raise InvalidLayoutError, "#{@name}: unknown column type #{type}" unless TYPES.include?(type)
          if type == "date" && entry["format"].to_s.empty?
            raise InvalidLayoutError, "#{@name}: date column #{entry['header']} needs a format"
          end

          column = Column.new(
            field: entry.fetch("field").to_s.freeze,
            header: entry.fetch("header").to_s.freeze,
            occurrence: Integer(entry["occurrence"] || 1),
            type: type.freeze,
            format: entry["format"]&.to_s&.freeze,
            blank: entry.fetch("blank", true) == true
          )
          [ column.field, column ]
        end.freeze
      rescue KeyError => e
        raise InvalidLayoutError, "#{@name}: column is missing #{e.key}"
      end

      def read_text(path)
        bytes = File.binread(path)
        bytes = bytes.byteslice(3..) if bytes.start_with?("\xEF\xBB\xBF".b)
        text = bytes.force_encoding(Encoding::UTF_8)
        text = bytes.dup.force_encoding(Encoding::Windows_1252).encode(Encoding::UTF_8) unless text.valid_encoding?
        text
      rescue EncodingError
        raise RejectedFile, "the file is not UTF-8 or Windows-1252"
      rescue SystemCallError => e
        raise RejectedFile, "could not read the file (#{e.class.name.split('::').last})"
      end

      def parse(text)
        table = CSV.parse(text)
        raise RejectedFile, "the file is empty" if table.empty?

        table
      rescue CSV::MalformedCSVError => e
        raise RejectedFile, "the file is not valid CSV near line #{e.line_number}"
      end

      # The header is the first line, or the first line after banner lines the
      # layout allows. Any other first line rejects the file.
      def header_row_index(table)
        index = 0
        while index < table.size && banner?(table[index])
          index += 1
        end
        raise RejectedFile, "no header line after the banner" if index >= table.size

        index
      end

      def banner?(cells)
        line = cells.compact.join(",").strip
        @banner_lines.include?(line)
      end

      def locate_columns(header)
        header = header.map { |h| h.to_s.strip }
        @columns.values.to_h do |column|
          matches = header.each_index.select { |i| header[i] == column.header }
          index = matches[column.occurrence - 1]
          unless index
            raise RejectedFile.new("missing column \"#{column.header}\"#{column.occurrence > 1 ? " (occurrence #{column.occurrence})" : ''}",
                                   column: column.header)
          end
          [ column.field, index ]
        end
      end

      def convert_row(cells, positions, row_number)
        positions.to_h do |field, index|
          column = @columns.fetch(field)
          raw = cells[index].to_s.strip
          [ field, convert(raw, column, row_number) ]
        end
      end

      def convert(raw, column, row_number)
        if raw.empty?
          return nil if column.blank

          raise RejectedFile.new("row #{row_number}: \"#{column.header}\" is blank", column: column.header, row: row_number)
        end

        case column.type
        when "text" then raw.freeze
        when "date"
          begin
            Date.strptime(raw, column.format)
          rescue Date::Error
            raise RejectedFile.new("row #{row_number}: \"#{column.header}\" is not a date in the expected format",
                                   column: column.header, row: row_number)
          end
        when "decimal"
          unless raw.match?(/\A-?\d+(\.\d+)?\z/)
            raise RejectedFile.new("row #{row_number}: \"#{column.header}\" is not a number", column: column.header, row: row_number)
          end

          BigDecimal(raw)
        end
      end
    end
  end
end
