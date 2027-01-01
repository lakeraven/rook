# frozen_string_literal: true

require "json"
require "uri"

# In-process FHIR Bulk Data $export server for BulkExport specs. Implements
# the transport seam (no sockets). Records every request for assertions.
class FakeBulkFhirServer
  Response = Struct.new(:status, :headers, :body, keyword_init: true)

  DEFAULT_BASE_URL = "https://fhir.example.test/r4"
  DEFAULT_GROUP_ID = "synthetic-group-1"
  SYNTHETIC_PATIENT_MARKER = "SYNTHETIC-PATIENT-ID-7731"
  SYNTHETIC_DIAGNOSTIC = "SYNTHETIC-DIAGNOSTIC-TEXT"
  SYNTHETIC_SIG_PARAM = "SYNTHETIC-SIG"
  SYNTHETIC_NET_DETAIL = "SYNTHETIC-NET-DETAIL"
  SYNTHETIC_404_BODY = "SYNTHETIC-404-BODY"
  WRONG_TYPE_LINE_OBSERVATION_ID = "syn-wrong-type-line-obs"
  HOSTILE_MANIFEST_TYPE = "SYNPATIENTID7731_mrn_000123"
  SYNTHETIC_BAD_LINE_MARKER = "SYNTHETIC-BAD-LINE-4417"
  SYNTHETIC_ERROR_BODY = "SYNTHETIC-ERROR-BODY-5521"
  MALFORMED_LINE_SUFFIX = ",oops}"

  attr_reader :requests, :base_url, :group_id

  def initialize(
    base_url: DEFAULT_BASE_URL,
    group_id: DEFAULT_GROUP_ID,
    patient_count: 3,
    transaction_time: "2026-06-15T12:00:00.000Z",
    requires_access_token: true,
    poll_delays: nil,
    observation_per_patient: 0
  )
    @base_url = self.class.normalize_base_url(base_url)
    @group_id = group_id
    @patient_count = patient_count
    @transaction_time = transaction_time
    @requires_access_token = requires_access_token
    @poll_delays = poll_delays.nil? ? [] : Array(poll_delays)
    @observation_per_patient = observation_per_patient
    @requests = []
    @job_seq = 0
    @poll_attempt = 0
    @active_status_url = nil

    @kickoff_http_status = nil
    @kickoff_outcome_code = nil
    @status_outcome_code = nil
    @status_http_status = nil
    @missing_output_type = nil
    @truncated_output_type = nil
    @wrong_count_type = nil
    @malformed_output_type = nil
    @wrong_resource_type_line = nil
    @manifest_error_entries = nil
    @omit_transaction_time = false
    @custom_status_url = nil
    @custom_output_urls = {}
    @transport_raise = nil
    @transport_raise_on_request = nil
    @kickoff_without_content_location = false
    @kickoff_sync = false
    @kickoff_outcome_issues = nil
    @status_outcome_http_status = 500
    @status_outcome_issues = nil
    @content_location_header = nil
    @manifest_outputs = nil
    @hostile_output_type = nil
    @manifest_deleted = :unset
    @omit_output_count = false
    @omit_content_length = false
    @missing_output_404_body = nil
    @duplicate_patient_second_file = false
    @observation_only_export = false
    @manifest_requires_access_token = nil
    @manifest_error_scalar = nil
    @invalid_output_count = nil
    @invalid_output_count_type = nil
    @invalid_content_length = nil
    @content_length_short_type = nil
    @invalid_utf8_output_type = nil
    @status_rate_limited = false
    @resource_without_id_type = nil
    @kickoff_generic_error_body = nil
    @status_generic_error_body = nil
    @download_generic_error_type = nil
    @kickoff_200_with_content_location = false
    @manifest_output_scalar = nil
    @manifest_deleted_scalar = nil
    @download_http_status = nil
    @download_http_status_type = nil
    @omit_manifest_error = false
    @manifest_operation_outcome_output = false
    @kickoff_busy = []
    @kickoff_busy_outcome_body = false
    @status_busy = []
    @status_busy_repeat = false
    @status_busy_outcome_body = false
    @download_busy = {}
    @extra_output_types = []
  end

  def base_origin
    origin_of(URI.parse(@base_url))
  end

  def self.normalize_base_url(base_url)
    uri = URI.parse(base_url.to_s.sub(%r{/\z}, ""))
    scheme = uri.scheme.to_s.downcase
    host = uri.host.to_s.downcase
    port = uri.port
    default_port = scheme == "https" ? 443 : 80
    host_part = host.include?(":") && !host.start_with?("[") ? "[#{host}]" : host
    origin =
      if port == default_port
        "#{scheme}://#{host_part}"
      else
        "#{scheme}://#{host_part}:#{port}"
      end
    path = uri.path.to_s.sub(%r{/\z}, "")
    "#{origin}#{path}"
  end

  def export_kickoff_url(since: nil)
    query = "_outputFormat=application%2Ffhir%2Bndjson"
    query = "#{query}&_since=#{URI.encode_www_form_component(since)}" if since
    "#{@base_url}/Group/#{@group_id}/$export?#{query}"
  end

  def configure_kickoff_operation_outcome(code: "processing", codes: nil)
    @kickoff_http_status = 400
    if codes
      @kickoff_outcome_issues = Array(codes)
      @kickoff_outcome_code = nil
    else
      @kickoff_outcome_code = code
    end
    self
  end

  def configure_kickoff_http_status(status)
    @kickoff_http_status = status
    self
  end

  def configure_kickoff_sync
    @kickoff_sync = true
    self
  end

  def configure_kickoff_without_content_location
    @kickoff_without_content_location = true
    self
  end

  def configure_status_operation_outcome(code: "exception", http_status: 500, codes: nil)
    @status_outcome_http_status = http_status
    if codes
      @status_outcome_issues = Array(codes)
      @status_outcome_code = nil
    else
      @status_outcome_code = code
    end
    self
  end

  def configure_relative_content_location(path)
    @content_location_header = path
    self
  end

  def configure_hostile_manifest_output_type
    @hostile_output_type = HOSTILE_MANIFEST_TYPE
    self
  end

  def configure_unverifiable_completeness(resource_type: "Patient")
    @omit_output_count = true
    @omit_content_length = true
    @unverifiable_type = resource_type
    self
  end

  def configure_omit_content_length_only(resource_type: "Patient")
    @omit_content_length = true
    @unverifiable_type = resource_type
    self
  end

  def configure_omit_manifest_count_only(resource_type: "Patient")
    @omit_output_count = true
    @unverifiable_type = resource_type
    self
  end

  def configure_empty_manifest_output
    @manifest_outputs = []
    self
  end

  def configure_observation_only_export(observation_count: 2)
    @observation_only_export = true
    @patient_count = observation_count
    @observation_per_patient = 1
    @manifest_outputs = [
      output_entry("Observation", observation_resources, include_count: true)
    ]
    self
  end

  def configure_manifest_deleted(entries)
    @manifest_deleted = entries
    self
  end

  def configure_duplicate_patient_across_files
    @duplicate_patient_second_file = true
    self
  end

  def configure_missing_output_404_body(body)
    @missing_output_404_body = body
    self
  end

  def configure_status_expired(http_status: 404)
    @status_http_status = http_status
    self
  end

  def configure_missing_output_file(resource_type: "Patient")
    @missing_output_type = resource_type
    self
  end

  def configure_truncated_output(resource_type: "Patient")
    @truncated_output_type = resource_type
    self
  end

  def configure_wrong_manifest_count(resource_type: "Patient")
    @wrong_count_type = resource_type
    self
  end

  def configure_malformed_ndjson_line(resource_type: "Patient")
    @malformed_output_type = resource_type
    self
  end

  def configure_transaction_time(value)
    @transaction_time = value
    self
  end

  def configure_manifest_requires_access_token(value)
    @manifest_requires_access_token = value
    self
  end

  def configure_manifest_error_scalar(value)
    @manifest_error_scalar = value
    self
  end

  def configure_invalid_output_count(resource_type:, count:)
    @invalid_output_count_type = resource_type
    @invalid_output_count = count
    self
  end

  def configure_invalid_content_length(resource_type:, content_length:)
    @invalid_content_length = content_length
    @invalid_content_length_type = resource_type
    self
  end

  def configure_content_length_shorter_than_body(resource_type:)
    @content_length_short_type = resource_type
    self
  end

  def configure_invalid_utf8_output(resource_type: "Patient")
    @invalid_utf8_output_type = resource_type
    self
  end

  def configure_status_rate_limited(retry_after: 1)
    @status_rate_limited = true
    @status_rate_limit_retry_after = retry_after
    self
  end

  # Answers the next kick-offs with each +[status, retry_after]+ pair in
  # turn (e.g. +[[429, "2"]]+), then behaves normally. A nil retry_after
  # omits the header; any other value is sent verbatim via +to_s+. With
  # +operation_outcome_body+ each busy answer carries an OperationOutcome.
  def configure_kickoff_busy(responses, operation_outcome_body: false)
    @kickoff_busy = responses.map(&:dup)
    @kickoff_busy_outcome_body = operation_outcome_body
    self
  end

  # Answers status polls with each +[status, retry_after]+ pair in turn
  # before the normal poll sequence. With +repeat: true+ the first pair is
  # returned forever.
  def configure_status_busy(responses, repeat: false, operation_outcome_body: false)
    @status_busy = responses.map(&:dup)
    @status_busy_repeat = repeat
    @status_busy_outcome_body = operation_outcome_body
    self
  end

  # Answers every download of +resource_type+ with +status+ (e.g. 429 or
  # 503) and the given Retry-After.
  def configure_download_busy(resource_type:, status:, retry_after: "1")
    @download_busy[resource_type] = [ status, retry_after ]
    self
  end

  # Adds a manifest output entry of +type+ (count 1) whose file holds one
  # synthetic resource of that type.
  def configure_additional_output_type(type)
    @extra_output_types << type
    self
  end

  def output_url_for(type)
    @custom_output_urls[type] || "#{@base_url}/bulk-output/#{type}.ndjson?sig=#{SYNTHETIC_SIG_PARAM}"
  end

  def download_requests
    @requests.select { |r| output_path?(URI.parse(r[:url])) }
  end

  def configure_resource_without_id(resource_type: "Patient")
    @resource_without_id_type = resource_type
    self
  end

  def configure_kickoff_generic_error(status: 500, body: SYNTHETIC_ERROR_BODY)
    @kickoff_http_status = status
    @kickoff_outcome_code = nil
    @kickoff_outcome_issues = nil
    @kickoff_generic_error_body = body
    self
  end

  def configure_status_generic_error(status: 500, body: SYNTHETIC_ERROR_BODY)
    @status_outcome_code = nil
    @status_outcome_issues = nil
    @status_outcome_http_status = status
    @status_generic_error_body = body
    self
  end

  def configure_download_generic_error(resource_type: "Patient", status: 500, body: SYNTHETIC_ERROR_BODY)
    @download_generic_error_type = resource_type
    @download_http_status = status
    @download_generic_error_body = body
    self
  end

  def configure_kickoff_200_with_content_location
    @kickoff_200_with_content_location = true
    self
  end

  def configure_manifest_output_scalar(value)
    @manifest_output_scalar = value
    self
  end

  def configure_manifest_deleted_scalar(value)
    @manifest_deleted_scalar = value
    self
  end

  def configure_single_patient_export
    @patient_count = 1
    @observation_per_patient = 0
    self
  end

  def status_poll_requests
    @requests.select { |r| r[:url].include?("$bulk-status") }
  end

  def configure_wrong_resource_type_line(resource_type: "Patient")
    @wrong_resource_type_line = resource_type
    self
  end

  def configure_manifest_errors(entries)
    @manifest_error_entries = entries
    self
  end

  def configure_manifest_omit_error
    @omit_manifest_error = true
    self
  end

  def configure_manifest_operation_outcome_output
    @manifest_operation_outcome_output = true
    self
  end

  def configure_missing_transaction_time
    @omit_transaction_time = true
    self
  end

  def configure_foreign_status_url(url)
    @custom_status_url = url
    self
  end

  def configure_foreign_output_url(resource_type:, url:)
    @custom_output_urls[resource_type] = url
    self
  end

  def configure_transport_raise(error, on: :any)
    @transport_raise = error
    @transport_raise_on_request = on
    self
  end

  def transport
    method(:dispatch)
  end

  def dispatch(method:, url:, headers:)
    normalized = normalize_headers(headers)
    bearer = normalized["authorization"]
    entry = {
      method: method.to_s.upcase,
      url: url,
      headers: normalized,
      bearer_authorization: bearer.is_a?(String) && bearer.start_with?("Bearer ")
    }
    @requests << entry
    maybe_raise_transport!(entry)

    uri = URI.parse(url)
    if kickoff_request?(uri, url)
      handle_kickoff(uri, url)
    elsif status_request?(url)
      handle_status_poll
    elsif output_request?(uri)
      handle_output_download(uri, url)
    else
      Response.new(status: 404, headers: {}, body: "")
    end
  end

  def requests_to_origin(host)
    @requests.select { |r| URI.parse(r[:url]).host == host }
  end

  def requests_with_authorization_to(host)
    @requests.select do |r|
      uri = URI.parse(r[:url])
      uri.host == host && r[:bearer_authorization]
    end
  end

  def requests_to_url(url)
    @requests.select { |r| r[:url] == url }
  end

  def requests_with_authorization_to_url(url)
    @requests.select do |r|
      r[:url] == url && r[:bearer_authorization]
    end
  end

  def kickoff_requests
    @requests.select { |r| r[:url].include?("$export") }
  end

  private

  def maybe_raise_transport!(entry)
    return unless @transport_raise

    case @transport_raise_on_request
    when :any
      raise @transport_raise
    when :kickoff
      raise @transport_raise if entry[:url].include?("$export")
    when :poll
      raise @transport_raise if entry[:url] == @active_status_url
    when :download
      raise @transport_raise if output_path?(URI.parse(entry[:url]))
    end
  end

  def kickoff_request?(uri, url)
    return false unless url.start_with?(@base_url)

    match = uri.path.match(%r{/Group/(.+)/\$export\z})
    return false unless match

    segment = URI.decode_www_form_component(match[1].tr("+", " "))
    segment == @group_id
  end

  def status_request?(url)
    @active_status_url && (url == @active_status_url || url == @active_status_url_for_poll)
  end

  def output_request?(uri)
    output_path?(uri) || @custom_output_urls.values.any? { |u| u == uri.to_s }
  end

  def output_path?(uri)
    uri.path.include?("/bulk-output/")
  end

  def handle_kickoff(_uri, url)
    unless @kickoff_busy.empty?
      status, retry_after = @kickoff_busy.shift
      return busy_response(status, retry_after, @kickoff_busy_outcome_body)
    end

    if @kickoff_200_with_content_location
      @job_seq += 1
      location_ref = @content_location_header || "#{@base_url}/$bulk-status/job-#{@job_seq}"
      @active_status_url_for_poll = resolve_status_reference(location_ref)
      @active_status_url = location_ref.start_with?("http") ? location_ref : @active_status_url_for_poll
      return Response.new(
        status: 200,
        headers: { "content-location" => location_ref },
        body: ""
      )
    end

    if @kickoff_sync
      return Response.new(status: 200, headers: {}, body: "")
    end

    if @kickoff_without_content_location
      return Response.new(status: 202, headers: {}, body: "")
    end

    if @kickoff_http_status
      if @kickoff_outcome_issues
        return operation_outcome_response(@kickoff_http_status, @kickoff_outcome_issues)
      end
      if @kickoff_outcome_code
        return operation_outcome_response(@kickoff_http_status, @kickoff_outcome_code)
      end
      body = @kickoff_generic_error_body || ""
      return Response.new(status: @kickoff_http_status, headers: {}, body: body)
    end

    @job_seq += 1
    @poll_attempt = 0
    location_ref = @content_location_header || @custom_status_url || "#{@base_url}/$bulk-status/job-#{@job_seq}"
    @active_status_url_for_poll = resolve_status_reference(location_ref)
    @active_status_url = location_ref.start_with?("http") ? location_ref : @active_status_url_for_poll

    Response.new(
      status: 202,
      headers: { "content-location" => location_ref },
      body: ""
    )
  end

  def handle_status_poll
    unless @status_busy.empty?
      status, retry_after = @status_busy_repeat ? @status_busy.first : @status_busy.shift
      return busy_response(status, retry_after, @status_busy_outcome_body)
    end

    if @status_generic_error_body
      return Response.new(
        status: @status_outcome_http_status,
        headers: {},
        body: @status_generic_error_body
      )
    end

    if @status_outcome_issues
      return operation_outcome_response(@status_outcome_http_status, @status_outcome_issues)
    end
    if @status_outcome_code
      return operation_outcome_response(@status_outcome_http_status, @status_outcome_code)
    end

    if @status_rate_limited
      return Response.new(
        status: 429,
        headers: { "retry-after" => @status_rate_limit_retry_after.to_s },
        body: ""
      )
    end

    if @status_http_status
      msg = @status_http_status == 410 ? "gone" : "missing"
      return Response.new(status: @status_http_status, headers: {}, body: msg)
    end

    if @poll_attempt < @poll_delays.length
      delay = @poll_delays[@poll_attempt]
      @poll_attempt += 1
      headers = {}
      case delay
      when :missing then nil
      when :unparseable then headers["retry-after"] = "soon"
      else headers["retry-after"] = delay.to_s
      end
      return Response.new(status: 202, headers: headers, body: "")
    end

    Response.new(status: 200, headers: { "content-type" => "application/json" }, body: JSON.generate(manifest))
  end

  def manifest
    outputs =
      if @manifest_outputs
        @manifest_outputs.dup
      else
        build_default_outputs
      end

    if @hostile_output_type && !outputs.empty?
      outputs = outputs.dup
      outputs[0] = outputs[0].merge("type" => @hostile_output_type)
    end

    if @wrong_count_type
      entry = outputs.find { |o| o["type"] == @wrong_count_type }
      entry["count"] = entry["count"] + 99 if entry
    end

    if @invalid_output_count_type
      entry = outputs.find { |o| o["type"] == @invalid_output_count_type }
      entry["count"] = @invalid_output_count if entry
    end

    if @duplicate_patient_second_file
      dup_url = "#{@base_url}/bulk-output/Patient-dup.ndjson?sig=#{SYNTHETIC_SIG_PARAM}"
      outputs << { "type" => "Patient", "url" => dup_url, "count" => 1 }
    end

    requires_token =
      if @manifest_requires_access_token.nil?
        @requires_access_token
      else
        @manifest_requires_access_token
      end
    output_value =
      if @manifest_output_scalar
        @manifest_output_scalar
      else
        outputs
      end
    deleted_value =
      if @manifest_deleted_scalar
        @manifest_deleted_scalar
      elsif @manifest_deleted == :unset
        nil
      else
        @manifest_deleted
      end

    body = {
      "requiresAccessToken" => requires_token,
      "output" => output_value
    }
    body["transactionTime"] = @transaction_time unless @omit_transaction_time
    if @manifest_error_scalar
      body["error"] = @manifest_error_scalar
    elsif @manifest_error_entries
      body["error"] = @manifest_error_entries
    elsif !@omit_manifest_error
      body["error"] = []
    end
    body["deleted"] = deleted_value unless deleted_value.nil?
    body
  end

  def build_default_outputs
    return [] if @observation_only_export

    outputs = []
    if @manifest_operation_outcome_output
      outputs << output_entry("OperationOutcome", [ { "resourceType" => "OperationOutcome", "id" => "syn-oo-1" } ])
    else
      outputs << output_entry("Patient", patient_ndjson_lines)
    end
    if @observation_per_patient.positive?
      outputs << output_entry("Observation", observation_ndjson_lines)
    end
    @extra_output_types.each do |type|
      outputs << output_entry(type, extra_output_resources(type))
    end
    outputs
  end

  def output_entry(type, lines, include_count: nil)
    url = output_url_for(type)
    entry = { "type" => type, "url" => url }
    omit_count = @omit_output_count && (@unverifiable_type.nil? || @unverifiable_type == type)
    show_count = include_count.nil? ? !omit_count : include_count
    entry["count"] = lines.length if show_count
    entry
  end

  def handle_output_download(uri, url)
    type = output_type_for(url, uri)
    if @download_busy.key?(type)
      status, retry_after = @download_busy[type]
      return busy_response(status, retry_after, false)
    end

    if type == @download_generic_error_type
      return Response.new(
        status: @download_http_status,
        headers: {},
        body: @download_generic_error_body
      )
    end

    if type == @missing_output_type
      body = @missing_output_404_body || "missing output file"
      return Response.new(status: 404, headers: {}, body: body)
    end

    lines = ndjson_lines_for(type, url)
    body = lines.map { |r| JSON.generate(r) }.join("\n")
    body = "#{body}\n" unless body.empty?

    if type == @truncated_output_type
      short = body.byteslice(0, body.bytesize / 2)
      return Response.new(
        status: 200,
        headers: { "content-length" => body.bytesize.to_s },
        body: short
      )
    end

    if type == @malformed_output_type && !lines.empty?
      body = lines.map { |r| JSON.generate(r) }.join("\n")
      bad_line = "{\"resourceType\":\"Patient\",\"id\":\"#{SYNTHETIC_BAD_LINE_MARKER}\"#{MALFORMED_LINE_SUFFIX}"
      body = body.empty? ? "#{bad_line}\n" : "#{body}\n#{bad_line}\n"
    end

    if type == @invalid_utf8_output_type
      body = "\xFF\n"
    end

    if type == @resource_without_id_type
      body = "{\"resourceType\":\"#{type}\"}\n"
    end

    if type == @wrong_resource_type_line && !lines.empty?
      replaced = lines.map.with_index do |resource, index|
        if index == lines.length - 1
          { "resourceType" => "Observation", "id" => WRONG_TYPE_LINE_OBSERVATION_ID }
        else
          resource
        end
      end
      body = replaced.map { |r| JSON.generate(r) }.join("\n")
      body = "#{body}\n" unless body.empty?
    end

    headers = { "content-type" => "application/fhir+ndjson" }
    omit_length = @omit_content_length && (@unverifiable_type.nil? || @unverifiable_type == type)
    unless omit_length
      if type == @invalid_content_length_type && @invalid_content_length
        headers["content-length"] = @invalid_content_length
      elsif type == @content_length_short_type
        headers["content-length"] = (body.bytesize - 10).to_s
      else
        headers["content-length"] = body.bytesize.to_s
      end
    end

    Response.new(status: 200, headers: headers, body: body)
  end

  def output_type_for(url, uri)
    return "Patient" if url.include?("Patient-dup.ndjson")
    return Regexp.last_match(1) if url =~ %r{/bulk-output/([^/.]+)\.ndjson}

    @custom_output_urls.find { |_type, u| u == url }&.first || uri.path.split("/").last&.sub(".ndjson", "")
  end

  def ndjson_lines_for(type, url)
    if url.to_s.include?("Patient-dup.ndjson")
      return [ { "resourceType" => "Patient", "id" => SYNTHETIC_PATIENT_MARKER } ]
    end

    case type
    when "Patient" then patient_resources
    when "Observation" then observation_resources
    when "OperationOutcome" then [ { "resourceType" => "OperationOutcome", "id" => "syn-oo-1" } ]
    else @extra_output_types.include?(type) ? extra_output_resources(type) : []
    end
  end

  def resolve_status_reference(reference)
    return reference if reference.start_with?("http")

    URI.join("#{@base_url}/", reference).to_s
  end

  def patient_ndjson_lines
    patient_resources
  end

  def observation_ndjson_lines
    observation_resources
  end

  def patient_resources
    (1..@patient_count).map do |i|
      id = i == 1 ? SYNTHETIC_PATIENT_MARKER : "syn-patient-#{i}"
      { "resourceType" => "Patient", "id" => id }
    end
  end

  def observation_resources
    resources = []
    (1..@patient_count).each do |i|
      @observation_per_patient.times do |j|
        resources << { "resourceType" => "Observation", "id" => "syn-obs-#{i}-#{j}",
          "subject" => { "reference" => "Patient/syn-patient-#{i}" } }
      end
    end
    resources
  end

  def extra_output_resources(type)
    [ { "resourceType" => type, "id" => "syn-#{type.downcase}-1" } ]
  end

  def busy_response(status, retry_after, outcome_body)
    headers = {}
    headers["retry-after"] = retry_after.to_s unless retry_after.nil?
    body = ""
    if outcome_body
      body = JSON.generate(
        "resourceType" => "OperationOutcome",
        "issue" => [ { "severity" => "error", "code" => "throttled", "diagnostics" => SYNTHETIC_DIAGNOSTIC } ]
      )
      headers["content-type"] = "application/fhir+json"
    end
    Response.new(status: status, headers: headers, body: body)
  end

  def operation_outcome_response(status, code_or_codes)
    codes = code_or_codes.is_a?(Array) ? code_or_codes : [ code_or_codes ]
    issues = codes.map do |code|
      { "severity" => "error", "code" => code, "diagnostics" => SYNTHETIC_DIAGNOSTIC }
    end
    body = {
      "resourceType" => "OperationOutcome",
      "issue" => issues
    }
    Response.new(
      status: status,
      headers: { "content-type" => "application/fhir+json" },
      body: JSON.generate(body)
    )
  end

  def normalize_headers(headers)
    headers.transform_keys { |k| k.to_s.downcase }
  end

  def origin_of(uri)
    port = uri.port
    default = uri.scheme == "https" ? 443 : 80
    if port == default
      "#{uri.scheme}://#{uri.host}"
    else
      "#{uri.scheme}://#{uri.host}:#{port}"
    end
  end
end
