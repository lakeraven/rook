# frozen_string_literal: true

require "test_helper"
require "stringio"
require "logger"
require "rook/ingest/bulk_export"
require_relative "../support/fake_bulk_fhir_server"

class Rook::Ingest::BulkExportTest < Minitest::Test
  TEST_TOKEN = "test-token-SYNTHETIC-123"
  FIXED_EXPORT_CLOCK = -> { Time.iso8601("2026-06-15T12:00:00Z") }
  SOURCE = Rook::SourceDescriptor.new(id: "test-bulk", platform: :epic, channel: :primary_fhir)

  class RaisingUriSourceDescriptor < Rook::SourceDescriptor
    def uri
      raise RuntimeError, "SYNTHETIC-LOAD-DETAIL-#{TEST_TOKEN}"
    end
  end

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
    waits = []
    result = run_export(fake, max_wait: 75, sleeper: ->(sec) { waits << sec })

    assert_failure(result)
    assert_includes result.error, "timed out"
    assert_equal [ 50 ], waits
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
    assert_includes result.error, "error"
  end

  def test_missing_transaction_time_fails_closed
    fake = server
    fake.configure_missing_transaction_time
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "transactionTime"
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

  def test_token_provider_whitespace_only_fails_closed_without_request
    fake = server
    result = run_export(fake, token_provider: -> { "   " })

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

  def test_kickoff_operation_outcome_does_not_echo_test_token_as_issue_code
    fake = server
    fake.configure_kickoff_operation_outcome(code: TEST_TOKEN)
    result = run_export(fake)

    assert_failure(result)
    refute_includes result.error, TEST_TOKEN
  end

  def test_status_poll_operation_outcome_does_not_echo_test_token_as_issue_code
    fake = server
    fake.configure_status_operation_outcome(code: TEST_TOKEN)
    result = run_export(fake)

    assert_failure(result)
    refute_includes result.error, TEST_TOKEN
  end

  def test_kickoff_operation_outcome_names_unknown_for_non_valueset_issue_code
    fake = server
    fake.configure_kickoff_operation_outcome(code: FakeBulkFhirServer::SYNTHETIC_PATIENT_MARKER)
    result = run_export(fake)

    assert_failure(result)
    refute_includes result.error, FakeBulkFhirServer::SYNTHETIC_PATIENT_MARKER
    assert_includes result.error, "unknown"
  end

  def test_status_poll_operation_outcome_names_unknown_for_non_valueset_issue_code
    fake = server
    fake.configure_status_operation_outcome(code: FakeBulkFhirServer::SYNTHETIC_PATIENT_MARKER)
    result = run_export(fake)

    assert_failure(result)
    refute_includes result.error, FakeBulkFhirServer::SYNTHETIC_PATIENT_MARKER
    assert_includes result.error, "unknown"
  end

  def test_many_operation_outcome_issues_compress_processing_codes_in_error
    fake = server
    fake.configure_kickoff_operation_outcome(codes: Array.new(500) { "processing" })
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "processing"
    assert_operator result.error.length, :<, 500
  end

  def test_hostile_manifest_output_type_fails_without_echoing_type
    fake = server
    fake.configure_hostile_manifest_output_type
    result = run_export(fake)

    assert_failure(result)
    refute_includes result.error, FakeBulkFhirServer::HOSTILE_MANIFEST_TYPE
  end

  def test_unverifiable_completeness_without_count_and_content_length
    fake = server
    fake.configure_unverifiable_completeness(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "complete"
  end

  def test_loads_when_manifest_has_count_but_download_omits_content_length
    fake = server
    fake.configure_omit_content_length_only(resource_type: "Patient")
    result = run_export(fake)

    assert result.loaded?
  end

  def test_loads_when_download_has_content_length_but_manifest_omits_count
    fake = server
    fake.configure_omit_manifest_count_only(resource_type: "Patient")
    result = run_export(fake)

    assert result.loaded?
  end

  def test_empty_full_export_fails_with_no_patients
    fake = server
    fake.configure_empty_manifest_output
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "no patients"
  end

  def test_observation_only_full_export_fails_with_no_patients
    fake = server
    fake.configure_observation_only_export(observation_count: 2)
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "no patients"
  end

  def test_empty_incremental_export_loads_zero_patients
    fake = server
    fake.configure_empty_manifest_output
    result = run_export(fake, since: "2026-01-01T00:00:00Z")

    assert result.loaded?
    assert_equal 0, result.patient_count
  end

  def test_manifest_deleted_entries_fail_closed
    fake = server
    fake.configure_manifest_deleted([ { "type" => "Patient", "url" => "https://fhir.example.test/x" } ])
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "deleted"
  end

  def test_empty_manifest_deleted_array_loads
    fake = server
    fake.configure_manifest_deleted([])
    result = run_export(fake)

    assert result.loaded?
  end

  def test_constructor_rejects_non_https_base_url_outside_loopback
    error = assert_raises(ArgumentError) { build_export(base_url: "http://fhir.example.test/r4") }
    assert_includes error.message, "https"
  end

  def test_constructor_accepts_http_localhost_base_url
    fake = server(base_url: "http://localhost:8080/r4")
    result = run_export(fake)
    assert result.loaded?
  end

  def test_constructor_accepts_http_loopback_ip_base_url
    fake = server(base_url: "http://127.0.0.1:8080/r4")
    result = run_export(fake)
    assert result.loaded?
  end

  def test_http_output_url_on_foreign_host_without_token_fails_without_request
    foreign = "http://files.other.example.test/out/Patient.ndjson"
    fake = server(requires_access_token: false)
    fake.configure_foreign_output_url(resource_type: "Patient", url: foreign)
    result = run_export(fake)

    assert_failure(result)
    assert_empty fake.requests_to_url(foreign)
  end

  def test_status_url_scheme_downgrade_fails_without_authorization_to_status_url
    status_url = "http://fhir.example.test/$bulk-status/job-scheme"
    fake = server
    fake.configure_foreign_status_url(status_url)
    result = run_export(fake)

    assert_failure(result)
    assert_empty fake.requests_with_authorization_to_url(status_url)
  end

  def test_status_url_port_mismatch_fails_without_authorization_to_status_url
    status_url = "https://fhir.example.test:8443/$bulk-status/job-port"
    fake = server
    fake.configure_foreign_status_url(status_url)
    result = run_export(fake)

    assert_failure(result)
    assert_empty fake.requests_with_authorization_to_url(status_url)
  end

  def test_status_url_case_and_default_port_is_same_origin
    fake = server(base_url: "https://FHIR.example.test:443/r4")
    result = run_export(fake)

    assert result.loaded?
  end

  def test_relative_content_location_fails_closed
    fake = server
    fake.configure_relative_content_location("$bulk-status/job-1")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "content-location"
    assert_equal 1, fake.requests.size
    assert fake.requests.first[:url].include?("$export")
  end

  def test_constructor_rejects_group_id_dot
    error = assert_raises(ArgumentError) { build_export(group_id: ".") }
    assert_includes error.message, "group_id"
  end

  def test_constructor_rejects_group_id_dot_dot
    error = assert_raises(ArgumentError) { build_export(group_id: "..") }
    assert_includes error.message, "group_id"
  end

  def test_group_id_with_slash_is_encoded_in_kickoff_url
    fake = server(group_id: "a/b")
    run_export(fake)

    kickoff = fake.requests.find { |r| r[:url].include?("$export") }
    assert_includes kickoff[:url], "Group/a%2Fb/$export"
  end

  def test_constructor_rejects_nil_max_wait
    error = assert_raises(ArgumentError) { build_export(max_wait: nil) }
    assert_includes error.message, "max_wait"
  end

  def test_constructor_rejects_negative_max_wait
    error = assert_raises(ArgumentError) { build_export(max_wait: -1) }
    assert_includes error.message, "max_wait"
  end

  def test_constructor_rejects_infinite_max_wait
    error = assert_raises(ArgumentError) { build_export(max_wait: Float::INFINITY) }
    assert_includes error.message, "max_wait"
  end

  def test_run_returns_result_when_logger_info_raises
    fake = server
    fake.configure_kickoff_operation_outcome
    result = run_export(fake, logger: RaisingLogger.new)

    assert_instance_of Rook::Ingest::BulkExport::Result, result
    refute result.loaded?
  end

  def test_success_logger_records_downloaded_output_line
    log_io = StringIO.new
    logger = Logger.new(log_io)
    fake = server(patient_count: 1)
    result = run_export(fake, logger: logger)

    assert result.loaded?
    assert(log_io.string.lines.any? { |line| line.include?("bulk export: downloaded output 1 (Patient)") })
  end

  def test_status_poll_200_operation_outcome_fails_naming_code
    fake = server
    fake.configure_status_operation_outcome(code: "exception", http_status: 200)
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "exception"
  end

  def test_provenance_values_are_frozen
    fake = server
    result = run_export(fake, since: "2026-01-01T00:00:00Z")

    assert result.provenance.frozen?
    result.provenance.each_value do |value|
      assert value.frozen? if value.is_a?(String)
    end
  end

  def test_sequential_runs_clear_since_on_second_kickoff
    fake = server
    export = build_export(fake: fake)
    first = export.run(since: "2026-01-01T00:00:00Z")
    assert first.loaded?

    second = export.run(since: nil)
    assert second.loaded?
    assert_nil second.provenance[:since]

    kickoffs = fake.requests.select { |r| r[:url].include?("$export") }
    refute_includes kickoffs.last[:url], "_since="
  end

  HTTPS_BASE_FORBIDDEN_OUTPUT_URLS = [
    "http://127.0.0.1:9100/x.ndjson",
    "https://127.0.0.1/x.ndjson",
    "https://169.254.169.254/x.ndjson",
    "https://10.0.0.5/x.ndjson",
    "https://[::1]/x.ndjson",
    "https://2130706433/x",
    "https://127.1/x",
    "https://0x7f.0.0.1/x",
    "https://0177.0.0.1/x",
    "https://foo.localhost/x",
    "https://localhost./x",
    "https://LOCALHOST/x",
    "https://100.64.0.1/x",
    "https://[::ffff:127.0.0.1]/x",
    "https://[fe80::1]/x",
    "https://[fd00::1]/x"
  ].freeze

  LONG_TRANSACTION_TIME = "2026-06-15T12:00:00.1234567890Z"

  def test_https_base_rejects_loopback_and_private_output_urls_without_request
    HTTPS_BASE_FORBIDDEN_OUTPUT_URLS.each do |output_url|
      fake = server(requires_access_token: false)
      fake.configure_single_patient_export
      fake.configure_foreign_output_url(resource_type: "Patient", url: output_url)
      result = run_export(fake)

      assert_failure(result, "expected failure for output URL #{output_url.inspect}")
      assert_empty fake.requests_to_url(output_url),
        "expected no request to #{output_url.inspect}"
    end
  end

  def test_https_foreign_public_output_url_loads_without_authorization_when_token_not_required
    output_url = "https://files.example.test/x.ndjson"
    fake = server(requires_access_token: false, patient_count: 1)
    fake.configure_foreign_output_url(resource_type: "Patient", url: output_url)
    result = run_export(fake)

    assert result.loaded?, result.error
    refute_empty fake.requests_to_url(output_url)
    download = fake.requests_to_url(output_url).first
    refute download[:headers].key?("authorization")
  end

  def test_loopback_http_base_loads_same_origin_http_output_when_token_not_required
    fake = server(base_url: "http://127.0.0.1:8080/r4", requires_access_token: false,
      patient_count: 1)
    output_url = "http://127.0.0.1:8080/r4/bulk-output/Patient.ndjson"
    fake.configure_foreign_output_url(resource_type: "Patient", url: output_url)
    result = run_export(fake)

    assert result.loaded?, result.error
    refute_empty fake.requests_to_url(output_url)
  end

  def test_malformed_ndjson_marker_never_leaks_to_failure_surfaces
    fake = server(patient_count: 1)
    fake.configure_malformed_ndjson_line(resource_type: "Patient")
    log_io = StringIO.new
    logger = Logger.new(log_io)
    result = run_export(fake, logger: logger)

    assert_failure(result)
    assert_includes result.error.downcase, "malformed"
    blob = [ result.error, result.report, result.provenance.inspect, log_io.string ].join("\n")
    refute_includes blob, FakeBulkFhirServer::SYNTHETIC_BAD_LINE_MARKER
    refute_includes blob, "oops"
  end

  def test_transaction_time_with_excess_fractional_digits_fails_without_leaking_value
    fake = server
    fake.configure_transaction_time(LONG_TRANSACTION_TIME)
    log_io = StringIO.new
    result = run_export(fake, logger: Logger.new(log_io))

    assert_failure(result)
    assert_includes result.error, "transactionTime"
    blob = [ result.error, result.report, result.provenance.inspect, log_io.string ].join("\n")
    refute_includes blob, LONG_TRANSACTION_TIME
    refute_includes blob, "1234567890"
  end

  def test_incremental_export_rejects_manifest_transaction_time_before_since
    since = "2026-06-15T12:00:00Z"
    fake = server
    fake.configure_transaction_time("2026-01-01T00:00:00Z")
    result = run_export(fake, since: since)

    assert_failure(result)
    assert_includes result.error, "transactionTime"
  end

  def test_ndjson_resource_without_id_fails_with_malformed_reason
    fake = server(patient_count: 1)
    fake.configure_resource_without_id(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error.downcase, "malformed"
  end

  def test_non_normalized_https_base_url_matches_lowercase_manifest_urls
    fake = server(patient_count: 2)
    export = build_export(
      fake: fake,
      base_url: "https://FHIR.Example.Test:443/r4"
    )
    result = export.run

    assert result.loaded?, result.error
  end

  def test_manifest_requires_access_token_string_false_fails_closed
    fake = server
    fake.configure_manifest_requires_access_token("false")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "requiresAccessToken"
  end

  def test_manifest_transaction_time_not_a_time_fails_closed
    fake = server
    fake.configure_transaction_time("not-a-time")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "transactionTime"
  end

  def test_manifest_error_scalar_fails_closed
    fake = server
    fake.configure_manifest_error_scalar("oops")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "error"
  end

  def test_manifest_missing_error_key_fails_closed
    fake = server
    fake.configure_manifest_omit_error
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "error"
  end

  def test_manifest_operation_outcome_output_type_fails_closed
    fake = server
    fake.configure_manifest_operation_outcome_output
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "OperationOutcome"
  end

  def test_manifest_output_count_negative_fails_closed
    fake = server
    fake.configure_invalid_output_count(resource_type: "Patient", count: -1)
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "count"
  end

  def test_manifest_output_count_string_fails_closed
    fake = server
    fake.configure_invalid_output_count(resource_type: "Patient", count: "3")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "count"
  end

  def test_download_invalid_content_length_header_fails_closed
    fake = server
    fake.configure_invalid_content_length(resource_type: "Patient", content_length: "abc")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "content-length"
  end

  def test_download_body_longer_than_content_length_fails_closed
    fake = server
    fake.configure_content_length_shorter_than_body(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "content-length"
  end

  def test_download_invalid_utf8_body_fails_closed
    fake = server(patient_count: 1)
    fake.configure_invalid_utf8_output(resource_type: "Patient")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error.downcase, "malformed"
  end

  def test_constructor_rejects_base_url_with_userinfo
    error = assert_raises(ArgumentError) {
      build_export(base_url: "https://u:p@fhir.example.test/r4")
    }
    assert_includes error.message, "base_url"
  end

  def test_constructor_rejects_base_url_with_query
    error = assert_raises(ArgumentError) {
      build_export(base_url: "https://fhir.example.test/r4?a=1")
    }
    assert_includes error.message, "base_url"
  end

  def test_constructor_rejects_base_url_with_fragment
    error = assert_raises(ArgumentError) {
      build_export(base_url: "https://fhir.example.test/r4#frag")
    }
    assert_includes error.message, "base_url"
  end

  def test_token_with_line_break_fails_without_request
    fake = server
    result = run_export(fake, token_provider: -> { "tok\nen" })

    assert_failure(result)
    assert_empty fake.requests
  end

  def test_ipv6_base_url_loads_when_status_and_outputs_share_origin
    fake = server(base_url: "https://[2001:db8::1]/r4", patient_count: 1)
    result = run_export(fake)

    assert result.loaded?, result.error
  end

  def test_ipv6_base_url_rejects_foreign_status_without_authorization
    foreign_status = "https://[2001:db8::2]/$bulk-status/job-other"
    fake = server(base_url: "https://[2001:db8::1]/r4")
    fake.configure_foreign_status_url(foreign_status)
    result = run_export(fake)

    assert_failure(result)
    assert_empty fake.requests_with_authorization_to("2001:db8::2")
    assert_empty fake.requests_with_authorization_to_url(foreign_status)
  end

  def test_kickoff_and_status_polls_carry_bearer_authorization
    fake = server(poll_delays: [ 1 ])
    run_export(fake)

    fake.kickoff_requests.each do |request|
      assert request[:bearer_authorization], "kick-off should send Bearer authorization"
    end
    fake.status_poll_requests.each do |request|
      assert request[:bearer_authorization], "status poll should send Bearer authorization"
    end
  end

  def test_download_bearer_authorization_matches_requires_access_token_flag
    fake_true = server(requires_access_token: true, patient_count: 1)
    run_export(fake_true)
    download_true = fake_true.requests.find { |r| r[:url].include?("bulk-output") }
    assert download_true[:bearer_authorization]

    fake_false = server(requires_access_token: false, patient_count: 1)
    run_export(fake_false)
    download_false = fake_false.requests.find { |r| r[:url].include?("bulk-output") }
    refute download_false[:bearer_authorization]
  end

  def test_manifest_transaction_time_too_far_ahead_of_clock_fails_without_leaking_value
    ahead = "2026-06-15T12:10:00Z"
    fake = server
    fake.configure_transaction_time(ahead)
    log_io = StringIO.new
    result = run_export(fake, logger: Logger.new(log_io))

    assert_failure(result)
    assert_includes result.error, "transactionTime"
    blob = [ result.error, result.report, result.provenance.inspect, log_io.string ].join("\n")
    refute_includes blob, ahead
  end

  def test_manifest_transaction_time_within_clock_skew_loads
    fake = server(transaction_time: "2026-06-15T12:04:00.000Z", patient_count: 1)
    result = run_export(fake)

    assert result.loaded?, result.error
  end

  SPECIAL_USE_OUTPUT_HOSTS = %w[
    metadata.example.internal
    printer.local
    router.home.arpa
    x.localhost
  ].freeze

  def test_https_public_base_rejects_special_use_output_hosts_without_request
    SPECIAL_USE_OUTPUT_HOSTS.each do |host|
      output_url = "https://#{host}/bulk-out/Patient.ndjson"
      fake = server(requires_access_token: false, patient_count: 1)
      fake.configure_foreign_output_url(resource_type: "Patient", url: output_url)
      result = run_export(fake)

      assert_failure(result, "expected failure for host #{host.inspect}")
      assert_empty fake.requests_to_url(output_url)
    end
  end

  HTTPS_RESERVED_LITERAL_OUTPUT_URLS = [
    "https://[64:ff9b::7f00:1]/x.ndjson",
    "https://[::7f00:1]/x.ndjson",
    "https://[2002:7f00:1::]/x.ndjson",
    "https://[fec0::1]/x.ndjson",
    "https://[ff02::1]/x.ndjson",
    "https://0.0.0.1/x.ndjson",
    "https://0.0.0.0/x.ndjson",
    "https://[::]/x.ndjson",
    "https://192.0.0.1/x.ndjson",
    "https://198.18.0.1/x.ndjson",
    "https://224.0.0.1/x.ndjson",
    "https://255.255.255.255/x.ndjson"
  ].freeze

  def test_https_public_base_rejects_reserved_literal_output_addresses_without_request
    HTTPS_RESERVED_LITERAL_OUTPUT_URLS.each do |output_url|
      fake = server(requires_access_token: false, patient_count: 1)
      fake.configure_single_patient_export
      fake.configure_foreign_output_url(resource_type: "Patient", url: output_url)
      result = run_export(fake)

      assert_failure(result, "expected failure for #{output_url.inspect}")
      assert_empty fake.requests_to_url(output_url)
    end
  end

  def test_same_origin_private_ipv4_base_loads_same_origin_outputs
    fake = server(base_url: "https://10.0.0.5/fhir", requires_access_token: true, patient_count: 1)
    output_url = "https://10.0.0.5/fhir/bulk-output/Patient.ndjson"
    fake.configure_foreign_output_url(resource_type: "Patient", url: output_url)
    result = run_export(fake)

    assert result.loaded?, result.error
    refute_empty fake.requests_to_url(output_url)
  end

  def test_same_origin_private_ipv6_base_loads_same_origin_outputs
    fake = server(base_url: "https://[fd00::5]/fhir", requires_access_token: true, patient_count: 1)
    output_url = "https://[fd00::5]/fhir/bulk-output/Patient.ndjson"
    fake.configure_foreign_output_url(resource_type: "Patient", url: output_url)
    result = run_export(fake)

    assert result.loaded?, result.error
    refute_empty fake.requests_to_url(output_url)
  end

  def test_kickoff_generic_error_body_never_leaks_to_failure_surfaces
    fake = server
    fake.configure_kickoff_generic_error
    log_io = StringIO.new
    result = run_export(fake, logger: Logger.new(log_io))

    assert_failure(result)
    assert_generic_error_leak_guards(result, log_io.string)
  end

  def test_status_poll_generic_error_body_never_leaks_to_failure_surfaces
    fake = server
    fake.configure_status_generic_error
    log_io = StringIO.new
    result = run_export(fake, logger: Logger.new(log_io))

    assert_failure(result)
    assert_generic_error_leak_guards(result, log_io.string)
  end

  def test_download_generic_error_body_never_leaks_to_failure_surfaces
    fake = server(patient_count: 1)
    fake.configure_download_generic_error
    log_io = StringIO.new
    result = run_export(fake, logger: Logger.new(log_io))

    assert_failure(result)
    assert_generic_error_leak_guards(result, log_io.string)
  end

  def test_wait_failure_reports_exception_class_only
    fake = server(poll_delays: [ 1 ])
    sleeper_err = "SYNTHETIC-SLEEP-ERR"
    result = run_export(fake, sleeper: lambda { |_sec|
      raise RuntimeError, sleeper_err
    })

    assert_failure(result)
    assert_includes result.error, "RuntimeError"
    refute_includes result.error, sleeper_err
  end

  def test_load_failure_reports_exception_class_only
    fake = server(patient_count: 1)
    source = RaisingUriSourceDescriptor.new(id: "raise-on-uri", platform: :epic, channel: :primary_fhir)
    result = build_export(fake: fake, source: source).run

    refute result.loaded?
    assert_includes result.error, "RuntimeError"
    refute_includes result.error, "SYNTHETIC-LOAD-DETAIL"
    refute_includes result.error, TEST_TOKEN
    assert_equal :could_not_read, result.provenance[:status]
    assert_equal "raise-on-uri", result.provenance[:source_id]
  end

  def test_status_poll_transport_error_uses_class_name_not_message
    fake = server
    fake.configure_transport_raise(
      StandardError.new(FakeBulkFhirServer::SYNTHETIC_NET_DETAIL), on: :poll)
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "StandardError"
    refute_includes result.error, FakeBulkFhirServer::SYNTHETIC_NET_DETAIL
  end

  def test_since_and_transaction_time_compare_absolute_instant_across_offsets
    since = "2026-06-15T14:00:00+02:00"
    fake = server(transaction_time: "2026-06-15T12:30:00Z", patient_count: 1)
    clock = -> { Time.iso8601("2026-06-15T13:00:00Z") }
    result = build_export(fake: fake, clock: clock).run(since: since)

    assert result.loaded?, result.error
  end

  def test_kickoff_url_carries_ndjson_output_format_parameter
    fake = server
    run_export(fake)

    kickoff = fake.kickoff_requests.first
    assert_includes kickoff[:url], "_outputFormat=application%2Ffhir%2Bndjson"
  end

  def test_kickoff_200_with_content_location_fails_closed
    fake = server
    fake.configure_kickoff_200_with_content_location
    result = run_export(fake)

    assert_failure(result)
  end

  def test_run_rejects_invalid_calendar_since_instant
    fake = server
    export = build_export(fake: fake)
    error = assert_raises(ArgumentError) { export.run(since: "2026-02-31T00:00:00Z") }
    assert_includes error.message, "since"
  end

  def test_manifest_output_scalar_fails_closed
    fake = server
    fake.configure_manifest_output_scalar({ "type" => "Patient", "url" => "https://fhir.example.test/x" })
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "output"
  end

  def test_manifest_deleted_scalar_fails_closed
    fake = server
    fake.configure_manifest_deleted_scalar({ "type" => "Patient", "url" => "https://fhir.example.test/x" })
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "deleted"
  end

  def test_failure_provenance_carries_since_that_was_sent
    since = "2026-06-01T08:00:00Z"
    fake = server
    fake.configure_kickoff_operation_outcome(code: "processing")
    result = run_export(fake, since: since)

    assert_failure(result)
    assert_equal since, result.provenance[:since]
  end

  %i[
    malformed_ndjson_line
    wrong_manifest_count
    duplicate_patient_across_files
    missing_output_404
    truncated_output
  ].each do |stage|
    define_method("test_failure_leak_guards_for_#{stage}") do
      fake = server(patient_count: 2, observation_per_patient: stage == :duplicate_patient_across_files ? 0 : 1)
      configure_failure_stage(fake, stage)
      log_io = StringIO.new
      logger = Logger.new(log_io)
      result = run_export(fake, logger: logger)

      assert_failure(result)
      assert_failure_leak_guards(result, log_io.string)
    end
  end

  # --- rook#64 second slice: _type on the kick-off -------------------------

  EXPECTED_DEFAULT_TYPES = %w[
    Patient Encounter Condition Observation Procedure Immunization
    MedicationRequest Location Organization Practitioner
  ].freeze

  INVALID_TYPES_CASES = {
    nil: nil,
    not_an_array: "Patient",
    empty: [],
    non_string: [ "Patient", :Observation ],
    unknown_resource_type: %w[Patient NotAType],
    lowercase_resource_type: %w[patient],
    duplicate: %w[Patient Observation Patient],
    operation_outcome: %w[Patient OperationOutcome],
    without_patient: %w[Observation Condition]
  }.freeze

  def test_default_types_constant_is_frozen_list_in_order
    types = Rook::Ingest::BulkExport::DEFAULT_TYPES

    assert_equal EXPECTED_DEFAULT_TYPES, types
    assert types.frozen?
    types.each { |type| assert type.frozen?, "#{type} should be frozen" }
  end

  def test_kickoff_sends_default_types_as_one_type_parameter
    fake = server
    result = run_export(fake)

    assert result.loaded?, result.error
    params = kickoff_query_params(fake.kickoff_requests.first)
    type_values = params.select { |key, _| key == "_type" }.map(&:last)
    assert_equal [ EXPECTED_DEFAULT_TYPES.join(",") ], type_values
    assert_equal [ "application/fhir+ndjson" ],
      params.select { |key, _| key == "_outputFormat" }.map(&:last)
    refute(params.any? { |key, _| key == "_since" })
  end

  def test_kickoff_sends_custom_types_in_given_order
    fake = server
    result = run_export(fake, types: %w[Patient Observation])

    assert result.loaded?, result.error
    params = kickoff_query_params(fake.kickoff_requests.first)
    assert_equal [ "Patient,Observation" ], params.select { |key, _| key == "_type" }.map(&:last)
  end

  def test_incremental_kickoff_sends_type_since_and_output_format
    since = "2026-01-01T00:00:00Z"
    fake = server
    result = run_export(fake, since: since)

    assert result.loaded?, result.error
    params = kickoff_query_params(fake.kickoff_requests.first)
    assert_equal [ EXPECTED_DEFAULT_TYPES.join(",") ], params.select { |key, _| key == "_type" }.map(&:last)
    assert_equal [ since ], params.select { |key, _| key == "_since" }.map(&:last)
    assert_equal [ "application/fhir+ndjson" ],
      params.select { |key, _| key == "_outputFormat" }.map(&:last)
  end

  def test_constructor_accepts_custom_valid_types
    export = build_export(types: %w[Patient Observation])

    assert_instance_of Rook::Ingest::BulkExport, export
  end

  INVALID_TYPES_CASES.each do |name, value|
    define_method("test_constructor_rejects_types_#{name}") do
      # A valid list must be accepted, so the rejection below is about the
      # value and not about an unknown keyword.
      build_export(types: %w[Patient Observation])

      error = assert_raises(ArgumentError) { build_export(types: value) }
      assert_includes error.message, "types"
      refute_includes error.message, "unknown keyword"
    end
  end

  def test_manifest_output_type_not_requested_fails_before_any_download
    fake = server(observation_per_patient: 1)
    log = MessageLogger.new
    result = run_export(fake, types: %w[Patient], logger: log)

    assert_failure(result)
    assert_includes result.error, "output 2 (Observation) was not requested"
    assert_empty fake.download_requests
    assert_equal %w[Patient], result.provenance[:types]
  end

  def test_manifest_output_type_outside_default_types_fails_before_any_download
    fake = server
    fake.configure_additional_output_type("Medication")
    result = run_export(fake)

    assert_failure(result)
    assert_includes result.error, "output 2 (Medication) was not requested"
    assert_empty fake.download_requests
  end

  def test_invalid_manifest_type_keeps_type_is_invalid_message_with_types
    fake = server
    fake.configure_hostile_manifest_output_type
    result = run_export(fake, types: %w[Patient Observation])

    assert_failure(result)
    assert_includes result.error, "output 1 type is invalid"
    refute_includes result.error, "was not requested"
  end

  def test_operation_outcome_output_keeps_error_file_message_with_types
    fake = server
    fake.configure_manifest_operation_outcome_output
    result = run_export(fake, types: %w[Patient Observation])

    assert_failure(result)
    assert_includes result.error, "output 1 (OperationOutcome) is an error file"
    refute_includes result.error, "was not requested"
    assert_empty fake.download_requests
  end

  def test_provenance_types_on_success_is_the_requested_list
    fake = server
    result = run_export(fake)

    assert result.loaded?, result.error
    assert_equal EXPECTED_DEFAULT_TYPES, result.provenance[:types]
    assert result.provenance[:types].frozen?
  end

  def test_provenance_types_on_failure_is_the_requested_list
    fake = server
    fake.configure_kickoff_operation_outcome
    result = run_export(fake, types: %w[Patient Condition])

    assert_failure(result)
    assert_equal %w[Patient Condition], result.provenance[:types]
    assert result.provenance[:types].frozen?
  end

  # --- rook#64 second slice: busy server (429 / 503) ------------------------

  [ 429, 503 ].each do |code|
    define_method("test_kickoff_#{code}_is_sent_again_after_retry_after") do
      fake = server(patient_count: 3)
      fake.configure_kickoff_busy([ [ code, "2" ] ])
      waits = []
      result = run_export(fake, sleeper: ->(sec) { waits << sec })

      assert result.loaded?, result.error
      assert_equal 3, result.patient_count
      assert_equal [ 2 ], waits
      kickoffs = fake.kickoff_requests
      assert_equal 2, kickoffs.size
      assert_equal kickoffs.first[:url], kickoffs.last[:url]
      assert_equal kickoffs.first[:headers], kickoffs.last[:headers]
      kickoffs.each do |request|
        assert_equal "Bearer #{TEST_TOKEN}", request[:headers]["authorization"]
      end
    end

    define_method("test_status_poll_#{code}_is_polled_again_after_retry_after") do
      fake = server(patient_count: 3)
      fake.configure_status_busy([ [ code, "2" ] ])
      waits = []
      result = run_export(fake, sleeper: ->(sec) { waits << sec })

      assert result.loaded?, result.error
      assert_equal 3, result.patient_count
      assert_equal [ 2 ], waits
      polls = fake.status_poll_requests
      assert_equal 2, polls.size
      assert_equal polls.first[:url], polls.last[:url]
      assert_equal polls.first[:headers], polls.last[:headers]
      polls.each do |request|
        assert_equal "Bearer #{TEST_TOKEN}", request[:headers]["authorization"]
      end
    end

    define_method("test_download_#{code}_is_not_retried") do
      fake = server(patient_count: 3)
      fake.configure_download_busy(resource_type: "Patient", status: code, retry_after: "1")
      waits = []
      result = run_export(fake, sleeper: ->(sec) { waits << sec })

      assert_failure(result)
      assert_equal 1, fake.requests_to_url(fake.output_url_for("Patient")).size
      assert_empty waits
    end
  end

  def test_kickoff_busy_operation_outcome_body_is_ignored
    fake = server
    fake.configure_kickoff_busy([ [ 503, "1" ] ], operation_outcome_body: true)
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 1 ], waits
  end

  def test_status_busy_operation_outcome_body_is_ignored
    fake = server
    fake.configure_status_busy([ [ 429, "1" ] ], operation_outcome_body: true)
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 1 ], waits
  end

  def test_kickoff_busy_without_retry_after_waits_default
    fake = server
    fake.configure_kickoff_busy([ [ 429, nil ] ])
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 5 ], waits
  end

  def test_kickoff_busy_twice_then_accepted_makes_three_kickoffs
    fake = server
    fake.configure_kickoff_busy([ [ 429, "1" ], [ 503, "2" ] ])
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 1, 2 ], waits
    assert_equal 3, fake.kickoff_requests.size
  end

  def test_status_always_503_fails_timed_out_within_max_wait
    fake = server
    fake.configure_status_busy([ [ 503, "2" ] ], repeat: true)
    waits = []
    result = run_export(fake, max_wait: 5, sleeper: ->(sec) { waits << sec })

    assert_equal [ 2, 2 ], waits
    assert_failure(result)
    assert_includes result.error, "timed out"
    assert_equal 3, fake.status_poll_requests.size
    assert_empty fake.download_requests
  end

  def test_kickoff_busy_wait_counts_against_the_same_max_wait
    fake = server(poll_delays: [ 3 ])
    fake.configure_kickoff_busy([ [ 429, "3" ] ])
    waits = []
    result = run_export(fake, max_wait: 5, sleeper: ->(sec) { waits << sec })

    assert_equal [ 3 ], waits
    assert_failure(result)
    assert_includes result.error, "timed out"
    assert_equal 2, fake.kickoff_requests.size
  end

  def test_busy_and_in_progress_waits_share_budget_up_to_max_wait
    fake = server(poll_delays: [ 2 ])
    fake.configure_status_busy([ [ 503, "2" ] ])
    waits = []
    result = run_export(fake, max_wait: 4, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 2, 2 ], waits
  end

  def test_busy_wait_log_lines_name_status_and_wait_without_urls_or_token
    fake = server
    fake.configure_kickoff_busy([ [ 503, "3" ] ])
    fake.configure_status_busy([ [ 429, "2" ] ])
    log = MessageLogger.new
    result = run_export(fake, logger: log)

    assert result.loaded?, result.error
    assert(log.messages.any? { |m| m.include?("429") && m.match?(/\b2\s*s/) },
      "expected a busy log line naming 429 and the 2s wait, got #{log.messages.inspect}")
    assert(log.messages.any? { |m| m.include?("503") && m.match?(/\b3\s*s/) },
      "expected a busy log line naming 503 and the 3s wait, got #{log.messages.inspect}")
    assert_no_busy_leaks(result, log, fake)
  end

  def test_busy_timeout_failure_surfaces_carry_no_urls_or_token
    fake = server
    fake.configure_status_busy([ [ 429, "2" ] ], repeat: true)
    log = MessageLogger.new
    result = run_export(fake, max_wait: 3, logger: log)

    assert_failure(result)
    assert_includes result.error, "timed out"
    assert(log.messages.any? { |m| m.include?("429") })
    assert_no_busy_leaks(result, log, fake)
  end

  # --- rook#64 second slice: Retry-After as an HTTP-date --------------------

  HTTP_DATE_PLUS_10 = "Mon, 15 Jun 2026 12:00:10 GMT"
  HTTP_DATE_PLUS_15 = "Mon, 15 Jun 2026 12:00:15 GMT"
  HTTP_DATE_PLUS_60 = "Mon, 15 Jun 2026 12:01:00 GMT"
  HTTP_DATE_AT_CLOCK = "Mon, 15 Jun 2026 12:00:00 GMT"
  HTTP_DATE_BEFORE_CLOCK = "Mon, 15 Jun 2026 11:59:00 GMT"

  class SyntheticClockError < StandardError; end

  def test_202_http_date_retry_after_waits_seconds_until_date
    fake = server(poll_delays: [ HTTP_DATE_PLUS_10 ])
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 10 ], waits
  end

  def test_http_date_retry_after_rounds_fractional_seconds_up
    fake = server(poll_delays: [ HTTP_DATE_PLUS_10 ])
    waits = []
    clock = -> { Time.iso8601("2026-06-15T12:00:00.5Z") }
    result = run_export(fake, clock: clock, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 10 ], waits
  end

  def test_status_429_http_date_retry_after_waits_seconds_until_date
    fake = server
    fake.configure_status_busy([ [ 429, HTTP_DATE_PLUS_10 ] ])
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 10 ], waits
  end

  def test_kickoff_503_http_date_retry_after_waits_seconds_until_date
    fake = server
    fake.configure_kickoff_busy([ [ 503, HTTP_DATE_PLUS_15 ] ])
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ 15 ], waits
  end

  def test_http_date_at_clock_waits_minimum
    fake = server(poll_delays: [ HTTP_DATE_AT_CLOCK ])
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ Rook::Ingest::BulkExport::MIN_RETRY_AFTER ], waits
  end

  def test_http_date_before_clock_waits_minimum
    fake = server
    fake.configure_status_busy([ [ 503, HTTP_DATE_BEFORE_CLOCK ] ])
    waits = []
    result = run_export(fake, sleeper: ->(sec) { waits << sec })

    assert result.loaded?, result.error
    assert_equal [ Rook::Ingest::BulkExport::MIN_RETRY_AFTER ], waits
  end

  def test_http_date_beyond_max_wait_fails_timed_out_before_sleeping
    fake = server(poll_delays: [ HTTP_DATE_PLUS_60 ])
    waits = []
    result = run_export(fake, max_wait: 30, sleeper: ->(sec) { waits << sec })

    assert_empty waits
    assert_failure(result)
    assert_includes result.error, "timed out"
  end

  def test_http_date_beyond_remaining_budget_fails_timed_out
    fake = server(poll_delays: [ 20, HTTP_DATE_PLUS_15 ])
    waits = []
    result = run_export(fake, max_wait: 30, sleeper: ->(sec) { waits << sec })

    assert_equal [ 20 ], waits
    assert_failure(result)
    assert_includes result.error, "timed out"
  end

  [ "soon", "2026-06-15T12:00:10Z", "+5", "1.5" ].each_with_index do |raw, index|
    define_method("test_retry_after_not_seconds_or_http_date_waits_default_#{index + 1}") do
      fake = server
      fake.configure_status_busy([ [ 429, raw ] ])
      waits = []
      result = run_export(fake, sleeper: ->(sec) { waits << sec })

      assert result.loaded?, result.error
      assert_equal [ Rook::Ingest::BulkExport::DEFAULT_RETRY_AFTER ], waits
    end
  end

  def test_clock_failure_during_http_date_fails_closed_by_class_only
    marker = "SYNTHETIC-CLOCK-DETAIL"
    fake = server(poll_delays: [ HTTP_DATE_PLUS_10 ])
    waits = []
    clock = -> { raise SyntheticClockError, marker }
    log = MessageLogger.new
    result = run_export(fake, clock: clock, logger: log, sleeper: ->(sec) { waits << sec })

    assert_empty waits
    assert_failure(result)
    assert_includes result.error, "clock failed"
    assert_includes result.error, "SyntheticClockError"
    blob = [ result.error, result.report, result.provenance.inspect, *log.messages ].join("\n")
    refute_includes blob, marker
    assert_equal 1, fake.status_poll_requests.size
    assert_empty fake.download_requests
  end

  def test_clock_failure_during_busy_http_date_fails_closed_by_class_only
    marker = "SYNTHETIC-CLOCK-DETAIL"
    fake = server
    fake.configure_status_busy([ [ 429, HTTP_DATE_PLUS_10 ] ])
    waits = []
    clock = -> { raise SyntheticClockError, marker }
    result = run_export(fake, clock: clock, sleeper: ->(sec) { waits << sec })

    assert_empty waits
    assert_failure(result)
    assert_includes result.error, "clock failed"
    assert_includes result.error, "SyntheticClockError"
    refute_includes result.error, marker
    assert_equal 1, fake.status_poll_requests.size
  end

  private

  class RaisingLogger
    def info(_message)
      raise "logger exploded"
    end
  end

  # Records log messages without Logger formatting, so numbers in the
  # timestamp or pid cannot satisfy a log assertion.
  class MessageLogger
    attr_reader :messages

    def initialize
      @messages = []
    end

    def info(message)
      @messages << message.to_s
    end
  end

  def kickoff_query_params(request)
    refute_nil request, "expected a kick-off request"
    URI.decode_www_form(URI.parse(request[:url]).query.to_s)
  end

  def assert_no_busy_leaks(result, log, fake)
    blob = [ result.error, result.report, result.provenance.inspect, *log.messages ].compact.join("\n")
    refute_includes blob, TEST_TOKEN
    refute_includes blob, fake.base_url
    refute_includes blob, "$bulk-status"
    refute_includes blob, "$export"
    refute_includes blob, "https://"
  end

  def server(**kwargs)
    FakeBulkFhirServer.new(**kwargs)
  end

  def build_export(fake: nil, **overrides)
    defaults = {
      base_url: fake ? fake.base_url : FakeBulkFhirServer::DEFAULT_BASE_URL,
      group_id: fake ? fake.group_id : FakeBulkFhirServer::DEFAULT_GROUP_ID,
      source: SOURCE,
      token_provider: -> { TEST_TOKEN },
      transport: (fake || server).transport,
      sleeper: ->(_seconds) { },
      logger: nil,
      max_wait: 3600,
      clock: FIXED_EXPORT_CLOCK
    }
    kwargs = defaults.merge(overrides)
    Rook::Ingest::BulkExport.new(**kwargs)
  end

  def run_export(fake, **export_kwargs)
    build_export(
      fake: fake,
      **export_kwargs.slice(:sleeper, :logger, :max_wait, :token_provider, :base_url, :types, :clock)
    ).run(since: export_kwargs[:since])
  end

  def assert_failure(result, message = nil)
    refute result.loaded?, message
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
    refute_includes blob, FakeBulkFhirServer::SYNTHETIC_404_BODY
    refute_includes blob, "bulk-output"
    refute_includes blob, "$bulk-status"
    refute_includes blob, '"resourceType"'
  end

  def assert_failure_leak_guards(result, log_text)
    assert(log_text.lines.any? { |line| line.include?("bulk export:") })
    assert_includes log_text, "could not read"
    assert_no_sensitive_leaks(result, log_text, token: TEST_TOKEN)
  end

  def assert_generic_error_leak_guards(result, log_text)
    marker = FakeBulkFhirServer::SYNTHETIC_ERROR_BODY
    blob = [ result.error, result.report, result.provenance.inspect, log_text ].join("\n")
    refute_includes blob, marker
    refute_includes blob, TEST_TOKEN
  end

  def configure_failure_stage(fake, stage)
    case stage
    when :malformed_ndjson_line
      fake.configure_malformed_ndjson_line(resource_type: "Patient")
    when :wrong_manifest_count
      fake.configure_wrong_manifest_count(resource_type: "Patient")
    when :duplicate_patient_across_files
      fake.configure_duplicate_patient_across_files
    when :missing_output_404
      fake.configure_missing_output_file(resource_type: "Patient")
      fake.configure_missing_output_404_body(FakeBulkFhirServer::SYNTHETIC_404_BODY)
    when :truncated_output
      fake.configure_truncated_output(resource_type: "Patient")
    else
      flunk "unknown failure stage #{stage.inspect}"
    end
  end
end
