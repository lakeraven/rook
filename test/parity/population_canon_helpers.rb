# frozen_string_literal: true

require "date"
require "digest"
require "json"

# Spec canonicaliser for ParityHarness::ParityPopulation#content_hash (rook#206).
module PopulationCanonHelpers
  module_function

  def canon(value)
    case value
    when Hash
      value.to_h { |key, child| [ key.to_s, canon(child) ] }.sort.to_h
    when Array
      value.map { |element| canon(element) }
    when Date
      value.iso8601
    else
      value
    end
  end

  def content_hash_for_data(data)
    digest = Digest::SHA256.hexdigest(JSON.generate(canon(data)))
    "sha256:#{digest}"
  end

  def content_hash_format?(value)
    value.is_a?(String) && value.match?(/\Asha256:[0-9a-f]{64}\z/)
  end
end
