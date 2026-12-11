# frozen_string_literal: true

require "json"
require "net/http"
require "time"
require "uri"
require "rook/source_descriptor"
require_relative "resource_feed"

module Rook
  module Ingest
    # Group-level FHIR Bulk Data +$export+ (rook#64, first slice).
    #
    # +run+ obtains a bearer token, kicks off +Group/{id}/$export+, polls the
    # status URL, downloads every output file, and only then calls
    # Rook::Ingest.load once with a ResourceFeed. Any failure returns a result
    # whose +resources+ is nil and whose report is +"could not read: ..."+:
    # a partial export is never loaded. +Result+ is frozen. +resources+ is the
    # array Rook::Ingest.load returned.
    #
    # The token comes from +token_provider+ (one +call+ per +run+, before any
    # request). This slice does not obtain tokens (#177). A nil, empty, or
    # non-String token, or a provider that raises, fails closed and sends no
    # request. A raised provider is reported by exception class only.
    #
    # The token is placed only in the +Authorization: Bearer+ header, and only
    # on requests to the origin of +base_url+ (scheme, host, and port; default
    # ports are normalized). A status URL on another origin fails before it is
    # requested. An output URL on another origin fails before it is requested
    # when the manifest's +requiresAccessToken+ is true. When
    # +requiresAccessToken+ is false, downloads send no Authorization header,
    # and a file URL on another origin is fetched without the token.
    #
    # +group_id+ is one path segment. It is percent-encoded and is not
    # rejected for any reason other than being empty, so it cannot add a
    # segment, a query, or a fragment.
    #
    # +error+, +report+, +provenance+, and log lines never include the token,
    # any URL (status and file URLs can carry signed query tokens), a response
    # body, NDJSON, a resource id, OperationOutcome +diagnostics+ or +details+
    # text, or a rescued exception's message. OperationOutcome failures name
    # issue +code+ values only. A file is named by manifest index and type,
    # for example +"output 2 (Observation)"+. JSON::ParserError is not wrapped:
    # its message echoes the input. Rook::Ingest::ResourceFeed and
    # Rook::Ingest.load errors are mapped to a fixed reason by exception
    # class, because their messages include +resource.inspect+ or resource ids.
    #
    # An optional +logger+ receives stage lines only, such as
    # "bulk export: kick-off accepted",
    # "bulk export: export in progress, waiting 3s",
    # "bulk export: downloaded output 1 (Patient)", and
    # "bulk export: could not read: ...". Those lines have no URLs, no ids,
    # and no counts of anything but files.
    #
    # +max_wait+ caps the total Retry-After delay. The run fails with
    # "timed out" before sleeping past that cap. A missing or unparseable
    # Retry-After (including an HTTP-date, which this slice does not parse)
    # waits 5 seconds. A value below 1 waits 1 second. A 3xx is a failure and
    # is not followed.
    #
    # Not in this slice: obtaining tokens (#177), +$export+ job DELETE/cancel,
    # +_type+ filters, streaming large files to disk, and HTTP-date
    # Retry-After. The default transport is Net::HTTP with open and read
    # timeouts and default TLS verification. It does not follow redirects.
    # Specs inject a transport; the default is not exercised by them.
    class BulkExport
      DEFAULT_MAX_WAIT = 3600
      DEFAULT_RETRY_AFTER = 5
      MIN_RETRY_AFTER = 1
      JSON_MEDIA = "application/fhir+json"
      NDJSON_MEDIA = "application/fhir+ndjson"
      INSTANT = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})\z/
      RESOURCE_TYPE = /\A[A-Za-z][A-Za-z0-9_]{0,63}\z/
      ISSUE_CODE = /\A[A-Za-z][A-Za-z0-9-]{0,63}\z/
      TOKEN_BREAK = /[[:cntrl:]\u2028\u2029]/

      # Immutable outcome of one +run+. +loaded?+ is true only when +error+
      # is nil. On failure +resources+, +patient_count+, and
      # +transaction_time+ are nil.
      class Result
        attr_reader :resources, :patient_count, :transaction_time, :error, :report, :provenance

        def initialize(resources:, patient_count:, transaction_time:, error:, report:, provenance:)
          @resources = resources
          @patient_count = patient_count
          @transaction_time = transaction_time&.dup&.freeze
          @error = error&.dup&.freeze
          @report = report.dup.freeze
          @provenance = provenance.freeze
          freeze
        end

        def loaded?
          error.nil?
        end
      end

      # Internal failure carrying a caller-safe message. Never raised past +run+.
      class ExportFailure < StandardError; end

      # Transport failure whose message is the original exception class only.
      class TransportError < StandardError; end

      def initialize(base_url:, group_id:, source:, token_provider:,
        transport: HttpTransport.new, sleeper: Kernel.method(:sleep),
        logger: nil, max_wait: DEFAULT_MAX_WAIT)
        @base_url = normalize_base_url(base_url)
        @origin = origin_of(URI.parse(@base_url))
        @group_id = validate_group_id(group_id)
        @source = validate_source(source)
        @token_provider = validate_token_provider(token_provider)
        @transport = transport
        @sleeper = sleeper
        @logger = logger
        @max_wait = max_wait
        @since = nil
      end

      def run(since: nil)
        validate_since!(since)
        @since = since.nil? ? nil : since.dup.freeze
        begin
          execute
        rescue ExportFailure => e
          failure_result(e.message)
        rescue TransportError => e
          failure_result("transport failed: #{e.message}")
        rescue StandardError => e
          failure_result("export failed: #{e.class}")
        end
      end

      # Net::HTTP transport used only when the caller does not inject one.
      # Sets open and read timeouts, leaves TLS verification at the library
      # default, does not follow redirects, and does not retry. Returns
      # +status+ (Integer), +headers+ (lower-cased String keys), and +body+
      # (String). A 3xx is returned as a failure status; it is not requested
      # again.
      class HttpTransport
        OPEN_TIMEOUT = 60
        READ_TIMEOUT = 60

        Response = Struct.new(:status, :headers, :body, keyword_init: true)

        def call(method:, url:, headers:)
          raise ArgumentError, "unsupported HTTP method" unless method.to_s.upcase == "GET"

          uri = URI.parse(url)
          Net::HTTP.start(
            uri.host,
            uri.port,
            use_ssl: uri.scheme == "https",
            open_timeout: OPEN_TIMEOUT,
            read_timeout: READ_TIMEOUT
          ) do |http|
            http.max_retries = 0
            response = http.request(build_request(uri, headers))
            Response.new(
              status: Integer(response.code, 10),
              headers: downcased_headers(response),
              body: response.body.to_s
            )
          end
        end

        private

        def build_request(uri, headers)
          request = Net::HTTP::Get.new(uri.request_uri)
          headers.each { |key, value| request[key.to_s] = value.to_s }
          request
        end

        def downcased_headers(response)
          lowered = {}
          response.each_header { |key, value| lowered[key.to_s.downcase] = value.to_s }
          lowered
        end
      end

      private

      def execute
        token = fetch_token
        status_url = request_kickoff(token)
        manifest = poll_status(status_url, token)
        resources = download_all(manifest, token)
        commit(resources, manifest.fetch(:transaction_time))
      end

      def fetch_token
        token = @token_provider.call
      rescue StandardError => e
        fail!("token provider failed: #{e.class}")
      else
        fail!("token provider returned no token") unless usable_token?(token)
        token
      end

      def usable_token?(token)
        token.is_a?(String) && !token.empty? && !token.match?(TOKEN_BREAK)
      end

      def request_kickoff(token)
        response = get(kickoff_url, kickoff_headers(token))
        fail!(kickoff_error(response)) unless response.status == 202

        location = header(response.headers, "content-location")
        location = location.strip if location
        fail!("kick-off missing content-location") if location.nil? || location.empty?

        status_url = resolve_reference(location)
        fail!("kick-off content-location is invalid") if status_url.nil?
        fail!("status url is outside the export origin") unless same_origin?(status_url)

        log("bulk export: kick-off accepted")
        status_url
      end

      def kickoff_url
        params = [ [ "_outputFormat", NDJSON_MEDIA ] ]
        params << [ "_since", @since ] if @since
        "#{@base_url}/Group/#{escape_path_segment(@group_id)}/$export?#{URI.encode_www_form(params)}"
      end

      def kickoff_headers(token)
        {
          "accept" => JSON_MEDIA,
          "prefer" => "respond-async",
          "authorization" => bearer(token)
        }
      end

      def kickoff_error(response)
        return "kick-off redirect" if redirect?(response)

        codes = outcome_codes(response.body)
        return "operation outcome: #{codes.join(", ")}" if codes

        "kick-off failed"
      end

      def poll_status(status_url, token)
        waited = 0
        loop do
          response = get(status_url, status_headers(token))
          case response.status
          when 200
            return accept_manifest(response.body)
          when 202
            seconds = retry_after_seconds(response.headers)
            fail!("timed out waiting for the export") if waited + seconds > @max_wait
            log("bulk export: export in progress, waiting #{seconds}s")
            wait(seconds)
            waited += seconds
          else
            fail!(status_error(response))
          end
        end
      end

      def status_headers(token)
        {
          "accept" => JSON_MEDIA,
          "authorization" => bearer(token)
        }
      end

      def status_error(response)
        return "export expired" if response.status == 404 || response.status == 410
        return "status poll redirect" if redirect?(response)

        codes = outcome_codes(response.body)
        return "operation outcome: #{codes.join(", ")}" if codes

        "status poll failed"
      end

      def retry_after_seconds(headers)
        raw = header(headers, "retry-after")
        return DEFAULT_RETRY_AFTER if raw.nil?

        text = raw.strip
        return DEFAULT_RETRY_AFTER unless text.match?(/\A-?\d+\z/)

        seconds = Integer(text, 10)
        seconds < MIN_RETRY_AFTER ? MIN_RETRY_AFTER : seconds
      end

      def wait(seconds)
        @sleeper.call(seconds)
      rescue StandardError => e
        fail!("wait failed: #{e.class}")
      end

      def accept_manifest(body)
        manifest = parse_json_object(body)
        fail!("manifest is malformed") unless manifest

        transaction_time = manifest["transactionTime"]
        fail!("manifest transactionTime is invalid") unless fhir_instant?(transaction_time)

        requires_access_token = manifest["requiresAccessToken"]
        unless requires_access_token == true || requires_access_token == false
          fail!("manifest requiresAccessToken is invalid")
        end

        reject_manifest_errors!(manifest)
        {
          transaction_time: transaction_time,
          requires_access_token: requires_access_token,
          files: output_files(manifest)
        }
      end

      def reject_manifest_errors!(manifest)
        return unless manifest.key?("error")

        errors = manifest["error"]
        fail!("manifest error is invalid") unless errors.is_a?(Array)
        fail!("manifest reported errors") unless errors.empty?
      end

      def output_files(manifest)
        output = manifest["output"]
        fail!("manifest output is invalid") unless output.is_a?(Array)

        output.each_with_index.map { |entry, index| output_file(entry, index + 1) }
      end

      def output_file(entry, index)
        fail!("output #{index} is invalid") unless entry.is_a?(Hash)

        type = entry["type"]
        fail!("output #{index} type is invalid") unless type.is_a?(String) && type.match?(RESOURCE_TYPE)

        url = entry["url"]
        fail!("output #{index} (#{type}) url is invalid") unless url.is_a?(String) && http_url?(url)

        {
          index: index,
          type: type,
          url: url,
          count: output_count(entry, index, type)
        }
      end

      def output_count(entry, index, type)
        return nil unless entry.key?("count")

        count = entry["count"]
        fail!("output #{index} (#{type}) count is invalid") unless count.is_a?(Integer) && count >= 0
        count
      end

      def download_all(manifest, token)
        resources = []
        manifest[:files].each do |file|
          resources.concat(download_file(file, token, manifest[:requires_access_token]))
        end
        resources
      end

      def download_file(file, token, requires_access_token)
        label = file_label(file)
        if requires_access_token && !same_origin?(file[:url])
          fail!("#{label} is outside the export origin")
        end

        response = get(file[:url], download_headers(token, requires_access_token))
        fail!(download_error(label, response)) unless response.status == 200
        fail!("#{label} is malformed") unless response.body.is_a?(String)

        check_length!(label, response.body, response.headers)
        text = utf8_text(response.body)
        fail!("#{label} is malformed") if text.nil?

        resources = parse_ndjson(text, file, label)
        if !file[:count].nil? && resources.length != file[:count]
          fail!("#{label} count does not match")
        end

        log("bulk export: downloaded #{label}")
        resources
      end

      def download_headers(token, requires_access_token)
        headers = { "accept" => NDJSON_MEDIA }
        headers["authorization"] = bearer(token) if requires_access_token
        headers
      end

      def download_error(label, response)
        return "#{label} is missing" if response.status == 404 || response.status == 410
        return "#{label} redirect" if redirect?(response)

        codes = outcome_codes(response.body)
        return "#{label} operation outcome: #{codes.join(", ")}" if codes

        "#{label} failed"
      end

      def check_length!(label, body, headers)
        length = content_length(headers)
        return if length == :absent
        fail!("#{label} content-length is invalid") if length == :invalid
        fail!("#{label} ended early") if body.bytesize < length
        fail!("#{label} content-length does not match") if body.bytesize > length
      end

      def content_length(headers)
        raw = header(headers, "content-length")
        return :absent if raw.nil?

        text = raw.strip
        return :absent if text.empty?
        return :invalid unless text.match?(/\A\d+\z/)

        Integer(text, 10)
      end

      def parse_ndjson(body, file, label)
        lines = body.split("\n", -1)
        lines.pop if lines.last == ""
        resources = []
        lines.each do |line|
          line = line.delete_suffix("\r").strip
          next if line.empty?

          resources << parse_line(line, file[:type], label)
        end
        resources
      end

      def parse_line(line, type, label)
        resource = JSON.parse(line)
        fail!("#{label} is malformed") unless resource.is_a?(Hash)

        actual = resource["resourceType"]
        fail!("#{label} is malformed") unless actual.is_a?(String)
        fail!("#{label} resourceType does not match") unless actual == type
        resource
      rescue JSON::ParserError, EncodingError
        fail!("#{label} is malformed")
      end

      def commit(resources, transaction_time)
        loaded = Rook::Ingest.load(ResourceFeed.new(resources: resources, source: @source))
        success_result(loaded, transaction_time)
      rescue DuplicateResourceError
        fail!("load rejected the export: duplicate resource")
      rescue MalformedResourceError
        fail!("load rejected the export: malformed resource")
      rescue DuplicateSourceError
        fail!("load rejected the export: duplicate source")
      rescue StandardError => e
        fail!("load rejected the export: #{e.class}")
      end

      def success_result(resources, transaction_time)
        patient_count = resources.count { |resource| resource["resourceType"] == "Patient" }
        Result.new(
          resources: resources,
          patient_count: patient_count,
          transaction_time: transaction_time,
          error: nil,
          report: "loaded #{patient_count} patients",
          provenance: provenance(:loaded, transaction_time)
        )
      end

      def failure_result(message)
        log("bulk export: could not read: #{message}")
        Result.new(
          resources: nil,
          patient_count: nil,
          transaction_time: nil,
          error: message,
          report: "could not read: #{message}",
          provenance: provenance(:could_not_read, nil)
        )
      end

      def provenance(status, transaction_time)
        {
          source_id: @source.id,
          group_id: @group_id,
          since: @since,
          transaction_time: transaction_time,
          status: status
        }
      end

      def fail!(message)
        raise ExportFailure.new(message), cause: nil
      end

      def get(url, headers)
        @transport.call(method: "GET", url: url, headers: headers)
      rescue StandardError => e
        raise TransportError.new(e.class.to_s), cause: nil
      end

      def log(message)
        @logger&.info(message)
      end

      def bearer(token)
        "Bearer #{token}"
      end

      def file_label(file)
        "output #{file[:index]} (#{file[:type]})"
      end

      def validate_source(source)
        unless source.is_a?(Rook::SourceDescriptor)
          raise ArgumentError, "source must be a SourceDescriptor"
        end
        unless source.primary?
          raise ArgumentError, "source channel must be primary_fhir"
        end

        source
      end

      def validate_group_id(group_id)
        text = group_id.to_s
        raise ArgumentError, "group_id must be a non-empty string" if text.empty?

        text.dup.freeze
      end

      def validate_token_provider(token_provider)
        unless token_provider.respond_to?(:call)
          raise ArgumentError, "token_provider must respond to call"
        end

        token_provider
      end

      def validate_since!(since)
        return if since.nil?
        return if fhir_instant?(since)

        raise ArgumentError, "since must be a FHIR instant"
      end

      def normalize_base_url(base_url)
        uri = URI.parse(base_url.to_s)
        unless uri.is_a?(URI::HTTP) && !uri.host.to_s.empty?
          raise ArgumentError, "base_url must be an http(s) URL"
        end
        if uri.userinfo || uri.query || uri.fragment
          raise ArgumentError, "base_url must be an http(s) URL"
        end

        "#{origin_of(uri)}#{uri.path.to_s.sub(%r{/\z}, "")}"
      rescue URI::InvalidURIError
        raise ArgumentError, "base_url must be an http(s) URL"
      end

      def origin_of(uri)
        scheme = uri.scheme.to_s.downcase
        host = uri.host.to_s.downcase
        return nil if host.empty? || !%w[ http https ].include?(scheme)

        port = uri.port
        default_port = scheme == "https" ? 443 : 80
        host_part = host.include?(":") && !host.start_with?("[") ? "[#{host}]" : host
        if port == default_port
          "#{scheme}://#{host_part}"
        else
          "#{scheme}://#{host_part}:#{port}"
        end
      end

      def same_origin?(url)
        origin_of(URI.parse(url)) == @origin
      rescue URI::InvalidURIError
        false
      end

      def resolve_reference(reference)
        resolved = URI.join("#{@base_url}/", reference)
        return nil unless resolved.is_a?(URI::HTTP) && !resolved.host.to_s.empty?

        resolved.to_s
      rescue URI::Error
        nil
      end

      def escape_path_segment(value)
        URI.encode_www_form_component(value).gsub("+", "%20")
      end

      # A FHIR instant: full date, seconds, and a timezone. Time.iso8601
      # accepts dates that roll over (31 February) and timestamps with no
      # timezone, so the shape is checked and the calendar fields must
      # round-trip.
      def fhir_instant?(value)
        return false unless value.is_a?(String) && value.match?(INSTANT)

        parsed = Time.iso8601(value)
        parsed.strftime("%Y-%m-%dT%H:%M:%S") == value[0, 19]
      rescue ArgumentError
        false
      end

      def http_url?(value)
        uri = URI.parse(value)
        uri.is_a?(URI::HTTP) && !uri.host.to_s.empty?
      rescue URI::InvalidURIError
        false
      end

      def header(headers, name)
        return nil unless headers.is_a?(Hash)

        _key, value = headers.find { |key, _value| key.to_s.downcase == name }
        case value
        when nil then nil
        when Array then value.first&.to_s
        else value.to_s
        end
      end

      def redirect?(response)
        status = response.status
        status.is_a?(Integer) && status >= 300 && status < 400
      end

      def outcome_codes(body)
        parsed = parse_json_object(body)
        return nil unless parsed && parsed["resourceType"] == "OperationOutcome"

        issues = parsed["issue"]
        return nil unless issues.is_a?(Array)

        codes = issues.filter_map { |issue| issue_code(issue) }
        codes.empty? ? nil : codes
      end

      def issue_code(issue)
        return nil unless issue.is_a?(Hash)

        code = issue["code"]
        return nil unless code.is_a?(String) && code.match?(ISSUE_CODE)

        code
      end

      def parse_json_object(body)
        return nil unless body.is_a?(String)

        parsed = JSON.parse(body)
        parsed.is_a?(Hash) ? parsed : nil
      rescue JSON::ParserError, EncodingError
        nil
      end

      def utf8_text(body)
        text = body.dup.force_encoding(Encoding::UTF_8)
        text.valid_encoding? ? text : nil
      end
    end
  end
end
