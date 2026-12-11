# frozen_string_literal: true

require "test_helper"
require "stringio"
require "logger"
require "rook/ingest/bulk_export"
require_relative "../support/fake_bulk_fhir_server"

class Rook::Ingest::BulkExportTest < Minitest::Test
  TEST_TOKEN = "test-token-SYNTHETIC-123"
  SOURCE = Rook::SourceDescriptor.new(id: "test-bulk", platform: :epic, channel: :primary_fhir)

  def test_successful_group_export_loads_every_output_file
    fake = server(patient_count: 3)
    result = run_export(fake)

    assert result.loaded?
    assert result.error.nil?
    patients = result.resources.select { |r| r["resourceType"] == "Patient" }
    assert_equal 3, patients.size
    assert_equal 3, result.patient_count
    assert_equal fake.instance_variable_get(:@transaction_time), result.transaction_time
    assert_equal "loaded 3 patients", result.report
    assert_equal "urn:lakeraven:source:test-bulk", patients.first.dig("meta", "source")
    assert_equal :loaded, result.provenance[:status]
    assert_equal SOURCE.id, result.provenance[:source_id]
    assert_equal fake.group_id, result.provenance[:group_id]
    assert_nil result.provenance[:since]
    assert_equal result.transaction_time, result.provenance[:transaction_time]
  end

  def test_incremental_refresh_sends_since_on_kickoff
    instant = "2026-01-01T00:00:00Z"
    fake = server(transaction_time: instant)
    first = run_export(fake)
    assert first.loaded?

    second = run_export(fake, since: first.transaction_time)
    assert second.loaded?

    kickoffs = fake.requests.select { |r| r[:url].include?("$export") }
    assert_equal 2, kickoffs.size
    second_kickoff = kickoffs.last
    assert_includes second_kickoff[:url], "_since=2026-01-01T00%3A00%3A00Z"
    assert_equal instant, second.provenance[:since]
  end

  def test_kickoff_without_since_omits_since_parameter
    fake = server
    run_export(fake)

    kickoff = fake.requests.find { |r| r[:url].include?("$export") }
    refute_includes kickoff[:url], "_since="
  end

  def test_kickoff_sends_required_headers
    fake = server
    run_export(fake)

    kickoff = fake.requests.find { |r| r[:url].include?("$export") }
    assert_equal "application/fhir+json", kickoff[:headers]["accept"]
    assert_equal "respond-async", kickoff[:headers]["prefer"]
    assert_equal "Bearer #{TEST_TOKEN}", kickoff[:headers]["authorization"]
  end

  def test_sleeper_receives_retry_after_values
    fake = server(poll_delays: [ 3, 10 ])
    waits = []
    run_export(fake, sleeper: ->(sec) { waits << sec })

    assert_equal [ 3, 10 ], waits
  end

  def test_missing_retry_after_defaults_to_five
    fake = server(poll_delays: [ :missing ])
    waits = []
    run_export(fake, sleeper: ->(sec) { waits << sec })

    assert_equal [ 5 ], waits
  end

  def test_unparseable_retry_after_defaults_to_five
    fake = server(poll_delays: [ :unparseable ])
    waits = []
    run_export(fake, sleeper: ->(sec) { waits << sec })

    assert_equal [ 5 ], waits
  end

  def test_retry_after_below_one_waits_one_second
    fake = server(poll_delays: [ 0 ])
    waits = []
    run_export(fake, sleeper: ->(sec) { waits << sec })

    assert_equal [ 1 ], waits
  end

  def test_max_wait_timeout_fails_closed
    fake = server(poll_delays: [ 50, 50, 50 ])
    result = run_export(fake, max_wait: 75, sleeper: ->(_sec) { })

    assert_failure(result)
    assert_includes result.error, "timed out"
  end

  def test_status_poll_operation_outcome_fails_closed
    fake = server
    fake.configure_status_operation_outcome(code: "exception")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "exception"
    refute_includes result.error, FakeBulkFhirServer::SYNTHETIC_DIAGNOSTIC
  end

  def test_kickoff_operation_outcome_fails_closed
    fake = server
    fake.configure_kickoff_operation_outcome(code: "processing")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "processing"
    refute_includes result.error, FakeBulkFhirServer::SYNTHETIC_DIAGNOSTIC
  end

  def test_status_404_contains_expired
    fake = server
    fake.configure_status_expired(http_status: 404)
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "expired"
  end

  def test_status_410_contains_expired
    fake = server
    fake.configure_status_expired(http_status: 410)
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "expired"
  end

  def test_missing_output_file_fails_closed
    fake = server
    fake.configure_missing_output_file(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error.downcase, "missing"
  end

  def test_truncated_download_fails_closed
    fake = server
    fake.configure_truncated_output(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error.downcase, "early"
  end

  def test_wrong_line_count_fails_closed
    fake = server
    fake.configure_wrong_manifest_count(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "count"
  end

  def test_wrong_resource_type_in_ndjson_fails_closed
    fake = server
    fake.configure_wrong_resource_type_line(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "resourceType"
    refute_includes result.error, FakeBulkFhirServer::WRONG_TYPE_LINE_OBSERVATION_ID
  end

  def test_malformed_ndjson_line_fails_closed
    fake = server
    fake.configure_malformed_ndjson_line(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error.downcase, "malformed"
  end

  def test_manifest_error_entries_fail_closed
    fake = server
    fake.configure_manifest_errors([ { "type" => "Patient", "url" => "https://fhir.example.test/x" } ])
    result = run_export(fake)

    assert_failure(result)
  end

  def test_missing_transaction_time_fails_closed
    fake = server
    fake.configure_missing_transaction_time
    result = run_export(fake)

    assert_failure(result)
  end

  def test_foreign_status_url_fails_without_authorization_to_foreign_host
    foreign = "https://other.fhir.example.test/status?sig=#{FakeBulkFhirServer::SYNTHETIC_SIG_PARAM}"
    fake = server
    fake.configure_foreign_status_url(foreign)
    result = run_export(fake)

    assert_failure(result)
    assert_empty fake.requests_with_authorization_to("other.fhir.example.test")
  end

  def test_foreign_output_url_fails_without_authorization_to_foreign_host
    foreign = "https://files.other.example.test/out/Patient.ndjson?sig=#{FakeBulkFhirServer::SYNTHETIC_SIG_PARAM}"
    fake = server
    fake.configure_foreign_output_url(resource_type: "Patient", url: foreign)
    result = run_export(fake)

    assert_failure(result)
    assert_empty fake.requests_with_authorization_to("files.other.example.test")
  end

  def test_transport_error_uses_class_name_not_message
    fake = server
    fake.configure_transport_raise(
      StandardError.new(FakeBulkFhirServer::SYNTHETIC_NET_DETAIL), on: :kickoff)
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "StandardError"
    refute_includes result.error, FakeBulkFhirServer::SYNTHETIC_NET_DETAIL
  end

  def test_token_and_sensitive_markers_never_appear_in_failure_surfaces
    fake = server
    fake.configure_status_operation_outcome(code: "exception")
    log_io = StringIO.new
    logger = Logger.new(log_io)
    result = run_export(fake, logger: logger)

    assert_failure(result)
    assert_no_sensitive_leaks(result, log_io.string, token: TEST_TOKEN)
  end

  def test_success_surfaces_never_contain_token_or_output_urls
    fake = server(patient_count: 2)
    log_io = StringIO.new
    logger = Logger.new(log_io)
    result = run_export(fake, logger: logger)

    assert result.loaded?
    assert_no_sensitive_leaks(result, log_io.string, token: TEST_TOKEN)
  end

  def test_download_sends_accept_ndjson
    fake = server
    run_export(fake)

    download = fake.requests.find { |r| r[:url].include?("bulk-output") }
    assert_equal "application/fhir+ndjson", download[:headers]["accept"]
  end

  def test_requires_access_token_false_omits_authorization_on_download
    fake = server(requires_access_token: false)
    run_export(fake)

    download = fake.requests.find { |r| r[:url].include?("bulk-output") }
    refute download[:headers].key?("authorization")
  end

  def test_requires_access_token_true_sends_authorization_on_download
    fake = server(requires_access_token: true)
    run_export(fake)

    download = fake.requests.find { |r| r[:url].include?("bulk-output") }
    assert_equal "Bearer #{TEST_TOKEN}", download[:headers]["authorization"]
  end

  def test_constructor_rejects_non_primary_fhir_source
    bad = Rook::SourceDescriptor.new(id: "x", platform: :epic, channel: :supplemental)
    error = assert_raises(ArgumentError) { build_export(source: bad) }
    assert_includes error.message, "primary_fhir"
  end

  def test_constructor_rejects_non_source_descriptor
    error = assert_raises(ArgumentError) { build_export(source: "not-a-source") }
    assert_includes error.message, "SourceDescriptor"
  end

  def test_constructor_rejects_non_http_base_url
    error = assert_raises(ArgumentError) { build_export(base_url: "ftp://fhir.example.test/r4") }
    assert_includes error.message, "base_url"
  end

  def test_constructor_rejects_empty_group_id
    error = assert_raises(ArgumentError) { build_export(group_id: "") }
    assert_includes error.message, "group_id"
  end

  def test_constructor_rejects_non_callable_token_provider
    error = assert_raises(ArgumentError) { build_export(token_provider: "not-callable") }
    assert_includes error.message, "token_provider"
  end

  def test_run_rejects_invalid_since_instant
    fake = server
    export = build_export(transport: fake.transport)
    error = assert_raises(ArgumentError) { export.run(since: "yesterday") }
    assert_includes error.message, "since"
  end

  def test_run_accepts_valid_since_with_offset
    fake = server
    result = run_export(fake, since: "2026-01-01T00:00:00+00:00")
    assert result.loaded?
  end

  def test_run_does_not_raise_on_export_failure
    fake = server
    fake.configure_kickoff_operation_outcome
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "processing"
  end

  def test_token_provider_nil_fails_closed_without_request
    fake = server
    result = run_export(fake, token_provider: -> { nil })

    assert_failure(result)
    assert_empty fake.requests
  end

  def test_token_provider_empty_string_fails_closed_without_request
    fake = server
    result = run_export(fake, token_provider: -> { "" })

    assert_failure(result)
    assert_empty fake.requests
  end

  def test_token_provider_raises_fails_closed_without_request
    fake = server
    token_err_label = "SYNTHETIC-TOKEN-ERR"
    result = run_export(fake, token_provider: lambda {
      raise RuntimeError, "#{token_err_label} #{TEST_TOKEN}"
    })

    assert_failure(result)
    assert_includes result.error, "RuntimeError"
    refute_includes result.error, token_err_label
    refute_includes result.error, TEST_TOKEN
    assert_empty fake.requests
  end

  def test_kickoff_sync_response_fails_closed
    fake = server
    fake.configure_kickoff_sync
    result = run_export(fake)

    assert_failure(result)
  end

  def test_kickoff_202_without_content_location_fails_closed
    fake = server
    fake.configure_kickoff_without_content_location
    result = run_export(fake)

    assert_failure(result)
  end

  def test_missing_output_file_after_patient_download_fails_without_partial_load
    fake = server(patient_count: 2, observation_per_patient: 1)
    fake.configure_missing_output_file(resource_type: "Observation")
    result = run_export(fake)

    assert_failure(result)
  end

  def test_transport_error_on_download_uses_class_name_not_message
    fake = server
    fake.configure_transport_raise(
      StandardError.new(FakeBulkFhirServer::SYNTHETIC_NET_DETAIL), on: :download)
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "StandardError"
    refute_includes result.error, FakeBulkFhirServer::SYNTHETIC_NET_DETAIL
  end

  def test_multi_type_export_counts_patients_only_in_report
    fake = server(patient_count: 2, observation_per_patient: 1)
    result = run_export(fake)

    assert result.loaded?
    assert_equal 2, result.patient_count
    assert_equal "loaded 2 patients", result.report
    types = result.resources.map { |r| r["resourceType"] }.sort
    assert_equal %w[Observation Observation Patient Patient], types
  end

  private

  def server(**kwargs)
    FakeBulkFhirServer.new(**kwargs)
  end

  def build_export(fake: nil, **overrides)
    defaults = {
      base_url: FakeBulkFhirServer::DEFAULT_BASE_URL,
      group_id: FakeBulkFhirServer::DEFAULT_GROUP_ID,
      source: SOURCE,
      token_provider: -> { TEST_TOKEN },
      transport: (fake || server).transport,
      sleeper: ->(_seconds) { },
      logger: nil,
      max_wait: 3600
    }
    Rook::Ingest::BulkExport.new(**defaults.merge(overrides))
  end

  def run_export(fake, **export_kwargs)
    build_export(
      fake: fake,
      **export_kwargs.slice(:sleeper, :logger, :max_wait, :token_provider)
    ).run(since: export_kwargs[:since])
  end

  def assert_failure(result)
    refute result.loaded?
    assert_nil result.resources
    assert_nil result.patient_count
    assert_nil result.transaction_time
    refute_nil result.error
    assert result.report.start_with?("could not read")
    refute_includes result.report, "0 patients"
    assert_equal :could_not_read, result.provenance[:status]
    assert_equal SOURCE.id, result.provenance[:source_id]
    refute_includes result.provenance.inspect, TEST_TOKEN
  end

  def assert_no_sensitive_leaks(result, log_text, token:)
    blob = [
      result.error,
      result.report,
      result.provenance.inspect,
      log_text
    ].compact.join("\n")
    refute_includes blob, token
    refute_includes blob, FakeBulkFhirServer::SYNTHETIC_PATIENT_MARKER
    refute_includes blob, FakeBulkFhirServer::SYNTHETIC_SIG_PARAM
    refute_includes blob, FakeBulkFhirServer::SYNTHETIC_DIAGNOSTIC
    refute_includes blob, "bulk-output"
    refute_includes blob, "$bulk-status"
  end
end
