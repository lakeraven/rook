# frozen_string_literal: true

require "test_helper"
require "rook/continuity"
require "json"

class Rook::Continuity::RunTest < Minitest::Test
  MEASURE = "Depression Screening 18+"

  def test_from_h_accepts_valid_document
    run = Rook::Continuity::Run.from_h(valid_run_hash)

    assert run.readable?
    assert_nil run.reason
    assert_equal "rpms-before", run.source
    assert_equal({ "start" => "2025-07-01", "end" => "2026-06-30" }, run.period)
    assert_equal [ MEASURE ], run.measure_labels
  end

  def test_exclusion_optional_when_absent
    hash = valid_run_hash
    hash["measures"][MEASURE] = hash["measures"][MEASURE].except("exclusion")
    run = Rook::Continuity::Run.from_h(hash)

    assert run.readable?
  end

  def test_unreadable_factory
    run = Rook::Continuity::Run.unreadable("broken file")

    refute run.readable?
    assert_equal "broken file", run.reason
  end

  def test_load_reads_valid_json_from_path
    Dir.mktmpdir do |dir|
      path = File.join(dir, "run.json")
      File.write(path, JSON.generate(valid_run_hash))
      run = Rook::Continuity::Run.load(path)

      assert run.readable?
      assert_equal "rpms-before", run.source
    end
  end

  def test_load_missing_file_returns_unreadable_without_raising
    run = Rook::Continuity::Run.load("/tmp/rook-continuity-missing-#{Process.pid}.json")
    refute run.readable?
    refute_empty run.reason
  end

  def test_load_invalid_json_returns_unreadable_without_raising
    Dir.mktmpdir do |dir|
      path = File.join(dir, "run.json")
      File.write(path, "{ not json")
      run = Rook::Continuity::Run.load(path)

      refute run.readable?
      refute_empty run.reason
    end
  end

  def test_from_h_never_raises_on_malformed_input
    malformed_samples.each do |label, hash|
      run = Rook::Continuity::Run.from_h(hash)
      refute run.readable?, "expected unreadable for #{label}"
      refute_empty run.reason, "expected reason for #{label}"
    end
  end

  def test_load_each_malformed_document_returns_unreadable
    Dir.mktmpdir do |dir|
      malformed_samples.each do |label, hash|
        path = File.join(dir, "#{label}.json")
        File.write(path, JSON.generate(hash))
        run = Rook::Continuity::Run.load(path)
        refute run.readable?, "expected unreadable for #{label}"
        refute_empty run.reason, "expected reason for #{label}"
      end
    end
  end

  def test_top_level_not_an_object_is_malformed
    assert_unreadable_from_h([])
    assert_unreadable_from_h("rpms-before")
  end

  def test_empty_source_is_malformed
    assert_unreadable_from_h(valid_run_hash.merge("source" => ""))
    assert_unreadable_from_h(valid_run_hash.merge("source" => 1))
  end

  def test_period_requires_string_start_and_end
    assert_unreadable_from_h(valid_run_hash.merge("period" => {}))
    assert_unreadable_from_h(valid_run_hash.merge("period" => { "start" => "2025-07-01" }))
    assert_unreadable_from_h(valid_run_hash.merge("period" => { "start" => 1, "end" => "2026-06-30" }))
  end

  def test_measures_must_be_object
    assert_unreadable_from_h(valid_run_hash.merge("measures" => []))
  end

  def test_measure_value_must_be_object
    hash = valid_run_hash
    hash["measures"] = { MEASURE => [] }
    assert_unreadable_from_h(hash)
  end

  def test_unknown_population_key_is_malformed
    hash = valid_run_hash
    hash["measures"][MEASURE]["ineligible"] = []
    assert_unreadable_from_h(hash)
  end

  def test_population_must_be_array_of_nonempty_strings
    hash = valid_run_hash
    hash["measures"][MEASURE]["denominator"] = "pt-001"
    assert_unreadable_from_h(hash)
    hash["measures"][MEASURE]["denominator"] = [ "" ]
    assert_unreadable_from_h(hash)
    hash["measures"][MEASURE]["denominator"] = [ 1 ]
    assert_unreadable_from_h(hash)
  end

  def test_duplicate_patient_in_one_population_is_malformed
    hash = valid_run_hash
    hash["measures"][MEASURE]["denominator"] = %w[pt-001 pt-001]
    assert_unreadable_from_h(hash)
  end

  def test_patients_must_be_object
    assert_unreadable_from_h(valid_run_hash.merge("patients" => []))
  end

  def test_patient_in_population_must_exist_in_patients
    hash = valid_run_hash
    hash["measures"][MEASURE]["denominator"] = %w[pt-001 pt-missing]
    assert_unreadable_from_h(hash)
  end

  def test_patient_facts_must_be_object
    hash = valid_run_hash
    hash["patients"]["pt-001"] = []
    assert_unreadable_from_h(hash)
  end

  def test_unknown_fact_key_is_malformed
    hash = valid_run_hash
    hash["patients"]["pt-001"]["extra"] = true
    assert_unreadable_from_h(hash)
  end

  def test_fact_value_must_be_boolean_or_null
    hash = valid_run_hash
    hash["patients"]["pt-001"]["visit"] = "yes"
    assert_unreadable_from_h(hash)
  end

  def test_denominator_and_numerator_required_per_measure
    hash = valid_run_hash
    hash["measures"][MEASURE] = { "numerator" => [ "pt-001" ], "exclusion" => [] }
    assert_unreadable_from_h(hash)
    hash["measures"][MEASURE] = { "denominator" => [ "pt-001" ], "exclusion" => [] }
    assert_unreadable_from_h(hash)
  end

  def test_empty_measure_label_is_malformed
    hash = valid_run_hash
    hash["measures"] = {
      "" => { "denominator" => [ "pt-001" ], "numerator" => [], "exclusion" => [] }
    }
    assert_unreadable_from_h(hash)
  end

  def test_symbol_measure_label_is_malformed
    hash = valid_run_hash
    hash["measures"] = {
      depression: { "denominator" => [ "pt-001" ], "numerator" => [], "exclusion" => [] }
    }
    assert_unreadable_from_h(hash)
  end

  def test_empty_patient_key_in_patients_is_malformed
    facts = { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true }
    hash = valid_run_hash
    hash["measures"][MEASURE]["denominator"] = [ "" ]
    hash["measures"][MEASURE]["numerator"] = []
    hash["patients"] = { "" => facts }
    assert_unreadable_from_h(hash)
  end

  def test_symbol_patient_key_in_patients_is_malformed
    facts = { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true }
    hash = valid_run_hash
    hash["measures"][MEASURE]["denominator"] = [ :pt001 ]
    hash["measures"][MEASURE]["numerator"] = []
    hash["patients"] = { pt001: facts }
    assert_unreadable_from_h(hash)
  end

  def test_integer_patient_key_in_patients_is_malformed
    facts = { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true }
    hash = valid_run_hash
    hash["measures"][MEASURE]["denominator"] = [ 1 ]
    hash["measures"][MEASURE]["numerator"] = []
    hash["patients"] = { 1 => facts }
    assert_unreadable_from_h(hash)
  end

  def test_non_string_patient_key_only_in_patients_is_malformed
    facts = { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true }
    hash = valid_run_hash
    hash["patients"] = {
      "pt-001" => facts,
      2 => facts
    }
    assert_unreadable_from_h(hash)
  end

  def test_non_string_measure_label_only_in_measures_is_malformed
    facts = { "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true }
    hash = valid_run_hash
    hash["measures"] = {
      MEASURE => hash["measures"][MEASURE],
      99 => { "denominator" => [ "pt-001" ], "numerator" => [], "exclusion" => [] }
    }
    hash["patients"] = { "pt-001" => facts }
    assert_unreadable_from_h(hash)
  end

  def test_load_nil_returns_unreadable_without_raising
    run = Rook::Continuity::Run.load(nil)
    refute run.readable?
    refute_empty run.reason
  end

  def test_load_integer_returns_unreadable_without_raising
    run = Rook::Continuity::Run.load(123)
    refute run.readable?
    refute_empty run.reason
  end

  def test_load_path_with_embedded_null_returns_unreadable_without_raising
    run = Rook::Continuity::Run.load("a\0b.json")
    refute run.readable?
    refute_empty run.reason
  end

  def test_unreadable_nil_reason_is_non_empty
    run = Rook::Continuity::Run.unreadable(nil)
    refute run.readable?
    refute_empty run.reason
  end

  def test_unreadable_empty_string_reason_is_non_empty
    run = Rook::Continuity::Run.unreadable("")
    refute run.readable?
    refute_empty run.reason
  end

  def test_run_new_is_not_public
    assert_raises(NoMethodError) { Rook::Continuity::Run.new(nil, nil) }
  end

  def test_from_h_invalid_utf8_in_patient_key_returns_unreadable
    invalid_key = [ 0xFF ].pack("C").force_encoding(Encoding::UTF_8)
    facts = {
      "visit" => true, "clinic_mapped" => true, "lab_in_taxonomy" => true, "beneficiary_status" => true
    }
    hash = valid_run_hash
    hash["measures"][MEASURE]["denominator"] = [ invalid_key ]
    hash["measures"][MEASURE]["numerator"] = []
    hash["patients"] = { invalid_key => facts }
    assert_unreadable_from_h(hash)
  end

  def test_load_invalid_utf8_in_patient_key_returns_unreadable
    Dir.mktmpdir do |dir|
      path = File.join(dir, "run.json")
      prefix = '{"source":"rpms-before","period":{"start":"2025-07-01","end":"2026-06-30"},' \
               '"measures":{"Depression Screening 18+":{"denominator":["'
      suffix = '"],"numerator":[],"exclusion":[]}},"patients":{"'
      facts = '{"visit":true,"clinic_mapped":true,"lab_in_taxonomy":true,"beneficiary_status":true}}}'
      invalid_key = [ 0xFF ].pack("C")
      File.binwrite(path, prefix)
      File.open(path, "ab") { |io| io.write(invalid_key) }
      File.open(path, "ab") { |io| io.write(suffix) }
      File.open(path, "ab") { |io| io.write(invalid_key) }
      File.open(path, "ab") { |io| io.write('":') }
      File.open(path, "ab") { |io| io.write(facts) }
      run = Rook::Continuity::Run.load(path)
      refute run.readable?
      refute_empty run.reason
    end
  end

  def test_load_duplicate_json_object_keys_returns_unreadable
    Dir.mktmpdir do |dir|
      path = File.join(dir, "run.json")
      File.write(path, <<~JSON)
        {
          "source": "rpms-before",
          "period": { "start": "2025-07-01", "end": "2026-06-30" },
          "measures": {
            "Depression Screening 18+": {
              "denominator": ["pt-001"],
              "denominator": [],
              "numerator": [],
              "exclusion": []
            }
          },
          "patients": {
            "pt-001": {
              "visit": true,
              "clinic_mapped": true,
              "lab_in_taxonomy": true,
              "beneficiary_status": true
            }
          }
        }
      JSON
      run = Rook::Continuity::Run.load(path)
      refute run.readable?
      refute_empty run.reason
    end
  end

  private

  def valid_run_hash
    {
      "source" => "rpms-before",
      "period" => { "start" => "2025-07-01", "end" => "2026-06-30" },
      "measures" => {
        MEASURE => {
          "denominator" => [ "pt-001" ],
          "numerator" => [ "pt-001" ],
          "exclusion" => []
        }
      },
      "patients" => {
        "pt-001" => {
          "visit" => true,
          "clinic_mapped" => true,
          "lab_in_taxonomy" => true,
          "beneficiary_status" => true
        }
      }
    }
  end

  def malformed_samples
    base = valid_run_hash
    [
      [ "top_level_array", [] ],
      [ "missing_source", base.except("source") ],
      [ "bad_measures_type", base.merge("measures" => "x") ],
      [ "bad_measure_shape", base.merge("measures" => { MEASURE => 1 }) ],
      [ "bad_population_key", begin
        h = base.dup
        h["measures"] = { MEASURE => base["measures"][MEASURE].merge("other" => []) }
        h
      end ],
      [ "bad_denominator_type", begin
        h = base.dup
        h["measures"] = { MEASURE => base["measures"][MEASURE].merge("denominator" => 1) }
        h
      end ],
      [ "duplicate_denominator_member", begin
        h = base.dup
        h["measures"] = { MEASURE => base["measures"][MEASURE].merge("denominator" => %w[pt-001 pt-001]) }
        h
      end ],
      [ "bad_patients_type", base.merge("patients" => 1) ],
      [ "population_patient_missing", begin
        h = base.dup
        h["measures"] = { MEASURE => base["measures"][MEASURE].merge("denominator" => %w[pt-001 pt-999]) }
        h["patients"] = { "pt-001" => base["patients"]["pt-001"] }
        h
      end ],
      [ "bad_patient_facts", begin
        h = base.dup
        h["patients"] = { "pt-001" => [] }
        h
      end ],
      [ "bad_fact_key", begin
        h = base.dup
        h["patients"] = { "pt-001" => { "visit" => true, "unknown" => true } }
        h
      end ],
      [ "missing_numerator", begin
        h = base.dup
        h["measures"] = { MEASURE => { "denominator" => [ "pt-001" ], "exclusion" => [] } }
        h
      end ]
    ]
  end

  def assert_unreadable_from_h(hash)
    run = Rook::Continuity::Run.from_h(hash)
    refute run.readable?
    refute_empty run.reason
  end
end
