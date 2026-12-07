# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/fileman_seeder"

class FilemanSeederMeasurementTest < Minitest::Test
  include ParityHarness::RpcDoubles

  SEEDER = ParityHarness::FilemanSeeder
  REJECTED = ParityHarness::FilemanSeeder::SeedRejected
  MEASUREMENT_FILE = "9000010.01"
  READBACK_FIELDS = ".01;.02;.03;.04"

  def twin = (@twin ||= FakeTwin.new)
  def seeder = (@seeder ||= SEEDER.new(twin))

  def stubbed(answers = {}, &) = ParityHarness::RpcDoubles.with_rpc_stubs(twin, answers, &)

  def measurement_adds
    twin.calls.select { |c| c.api == :add && c.kwargs.key?(:units) }
  end

  def measurement_readbacks
    twin.calls.select { |c| c.api == :gets_entry && c.kwargs[:file].to_s == MEASUREMENT_FILE }
  end

  def seed_patient_and_visit
    dfn = seeder.seed_patient(id: "M1", sex: "F", dob: Date.new(1975, 7, 1))
    visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "01")
    [ dfn, visit ]
  end

  # -- happy path --------------------------------------------------------------

  def test_seed_measurement_files_bp_through_measurement_add_as_provider_and_returns_ien
    ien = stubbed do
      dfn, visit = seed_patient_and_visit
      seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78")
    end

    assert_equal FIRST_MEASUREMENT, ien
    adds = measurement_adds
    assert_equal 1, adds.size
    add = adds.first
    assert_equal :provider, add.persona
    assert_equal FIRST_DFN, add.args[0].to_i
    assert_equal FIRST_VISIT, add.args[1].to_i
    assert_equal "BP", add.args[2]
    assert_equal "128/78", add.args[3]
    refute add.kwargs[:units].to_s.strip.empty?
    refute twin.calls_to(:save).any? { |c| c.kwargs[:diagnoses].to_a.any? }
    assert_empty twin.calls_to(:filer)
    assert_equal 1, measurement_readbacks.size
    read = measurement_readbacks.first
    assert_equal :provider, read.persona
    assert_equal MEASUREMENT_FILE, read.kwargs[:file].to_s
    assert_equal "#{FIRST_MEASUREMENT},", read.kwargs[:iens].to_s
    assert_includes read.kwargs[:fields].to_s, ".01"
  end

  def test_seed_measurement_accepts_phq9_and_phq2_integer_scores
    stubbed do
      dfn, visit = seed_patient_and_visit
      seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "PHQ9", value: 4)
      seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "PHQ2", value: 2)
    end

    assert_equal [ "4", "2" ], measurement_adds.map { |c| c.args[3] }
  end

  # -- type validation ---------------------------------------------------------

  def test_an_unknown_measurement_type_raises_seed_rejected_and_sends_nothing
    %w[XYZ bp].each do |bad_type|
      @twin = FakeTwin.new
      @seeder = SEEDER.new(twin)
      error = stubbed do
        assert_raises(REJECTED) { seeder.seed_measurement(visit_ien: 4242, dfn: 5, type: bad_type, value: "1") }
      end
      assert_match(/#{Regexp.escape(bad_type)}/, error.message)
      assert_empty twin.calls, "type #{bad_type.inspect} must be refused before any RPC"
    end
  end

  def test_a_non_string_measurement_type_raises_seed_rejected_and_sends_nothing
    stubbed do
      dfn, visit = seed_patient_and_visit
      [ :BP, nil ].each do |bad_type|
        error = assert_raises(REJECTED) {
          seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: bad_type, value: "128/78")
        }
        assert_match(bad_type.nil? ? /nil/i : /BP|:BP/, error.message)
      end
    end
    assert_empty measurement_adds
  end

  # -- value validation --------------------------------------------------------

  def test_bp_value_must_be_a_slash_separated_pair_of_unsigned_integers
    bad_pairs = [ "128", "128/", "x/78", "128 / 78", 128, "", nil ]
    stubbed do
      dfn, visit = seed_patient_and_visit
      bad_pairs.each do |bad|
        error = assert_raises(REJECTED) {
          seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: bad)
        }
        assert_match(/BP/, error.message)
        assert_includes error.message, bad.inspect
      end
    end
    assert_empty measurement_adds
  end

  def test_phq9_value_must_be_an_integer_from_zero_through_twenty_seven
    stubbed do
      dfn, visit = seed_patient_and_visit
      [ -1, 28, 4.0, 4.5, "4", nil ].each do |bad|
        error = assert_raises(REJECTED) {
          seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "PHQ9", value: bad)
        }
        assert_match(/PHQ9/, error.message)
        assert_includes error.message, bad.inspect
      end
    end
    assert_empty measurement_adds
  end

  def test_phq2_value_must_be_an_integer_from_zero_through_six
    stubbed do
      dfn, visit = seed_patient_and_visit
      [ -1, 7, 2.0, "2", nil ].each do |bad|
        error = assert_raises(REJECTED) {
          seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "PHQ2", value: bad)
        }
        assert_match(/PHQ2/, error.message)
        assert_includes error.message, bad.inspect
      end
    end
    assert_empty measurement_adds
  end

  def test_bp_systolic_must_be_greater_than_diastolic
    %w[78/128 80/80 0/0].each do |bad|
      @twin = FakeTwin.new
      @seeder = SEEDER.new(twin)
      error = stubbed do
        dfn, visit = seed_patient_and_visit
        assert_raises(REJECTED) {
          seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: bad)
        }
      end
      assert_match(/BP/, error.message)
      assert_includes error.message, bad.inspect
      assert_empty measurement_adds, "BP #{bad.inspect} must be refused before any RPC"
    end
  end

  def test_bp_parts_must_not_have_leading_zeros
    stubbed do
      dfn, visit = seed_patient_and_visit
      bad = "0128/078"
      error = assert_raises(REJECTED) {
        seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: bad)
      }
      assert_match(/BP/, error.message)
      assert_includes error.message, bad.inspect
    end
    assert_empty measurement_adds
  end

  # -- measurement_refusal class method ----------------------------------------

  def test_measurement_refusal_nil_when_seed_measurement_would_accept
    assert_nil SEEDER.measurement_refusal("BP", "128/78")
    assert_nil SEEDER.measurement_refusal("PHQ9", 0)
    assert_nil SEEDER.measurement_refusal("PHQ9", 27)
    assert_nil SEEDER.measurement_refusal("PHQ2", 0)
    assert_nil SEEDER.measurement_refusal("PHQ2", 6)
  end

  def test_measurement_refusal_names_reason_when_seed_measurement_would_reject
    [ [ "BP", "128" ], [ "BP", "78/128" ], [ "BP", "0128/078" ] ].each do |type, value|
      reason = SEEDER.measurement_refusal(type, value)
      refute_nil reason, "expected refusal for #{type} #{value.inspect}"
      assert_match(/#{type}/, reason)
      assert_includes reason, value.inspect
    end

    [ 28, 4.0, -1, "4" ].each do |value|
      reason = SEEDER.measurement_refusal("PHQ9", value)
      refute_nil reason, "expected refusal for PHQ9 #{value.inspect}"
      assert_match(/PHQ9/, reason)
      assert_includes reason, value.inspect
    end

    [ 7, 2.0, "2" ].each do |value|
      reason = SEEDER.measurement_refusal("PHQ2", value)
      refute_nil reason, "expected refusal for PHQ2 #{value.inspect}"
      assert_match(/PHQ2/, reason)
      assert_includes reason, value.inspect
    end

    reason = SEEDER.measurement_refusal("XYZ", "1")
    refute_nil reason
    assert_match(/XYZ/, reason)
  end

  def test_measurement_refusal_reason_matches_seed_rejected_message_for_value_rules
    [
      [ "BP", "78/128" ],
      [ "PHQ9", 28 ],
      [ "PHQ2", 7 ]
    ].each do |type, value|
      refusal = SEEDER.measurement_refusal(type, value)
      refute_nil refusal
      stubbed do
        dfn, visit = seed_patient_and_visit
        error = assert_raises(REJECTED) {
          seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: type, value: value)
        }
        assert_equal refusal, error.message
      end
      assert_empty measurement_adds
    end
  end

  # -- visit ownership ---------------------------------------------------------

  def test_seed_measurement_on_a_visit_the_seeder_did_not_open_raises_before_sending
    stubbed do
      assert_raises(REJECTED) { seeder.seed_measurement(visit_ien: 4242, dfn: 5, type: "BP", value: "128/78") }
    end
    assert_empty measurement_adds
  end

  def test_seed_measurement_for_the_wrong_patient_raises_before_sending
    stubbed do
      dfn, visit = seed_patient_and_visit
      assert_raises(REJECTED) { seeder.seed_measurement(visit_ien: visit, dfn: dfn + 1, type: "BP", value: "128/78") }
    end
    assert_empty measurement_adds
  end

  # -- refused add -------------------------------------------------------------

  def test_a_refused_measurement_add_raises_seed_rejected_with_no_read_back
    raw = "-701^The value 'garbage' for field VALUE in file V MEASUREMENT is not valid."
    error = stubbed(measurement_add: ->(*_, **_) { { success: false, ien: nil, raw: raw } }) do
      dfn, visit = seed_patient_and_visit
      assert_raises(REJECTED) { seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78") }
    end
    assert_match(/BP/, error.message)
    assert_match(/#{FIRST_VISIT}/, error.message)
    assert_match(/garbage|701/, error.message)
    assert_empty measurement_readbacks
  end

  def test_no_measurement_add_reply_raises_seed_rejected_with_no_read_back
    stubbed(measurement_add: ->(*_, **_) { }) do
      dfn, visit = seed_patient_and_visit
      assert_raises(REJECTED) { seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78") }
    end
    assert_empty measurement_readbacks
  end

  # -- read-back ---------------------------------------------------------------

  def test_read_back_type_mismatch_raises_seed_rejected
    fileman_ref = nil
    gets = lambda do |**kwargs|
      ParityHarness::RpcDoubles.default_gets_entry(fileman_ref).call(**kwargs).tap do |result|
        next unless kwargs[:file].to_s == MEASUREMENT_FILE && !result[:error]

        result[:fields][".01"] = { internal: "4", external: "PHQ9" }
      end
    end
    stubbed(gets_entry: gets) do |state|
      fileman_ref = state[:fileman]
      dfn, visit = seed_patient_and_visit
      error = assert_raises(REJECTED) {
        seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78")
      }
      assert_match(/BP/, error.message)
      assert_match(/PHQ9|type/i, error.message)
    end
    assert_equal 1, measurement_adds.size
  end

  def test_read_back_value_mismatch_raises_seed_rejected
    fileman_ref = nil
    gets = lambda do |**kwargs|
      ParityHarness::RpcDoubles.default_gets_entry(fileman_ref).call(**kwargs).tap do |result|
        next unless kwargs[:file].to_s == MEASUREMENT_FILE && !result[:error]

        result[:fields][".04"] = { internal: "99/99", external: "99/99" }
      end
    end
    stubbed(gets_entry: gets) do |state|
      fileman_ref = state[:fileman]
      dfn, visit = seed_patient_and_visit
      error = assert_raises(REJECTED) {
        seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78")
      }
      assert_match(/128\/78|value|\.04/i, error.message)
    end
  end

  def test_read_back_visit_mismatch_raises_seed_rejected
    fileman_ref = nil
    gets = lambda do |**kwargs|
      ParityHarness::RpcDoubles.default_gets_entry(fileman_ref).call(**kwargs).tap do |result|
        next unless kwargs[:file].to_s == MEASUREMENT_FILE && !result[:error]

        result[:fields][".03"] = { internal: "999", external: "999" }
      end
    end
    stubbed(gets_entry: gets) do |state|
      fileman_ref = state[:fileman]
      dfn, visit = seed_patient_and_visit
      error = assert_raises(REJECTED) {
        seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78")
      }
      assert_match(/#{FIRST_VISIT}|visit/i, error.message)
      assert_match(/999/, error.message)
    end
  end

  def test_read_back_patient_mismatch_raises_seed_rejected
    fileman_ref = nil
    gets = lambda do |**kwargs|
      ParityHarness::RpcDoubles.default_gets_entry(fileman_ref).call(**kwargs).tap do |result|
        next unless kwargs[:file].to_s == MEASUREMENT_FILE && !result[:error]

        result[:fields][".02"] = { internal: "999", external: "999" }
      end
    end
    stubbed(gets_entry: gets) do |state|
      fileman_ref = state[:fileman]
      dfn, visit = seed_patient_and_visit
      error = assert_raises(REJECTED) {
        seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78")
      }
      assert_match(/#{FIRST_DFN}|patient|dfn/i, error.message)
      assert_match(/999/, error.message)
    end
  end

  def test_read_back_error_raises_seed_rejected
    stubbed(gets_entry: ->(**_) { { fields: {}, error: true, malformed: false } }) do
      dfn, visit = seed_patient_and_visit
      assert_raises(REJECTED) { seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78") }
    end
  end

  def test_read_back_nil_raises_seed_rejected
    stubbed(gets_entry: ->(**_) { }) do
      dfn, visit = seed_patient_and_visit
      assert_raises(REJECTED) { seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78") }
    end
  end

  def test_read_back_missing_fields_raises_seed_rejected
    stubbed(gets_entry: ->(**_) { { fields: { ".01" => { internal: "4", external: "BP" } }, error: false } }) do
      dfn, visit = seed_patient_and_visit
      assert_raises(REJECTED) { seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78") }
    end
  end
end
