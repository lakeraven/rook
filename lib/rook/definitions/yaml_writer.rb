# frozen_string_literal: true

require "json"

module Rook
  module Definitions
    # Writes the restricted YAML style of definitions/: every string
    # double-quoted with JSON-style escapes, integers and null bare, [] for an
    # empty list, two-space indentation, keys in the order given, one trailing
    # newline. No anchors, aliases, tags, block scalars or flow collections
    # other than the empty list.
    module YamlWriter
      KEY = /\A[a-z_][a-z0-9_]*\z/
      # Characters YAML readers treat as breaks or reject raw in a quoted scalar.
      ESCAPED = /[\u007f-\u009f  ﻿]/

      module_function

      def dump(document)
        raise ArgumentError, "a YAML document is a Hash" unless document.is_a?(Hash)

        "#{mapping(document, 0).join("\n")}\n"
      end

      def mapping(hash, indent)
        pad = " " * indent
        hash.flat_map do |key, value|
          key = key.to_s
          raise ArgumentError, "key #{key.inspect} is not a plain snake_case name" unless key.match?(KEY)

          entry(pad, key, value, indent)
        end
      end

      def entry(pad, key, value, indent)
        case value
        when Hash
          value.empty? ? [ "#{pad}#{key}: {}" ] : [ "#{pad}#{key}:", *mapping(value, indent + 2) ]
        when Array
          value.empty? ? [ "#{pad}#{key}: []" ] : [ "#{pad}#{key}:", *sequence(value, indent + 2) ]
        else
          [ "#{pad}#{key}: #{scalar(value)}" ]
        end
      end

      def sequence(array, indent)
        pad = " " * indent
        array.flat_map do |item|
          case item
          when Hash
            next [ "#{pad}- {}" ] if item.empty?

            lines = mapping(item, indent + 2)
            lines[0] = "#{pad}- #{lines[0].lstrip}"
            lines
          when Array then raise ArgumentError, "a list inside a list is not part of the restricted style"
          else [ "#{pad}- #{scalar(item)}" ]
          end
        end
      end

      def scalar(value)
        case value
        when nil then "null"
        when Integer then value.to_s
        when String
          raise ArgumentError, "string is not valid UTF-8" unless value.dup.force_encoding(Encoding::UTF_8).valid_encoding?

          JSON.generate(value).gsub(ESCAPED) { |char| format("\\u%04x", char.ord) }
        else raise ArgumentError, "#{value.class} is not part of the restricted style"
        end
      end
    end
  end
end
