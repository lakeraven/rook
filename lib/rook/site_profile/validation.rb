# frozen_string_literal: true

module Rook
  class SiteProfile
    # Validators and readers shared by the clinic map and the beneficiary
    # section. Each failure raises +InvalidProfileError+ naming the field.
    module Validation
      private

      def require_known_keys(entry, allowed, what)
        unknown = entry.keys - allowed
        return if unknown.empty?

        raise InvalidProfileError, "unknown #{what} key #{unknown.first.inspect}"
      end

      # +http://+, +https://+, or +urn:+, then at least one character, with no
      # whitespace and no +\p{C}+ anywhere in the value.
      def absolute_uri?(uri)
        return false unless uri.is_a?(String)

        prefix = CODE_URI_PREFIXES.find { |candidate| uri.start_with?(candidate) }
        return false unless prefix
        return false if uri.delete_prefix(prefix).empty?

        !uri.match?(/[[:space:]]/) && !uri.match?(OTHER_CHAR)
      end

      # +invisible+ rejects +\p{C}+ (control, format, private use, unassigned,
      # surrogate) and the line and paragraph separators. Used for the profile
      # version, entry codes, and beneficiary tokens.
      def freeze_token(value, what, invisible: false)
        unless value.is_a?(String) && !value.empty?
          raise InvalidProfileError, "#{what} must be a non-empty string"
        end
        if value.match?(EDGE_WHITESPACE)
          raise InvalidProfileError, "#{what} must not have leading or trailing whitespace"
        end
        if invisible && value.match?(OTHER_CHAR)
          raise InvalidProfileError, "#{what} must not contain an invisible character"
        end

        value.dup.freeze
      end

      # A lone Hash extension reads as a one-element list; anything but a Hash
      # or Array is nil.
      def extension_list(extensions)
        extensions = [ extensions ] if extensions.is_a?(Hash)
        extensions.is_a?(Array) ? extensions : nil
      end
    end
  end
end
