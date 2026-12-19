# frozen_string_literal: true

require "test_helper"
require "date"
require "json"

# rook#288: the load ledger is what a caller persists between folder runs.
# A JSON-friendly value object; malformed input fails closed.
class Rook::Ingest::LoadLedgerTest < Minitest::Test
  SHA_A = ("0123456789abcdef" * 4).freeze
  SHA_B = ("fedcba9876543210" * 4).freeze

  def ledger_class
    Rook::Ingest::LoadLedger
  end

  def invalid
    Rook::Ingest::InvalidLedgerError
  end

  def entry_hash(**overrides)
    {
      "mapping" => "appointments",
      "file" => "appointments_2027-01-04.csv",
      "size" => 1_234,
      "sha256" => SHA_A,
      "period" => "2027-01-04"
    }.merge(overrides.transform_keys(&:to_s))
  end

  def ledger_hash(*entries)
    { "version" => 1, "entries" => entries }
  end

  def two_entry_hash
    ledger_hash(
      entry_hash,
      entry_hash(mapping: "patients", file: "patients_2027-01-11.csv", size: 0, sha256: SHA_B, period: "2027-01-11")
    )
  end

  def test_invalid_ledger_error_is_a_standard_error
    assert_operator invalid, :<, StandardError
  end

  def test_entry_is_a_data_value_with_the_declared_members
    assert_operator ledger_class::Entry, :<, Data
    assert_equal %i[mapping file size sha256 period], ledger_class::Entry.members
  end

  def test_new_is_empty
    ledger = ledger_class.new

    assert_equal [], ledger.entries
    assert_predicate ledger.entries, :frozen?
    assert_equal({ "version" => 1, "entries" => [] }, ledger.to_h)
  end

  def test_from_h_exposes_typed_entries
    ledger = ledger_class.from_h(two_entry_hash)
    first, second = ledger.entries

    assert_equal 2, ledger.entries.size
    assert_predicate ledger.entries, :frozen?
    assert_instance_of ledger_class::Entry, first
    assert_equal "appointments", first.mapping
    assert_equal "appointments_2027-01-04.csv", first.file
    assert_equal 1_234, first.size
    assert_equal SHA_A, first.sha256
    assert_equal Date.new(2027, 1, 4), first.period
    assert_instance_of Date, first.period
    assert_equal "patients", second.mapping
    assert_equal 0, second.size
    assert_equal Date.new(2027, 1, 11), second.period
  end

  def test_to_h_round_trips_exactly_in_order
    input = two_entry_hash
    assert_equal input, ledger_class.from_h(input).to_h
    assert_equal input, ledger_class.from_h(ledger_class.from_h(input).to_h).to_h
  end

  def test_round_trips_through_json
    json = JSON.generate(ledger_class.from_h(two_entry_hash).to_h)
    assert_equal two_entry_hash, ledger_class.from_h(JSON.parse(json)).to_h
  end

  def test_to_h_uses_string_keys_and_json_types
    entry = ledger_class.from_h(two_entry_hash).to_h["entries"].first

    assert_equal %w[mapping file size sha256 period], entry.keys
    assert_kind_of Integer, entry["size"]
    assert_equal "2027-01-04", entry["period"]
  end

  def test_the_same_file_under_two_mappings_is_allowed
    input = ledger_hash(entry_hash, entry_hash(mapping: "patients"))
    assert_equal input, ledger_class.from_h(input).to_h
  end

  def test_from_h_does_not_alias_the_callers_hash
    input = two_entry_hash
    ledger = ledger_class.from_h(input)
    input["entries"].first["file"] = "appointments_2027-02-01.csv"
    input["entries"] << entry_hash(file: "appointments_2027-03-01.csv")

    assert_equal "appointments_2027-01-04.csv", ledger.entries.first.file
    assert_equal 2, ledger.entries.size
  end

  def test_to_h_returns_a_copy
    ledger = ledger_class.from_h(two_entry_hash)
    ledger.to_h["entries"].clear

    assert_equal 2, ledger.to_h["entries"].size
  end

  def test_malformed_top_level_is_rejected
    [
      nil,
      [],
      "ledger",
      {},
      { "entries" => [] },
      { "version" => 1 },
      { "version" => 2, "entries" => [] },
      { "version" => 0, "entries" => [] },
      { "version" => "1", "entries" => [] },
      { "version" => 1.0, "entries" => [] },
      { "version" => true, "entries" => [] },
      { "version" => 1, "entries" => {} },
      { "version" => 1, "entries" => nil },
      { "version" => 1, "entries" => [], "extra" => 1 },
      { version: 1, entries: [] }
    ].each do |input|
      assert_raises(invalid, "#{input.inspect} should be rejected") { ledger_class.from_h(input) }
    end
  end

  def test_malformed_entries_are_rejected
    malformed = [
      nil,
      "entry",
      [],
      entry_hash.merge("extra" => 1),
      entry_hash.except("mapping"),
      entry_hash.except("file"),
      entry_hash.except("size"),
      entry_hash.except("sha256"),
      entry_hash.except("period"),
      entry_hash.transform_keys(&:to_sym),
      entry_hash(mapping: ""),
      entry_hash(mapping: 1),
      entry_hash(mapping: nil),
      entry_hash(file: ""),
      entry_hash(file: :appointments),
      entry_hash(file: nil),
      entry_hash(size: -1),
      entry_hash(size: "1234"),
      entry_hash(size: 12.5),
      entry_hash(size: true),
      entry_hash(size: nil),
      entry_hash(sha256: SHA_A.upcase),
      entry_hash(sha256: SHA_A[0, 63]),
      entry_hash(sha256: "#{SHA_A}0"),
      entry_hash(sha256: "g#{SHA_A[1..]}"),
      entry_hash(sha256: " #{SHA_A[1..]}"),
      entry_hash(sha256: "#{SHA_A}\n"),
      entry_hash(sha256: nil),
      entry_hash(period: "2027-02-30"),
      entry_hash(period: "2027-1-04"),
      entry_hash(period: "20270104"),
      entry_hash(period: "2027-01-04T00:00:00Z"),
      entry_hash(period: "2027-01-04\n"),
      entry_hash(period: Date.new(2027, 1, 4)),
      entry_hash(period: nil)
    ]
    malformed.each do |entry|
      assert_raises(invalid, "entry #{entry.inspect} should be rejected") do
        ledger_class.from_h(ledger_hash(entry_hash(file: "appointments_2027-01-11.csv"), entry))
      end
    end
  end

  def test_a_mapping_or_file_with_bad_encoding_or_an_unprintable_character_is_rejected
    bad = [
      "appointments\xFF".dup.force_encoding(Encoding::UTF_8),
      "appointments\n", "appoint\tments", "appoint\u0000ments", "appoint\u0085ments",
      "appoint\u200Bments", "appoint\u202Ements", "appoint\e[2Kments",
      "appoint\u2028ments", "appoint\u2029ments"
    ]
    bad.each do |value|
      [ { mapping: value }, { file: "#{value}.csv" } ].each do |override|
        entry = entry_hash(**override)
        assert_raises(invalid, "entry #{entry.inspect} should be rejected") do
          ledger_class.from_h(ledger_hash(entry))
        end
      end
    end
  end

  def test_a_duplicate_mapping_and_file_is_rejected
    input = ledger_hash(entry_hash, entry_hash(size: 99, sha256: SHA_B))
    assert_raises(invalid) { ledger_class.from_h(input) }
  end
end
