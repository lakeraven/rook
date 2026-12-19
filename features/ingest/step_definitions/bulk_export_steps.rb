# frozen_string_literal: true

require "stringio"
require "uri"
require "logger"
require "rook/ingest/bulk_export"
require File.expand_path("../../../test/support/fake_bulk_fhir_server", __dir__)

module BulkExportWorld
  TEST_TOKEN = "test-token-SYNTHETIC-123"
  TRANSACTION_TIME = "2026-06-15T12:00:00.000Z"
  FIXED_EXPORT_CLOCK = -> { Time.iso8601("2026-06-15T12:00:00Z") }

  def bulk_assert(condition, message)
    raise "bulk export assertion failed: #{message}" unless condition
  end

  def bulk_source
    @bulk_source ||= Rook::SourceDescriptor.new(id: "test-bulk", platform: :epic, channel: :primary_fhir)
  end

  def reset_bulk_scenario!
    @bulk_result = nil
    @bulk_log_io = StringIO.new
    @bulk_logger = Logger.new(@bulk_log_io)
    @export_fail_mode = nil
    @bulk_since = nil
    @bulk_waits = []
    @bulk_max_wait = 3600
    @fake = FakeBulkFhirServer.new(
      patient_count: @patient_count || 3,
      transaction_time: TRANSACTION_TIME
    )
  end

  def configure_bulk_failure!
    case @export_fail_mode
    when :status_operation_outcome
      @fake.configure_status_operation_outcome(code: "exception")
    end
  end

  def run_bulk_export!
    configure_bulk_failure!
    export = Rook::Ingest::BulkExport.new(
      base_url: @fake.base_url,
      group_id: @fake.group_id,
      source: bulk_source,
      token_provider: @token_provider,
      transport: @fake.transport,
      sleeper: ->(seconds) { @bulk_waits << seconds },
      logger: @bulk_logger,
      max_wait: @bulk_max_wait,
      clock: BulkExportWorld::FIXED_EXPORT_CLOCK
    )
    @bulk_result = export.run(since: @bulk_since)
  end
end

World(BulkExportWorld)

Before do
  @patient_count = 3
  @token_provider = nil
  @previous_export_result = nil
  reset_bulk_scenario!
end

Given("a fake FHIR server with a synthetic group of {int} patients") do |count|
  @patient_count = count
  reset_bulk_scenario!
end

Given("a token provider that returns a test token") do
  @token_provider = -> { BulkExportWorld::TEST_TOKEN }
end

Given("a previous export with transactionTime {string}") do |instant|
  @fake = FakeBulkFhirServer.new(
    patient_count: @patient_count || 3,
    transaction_time: instant
  )
  bulk_assert @token_provider, "token provider must be set before a previous export"
  @bulk_log_io = StringIO.new
  @bulk_logger = Logger.new(@bulk_log_io)
  run_bulk_export!
  bulk_assert @bulk_result&.loaded?, "previous export must succeed"
  @previous_export_result = @bulk_result
end

Given("the status poll returns an OperationOutcome error") do
  @export_fail_mode = :status_operation_outcome
end

Given("the status poll answers {int} with Retry-After {int} once") do |status, seconds|
  @fake.configure_status_busy([ [ status, seconds.to_s ] ])
end

Given("the status poll answers {int} with Retry-After {int} every time") do |status, seconds|
  @fake.configure_status_busy([ [ status, seconds.to_s ] ], repeat: true)
end

Given("the export may wait at most {int} seconds") do |seconds|
  @bulk_max_wait = seconds
end

When("Rook runs a group-level $export") do
  @bulk_since = nil unless @previous_export_result
  run_bulk_export!
end

When("Rook runs the export again") do
  bulk_assert @previous_export_result, "expected a previous export result"
  @bulk_since = @previous_export_result.transaction_time
  run_bulk_export!
end

When("Rook runs a group-level $export that fails") do
  @export_fail_mode = :status_operation_outcome
  @bulk_since = nil
  run_bulk_export!
end

Then("Rook holds the {int} patients' resources from source channel {string}") do |count, channel|
  bulk_assert @bulk_result&.loaded?, "expected a successful load, got #{@bulk_result&.report.inspect}"
  resources = @bulk_result.resources
  bulk_assert resources, "expected resources on success"
  patients = resources.select { |r| r["resourceType"] == "Patient" }
  bulk_assert patients.size == count, "expected #{count} Patient resources, got #{patients.size}"
  export_source_id = @bulk_result.provenance[:source_id]
  bulk_assert export_source_id,
    "expected export provenance to carry source_id, got #{@bulk_result.provenance.inspect}"
  bulk_assert bulk_source.id == export_source_id,
    "expected export source descriptor id #{export_source_id.inspect}, export used #{bulk_source.id.inspect}"
  bulk_assert bulk_source.channel.to_s == channel,
    "expected export source #{export_source_id.inspect} channel #{channel.inspect}, " \
    "descriptor is #{bulk_source.channel.inspect}"
  patients.each do |patient|
    source_id = Rook::Ingest.source_id(patient)
    bulk_assert source_id == export_source_id,
      "expected meta.source to resolve to export source #{export_source_id.inspect}, got #{source_id.inspect}"
  end
end

Then("the load records the export's transactionTime") do
  bulk_assert @bulk_result.transaction_time == BulkExportWorld::TRANSACTION_TIME,
    "expected transactionTime #{BulkExportWorld::TRANSACTION_TIME.inspect}, got #{@bulk_result.transaction_time.inspect}"
  bulk_assert @bulk_result.provenance[:transaction_time] == BulkExportWorld::TRANSACTION_TIME,
    "expected provenance transaction_time #{BulkExportWorld::TRANSACTION_TIME.inspect}"
end

Then("the kick-off request carries _since {string}") do |instant|
  kickoffs = @fake.requests.select { |r| r[:url].include?("$export") }
  kickoff = kickoffs.last
  bulk_assert kickoff, "expected a kick-off request"
  encoded = URI.encode_www_form_component(instant)
  bulk_assert kickoff[:url].include?("_since=#{encoded}"),
    "expected kick-off URL to include _since=#{encoded}, got #{kickoff[:url].inspect}"
end

Then("the kick-off request carries _type {string}") do |types|
  kickoff = @fake.kickoff_requests.last
  bulk_assert kickoff, "expected a kick-off request"
  params = URI.decode_www_form(URI.parse(kickoff[:url]).query.to_s)
  values = params.select { |key, _| key == "_type" }.map(&:last)
  bulk_assert values == [ types ],
    "expected one _type parameter #{types.inspect}, got #{values.inspect}"
end

Then("Rook waited {int} seconds before polling again") do |seconds|
  bulk_assert @bulk_waits == [ seconds ],
    "expected the export to wait #{[ seconds ].inspect}, got #{@bulk_waits.inspect} " \
    "(report #{@bulk_result&.report.inspect})"
  polls = @fake.status_poll_requests.size
  bulk_assert polls == 2, "expected 2 status polls (busy, then complete), got #{polls}"
end

Then("the load fails naming {string}") do |reason|
  bulk_assert @bulk_result, "expected a bulk export result"
  bulk_assert !@bulk_result.loaded?, "expected load to fail"
  bulk_assert @bulk_result.error.to_s.include?(reason),
    "expected error to name #{reason.inspect}, got #{@bulk_result.error.inspect}"
end

Then("the load fails naming the error") do
  bulk_assert @bulk_result, "expected a bulk export result"
  bulk_assert !@bulk_result.loaded?, "expected load to fail"
  bulk_assert @bulk_result.error, "expected an error message"
  bulk_assert @bulk_result.error.include?("exception"),
    "expected error to name the OperationOutcome code, got #{@bulk_result.error.inspect}"
end

Then("Rook holds no resources from this export") do
  bulk_assert @bulk_result.resources.nil?, "expected no resources on failure, got #{@bulk_result.resources.inspect}"
end

Then("the report says {string}, not 0 patients") do |prefix|
  bulk_assert @bulk_result.report.start_with?(prefix),
    "expected report to start with #{prefix.inspect}, got #{@bulk_result.report.inspect}"
  bulk_assert !@bulk_result.report.include?("0 patients"),
    "report must not mention 0 patients: #{@bulk_result.report.inspect}"
end

Then("no log line or error message contains the test token") do
  log_text = @bulk_log_io.string
  bulk_assert !log_text.empty?, "expected a non-empty export log"
  bulk_assert log_text.include?("could not read"),
    "expected the failure log to include could not read, got #{log_text.inspect}"
  surfaces = [
    @bulk_result.error,
    @bulk_result.report,
    @bulk_result.provenance.inspect,
    log_text
  ].compact.join("\n")
  bulk_assert !surfaces.include?(BulkExportWorld::TEST_TOKEN),
    "token must not appear in logs, errors, or provenance"
end
