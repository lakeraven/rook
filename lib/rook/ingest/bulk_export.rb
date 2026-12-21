# frozen_string_literal: true

require "ipaddr"
require "json"
require "net/http"
require "time"
require "uri"
require "fhir_models"
require "rook/source_descriptor"
require "rook/source_coverage"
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
    # array Rook::Ingest.load returned. SUPPLIED_ELEMENTS declares the data
    # elements an export supplies by resource type (rook#158), and
    # +Result#supplied_elements+ is what a loaded export carried.
    #
    # The token comes from +token_provider+ (one +call+ per +run+, before any
    # request). This slice does not obtain tokens (#177). A nil, non-String,
    # or token that is empty after +strip+, or a provider that raises, fails
    # closed and sends no request. A raised provider is reported by exception
    # class only.
    #
    # The token is placed only in the +Authorization: Bearer+ header, and only
    # on requests to the origin of +base_url+ (scheme, host, and port; default
    # ports are normalized). Kick-off +content-location+ must be an absolute
    # http(s) URL with a host. A reference that is not one fails with
    # "kick-off content-location is invalid" before any further request. A
    # relative reference is not resolved against +base_url+. The status URL
    # must be same-origin. A status URL on another origin fails before it is
    # requested. An output URL on another origin fails
    # before it is requested when the manifest's +requiresAccessToken+ is
    # true. When +requiresAccessToken+ is false, downloads send no
    # Authorization header, and an allowed https file URL on another origin
    # is fetched without the token.
    #
    # +base_url+ must be https. A loopback host (+localhost+, +127.0.0.0/8+,
    # or +::1+) may use http; any other http base raises ArgumentError. An
    # output URL may be http only when +base_url+ itself is loopback. An
    # output on the same origin as +base_url+ is trusted whatever its host,
    # because the operator chose that base. The restricted-host rules below
    # apply only to other origins. A loopback base still loads a same-origin
    # http file. The status URL is same-origin-checked, so a scheme or port
    # change is not requested.
    #
    # An output host on another origin, after unbracketing IPv6, must be a
    # canonical IP literal or a DNS name. A canonical IP literal is a host
    # +IPAddr+ parses. It is rejected when it lies in a reserved range, kept
    # as frozen +IPAddr+ constants. IPv4 ranges: +0.0.0.0/8+, +10.0.0.0/8+,
    # +100.64.0.0/10+, +127.0.0.0/8+, +169.254.0.0/16+, +172.16.0.0/12+,
    # +192.0.0.0/24+, +192.168.0.0/16+, +198.18.0.0/15+, +224.0.0.0/4+, and
    # +240.0.0.0/4+ (including +255.255.255.255+). IPv6 ranges: +::/128+,
    # +::1/128+, +fc00::/7+, +fe80::/10+, +fec0::/10+, and +ff00::/8+. IPv6
    # forms that embed IPv4 are judged by extracting that IPv4 and applying
    # the IPv4 list: IPv4-mapped +::ffff:0:0/96+, IPv4-compatible +::/96+,
    # NAT64 +64:ff9b::/96+, and 6to4 +2002::/16+ (IPv4 in bits 16–47). A DNS
    # name is allowed when, after one trailing dot is removed, its last label
    # starts with a letter and is only letters, digits, and hyphens, and the
    # name does not end in the label +local+, +internal+, or +localhost+, or
    # the suffix +home.arpa+ (case-insensitive). That admits real TLDs and
    # rejects every all-numeric or hex dotted form. Names are not resolved,
    # so a public DNS name that resolves to an internal address is not
    # detected in this slice. Anything else fails before it is requested with
    # +"output N (Type) url is not allowed"+, whatever +requiresAccessToken+
    # says.
    #
    # +group_id+ is one path segment. It is percent-encoded. It is rejected
    # when empty, ".", or "..", so it cannot add a segment, a query, or a
    # fragment.
    #
    # +clock+ responds to +call+ and returns a Time. It defaults to
    # +-> { Time.now }+. A clock that does not respond to +call+ raises
    # ArgumentError. A clock that raises fails the run by exception class
    # only. +since+, when given, must be a FHIR instant or +run+ raises
    # ArgumentError. The manifest +transactionTime+ must be one too, or the
    # run fails with "manifest transactionTime is invalid". A FHIR instant
    # has at most 9 fractional digits. On an incremental run, a
    # +transactionTime+ earlier than +since+ (compared as times) fails with
    # "manifest transactionTime is before since". A +transactionTime+ more
    # than 300 seconds after +clock.call+ fails with "manifest transactionTime
    # is in the future".
    #
    # +error+, +report+, +provenance+, and log lines never include the token,
    # any URL (status and file URLs can carry signed query tokens), a response
    # body, NDJSON, a resource id, OperationOutcome +diagnostics+ or +details+
    # text, or a rescued exception's message. Before a failure message is
    # stored, logged, or reported, a message that contains the run's token is
    # replaced entirely with +"export failed"+. OperationOutcome failures name
    # issue +code+ values only. Only FHIR R4 IssueType codes are named; any
    # other code is named +"unknown"+. Named codes are de-duplicated and
    # capped so the error stays short. A status poll that returns 200 with an
    # OperationOutcome body fails the same way and is not read as a manifest.
    # A file is named by manifest index and a validated FHIR R4 resource type,
    # for example +"output 2 (Observation)"+. A manifest type outside that
    # list fails as +"output N type is invalid"+ and the value is not
    # repeated. An +output+ entry of type +OperationOutcome+ fails before any
    # download with +"output N (OperationOutcome) is an error file"+. Each
    # NDJSON resource must have a non-empty String +id+; otherwise the file
    # fails as +"output N (Type) is malformed"+.
    # JSON::ParserError messages are never used (they echo the
    # input). Rook::Ingest::ResourceFeed and Rook::Ingest.load errors are
    # mapped to a fixed reason by exception class, because their messages
    # include +resource.inspect+ or resource ids.
    #
    # An optional +logger+ receives stage lines only, such as
    # "bulk export: kick-off accepted",
    # "bulk export: export in progress, waiting 3s",
    # "bulk export: downloaded output 1 (Patient)", and
    # "bulk export: could not read: ...". Those lines have no URLs, no ids,
    # and no counts of anything but files. A logger that raises does not
    # escape +run+ and does not change the Result.
    #
    # Completeness has to be verifiable. A file whose response has no
    # +content-length+ and whose manifest entry has no +count+ fails with
    # "completeness cannot be verified" and is not loaded. Either value alone
    # is enough to check the file. A full export (+since+ nil) that yields
    # zero Patient resources fails with "export returned no patients". An
    # incremental export may load zero patients.
    #
    # Manifest +error+ is required. A missing key fails with "manifest error
    # is missing". A non-array value is invalid. A non-empty array fails
    # with "manifest reported errors".
    #
    # Manifest +deleted+ may be absent or an empty array. A non-array value
    # is invalid. A non-empty array fails with "manifest lists deleted
    # resources, which this slice does not apply".
    #
    # +types+ is the list of resource types to export. It defaults to
    # +DEFAULT_TYPES+, the types the measures read. It must be a non-empty
    # Array of unique Strings from +RESOURCE_TYPES+, must include +Patient+,
    # and must not include +OperationOutcome+; otherwise the constructor
    # raises ArgumentError. The kick-off sends it as one +_type+ parameter,
    # comma-separated, in the given order. A manifest +output+ entry of any
    # other type fails while the manifest is validated, before any download,
    # with +"output N (Type) was not requested"+. +provenance[:types]+ is the
    # frozen requested list, on success and on failure.
    #
    # A kick-off or status poll answered 429 or 503 means the server is busy.
    # Its body is ignored. Rook waits the Retry-After delay, logs
    # "bulk export: server busy (<status>), waiting <n>s", and sends the same
    # request again with the same headers. Downloads are not retried: a busy
    # download fails like any other non-200 download.
    #
    # +max_wait+ is a finite non-negative number. It caps the total wait of
    # one +run+: every Retry-After delay, whether from a 202 poll or from a
    # busy kick-off or poll, counts against the same budget. The run fails
    # with "timed out waiting for the export" before a wait would push the
    # total past that cap, so it never sleeps past it. Retry-After is either
    # delay-seconds (digits only) or an HTTP-date. An HTTP-date waits the
    # whole seconds from +clock.call+ to that date, rounded up; a clock that
    # raises or returns a non-Time fails the run by class only. A missing or
    # unparseable Retry-After waits 5 seconds. A delay below 1 (including a
    # date at or before the clock) waits 1 second. A 3xx is a failure and is
    # not followed.
    #
    # Not handled in this slice: obtaining tokens (#177), +$export+ job
    # DELETE/cancel, streaming large files to disk, applying manifest
    # +deleted+ entries, retrying downloads, an overall wall-clock deadline
    # and request-count cap, checking the manifest +request+ against the
    # kick-off, and verifying chunked downloads without a manifest +count+
    # (they fail closed today).
    # The default transport is Net::HTTP with open and read timeouts and
    # default TLS verification. It passes the unbracketed hostname to
    # Net::HTTP and does not follow redirects. Specs inject a transport;
    # the default is not exercised by them.
    class BulkExport
      DEFAULT_MAX_WAIT = 3600
      DEFAULT_RETRY_AFTER = 5
      MIN_RETRY_AFTER = 1
      # Statuses that mean the server is busy; the request is sent again.
      BUSY_STATUSES = [ 429, 503 ].freeze
      # Resource types the measures read. Requested by default via +_type+.
      DEFAULT_TYPES = %w[
        Patient Encounter Condition Observation Procedure Immunization
        MedicationRequest Location Organization Practitioner
      ].map(&:freeze).freeze
      # Manifest transactionTime may lead the clock by at most this many seconds.
      MAX_FUTURE_SKEW = 300
      MAX_NAMED_ISSUE_CODES = 5
      JSON_MEDIA = "application/fhir+json"
      NDJSON_MEDIA = "application/fhir+ndjson"
      INSTANT = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})\z/
      TOKEN_BREAK = /[[:cntrl:]\u2028\u2029]/
      # Reserved output addresses. Frozen so a later mutation cannot widen them.
      # Embedding forms are not listed here; +embedded_ipv4+ extracts the IPv4
      # and applies +IPV4_RESERVED+.
      IPV4_RESERVED = [
        IPAddr.new("0.0.0.0/8"),
        IPAddr.new("10.0.0.0/8"),
        IPAddr.new("100.64.0.0/10"),
        IPAddr.new("127.0.0.0/8"),
        IPAddr.new("169.254.0.0/16"),
        IPAddr.new("172.16.0.0/12"),
        IPAddr.new("192.0.0.0/24"),
        IPAddr.new("192.168.0.0/16"),
        IPAddr.new("198.18.0.0/15"),
        IPAddr.new("224.0.0.0/4"),
        IPAddr.new("240.0.0.0/4")
      ].map(&:freeze).freeze
      IPV6_RESERVED = [
        IPAddr.new("::/128"),
        IPAddr.new("::1/128"),
        IPAddr.new("fc00::/7"),
        IPAddr.new("fe80::/10"),
        IPAddr.new("fec0::/10"),
        IPAddr.new("ff00::/8")
      ].map(&:freeze).freeze
      IPV4_MAPPED_PREFIX = IPAddr.new("::ffff:0:0/96").freeze
      IPV4_COMPATIBLE_PREFIX = IPAddr.new("::/96").freeze
      NAT64_PREFIX = IPAddr.new("64:ff9b::/96").freeze
      # 6to4 (RFC 3056): the IPv4 address occupies bits 16–47.
      SIXTOFOUR_PREFIX = IPAddr.new("2002::/16").freeze
      # Last label of an allowed output DNS name: a real TLD, not an IP part.
      DNS_TLD_LABEL = /\A[A-Za-z][A-Za-z0-9-]*\z/
      # Special-use DNS labels. Compared case-insensitively to the last label.
      # +home.arpa+ is a two-label suffix, not a single label.
      SPECIAL_USE_DNS_LABELS = %w[local internal localhost].freeze
      # FHIR R4 IssueType value set. Any other server-supplied code is named
      # "unknown" and is not copied into the error.
      ISSUE_TYPES = %w[
        invalid
        structure
        required
        value
        invariant
        security
        login
        unknown
        expired
        forbidden
        suppressed
        processing
        not-supported
        duplicate
        multiple-matches
        not-found
        deleted
        too-long
        code-invalid
        extension
        too-costly
        business-rule
        conflict
        transient
        lock-error
        no-store
        exception
        timeout
        incomplete
        throttled
        informational
      ].freeze
      # FHIR R4 resource type names from fhir_models. Frozen copies so a later
      # mutation of the gem list cannot widen or alter this allowlist.
      RESOURCE_TYPES = FHIR::RESOURCES.map { |type| type.dup.freeze }.freeze

      OBSERVATION_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
      # Rook::Crs::Terminology::LOINC and PREGNANCY_STATUS_LOINC, inlined so
      # ingest does not load the CRS engine; a test keeps them in lockstep.
      LOINC_SYSTEM = "http://loinc.org"
      PREGNANCY_STATUS_CODE = "82810-3"

      # The canonical data elements (Rook::SourceCoverage::ELEMENTS) each
      # resource type supplies (rook#158). Condition is keyed further by
      # :category, the code of its first category's first coding (whatever
      # its system), as the engine splits visit diagnoses from the problem
      # list. Observation is keyed further: :category by its
      # OBSERVATION_CATEGORY_SYSTEM code, and :code by [system, code] of its
      # first code coding, because the engine reads the pregnancy-status
      # Observation by that code whatever its category. An Observation
      # supplies the union of both. A type, category or code with no entry
      # supplies nothing. A vendor export is never the declared source of the
      # IHS registration elements, even when a Patient carries them.
      SUPPLIED_ELEMENTS = {
        "Patient" => [ "patient-demographics" ].freeze,
        "Encounter" => [ "encounters" ].freeze,
        "Condition" => {
          category: {
            "encounter-diagnosis" => [ "diagnoses" ].freeze,
            "problem-list-item" => [ "problem-list" ].freeze
          }.freeze
        }.freeze,
        "AllergyIntolerance" => [ "allergies" ].freeze,
        "Procedure" => [ "procedures" ].freeze,
        "Immunization" => [ "immunizations" ].freeze,
        "Observation" => {
          category: {
            "laboratory" => [ "lab-results" ].freeze,
            "vital-signs" => [ "vital-signs" ].freeze,
            "survey" => [ "screenings" ].freeze,
            "exam" => [ "screenings" ].freeze
          }.freeze,
          code: {
            [ LOINC_SYSTEM, PREGNANCY_STATUS_CODE ].freeze => [ "pregnancy-status" ].freeze
          }.freeze
        }.freeze
      }.freeze

      # The data elements of the resources present (resource Hashes as
      # Rook::Ingest.load returns them), per SUPPLIED_ELEMENTS, in
      # Rook::SourceCoverage::ELEMENTS order.
      def self.supplied_elements(resources)
        Rook::SourceCoverage.ordered(resources.flat_map { |resource| resource_elements(resource) })
      end

      def self.resource_elements(resource)
        type = resource["resourceType"]
        declared = SUPPLIED_ELEMENTS.fetch(type, [])
        case type
        when "Condition" then condition_category_elements(resource, declared.fetch(:category))
        when "Observation"
          observation_category_elements(resource, declared.fetch(:category)) +
            observation_code_elements(resource, declared.fetch(:code))
        else declared
        end
      end
      private_class_method :resource_elements

      def self.condition_category_elements(resource, table)
        categories = resource["category"]
        coding = first_coding(categories.is_a?(Array) ? categories.first : nil)
        coding ? table.fetch(coding["code"], []) : []
      end
      private_class_method :condition_category_elements

      def self.observation_category_elements(resource, table)
        categories = resource["category"]
        return [] unless categories.is_a?(Array)

        categories.flat_map do |category|
          codings(category).flat_map do |coding|
            next [] unless coding["system"] == OBSERVATION_CATEGORY_SYSTEM

            table.fetch(coding["code"], [])
          end
        end
      end
      private_class_method :observation_category_elements

      def self.observation_code_elements(resource, table)
        coding = first_coding(resource["code"])
        coding ? table.fetch([ coding["system"], coding["code"] ], []) : []
      end
      private_class_method :observation_code_elements

      # coding[0] of a CodeableConcept Hash when it is a Hash; nil otherwise.
      def self.first_coding(concept)
        codings = concept.is_a?(Hash) ? concept["coding"] : nil
        coding = codings.is_a?(Array) ? codings.first : nil
        coding.is_a?(Hash) ? coding : nil
      end
      private_class_method :first_coding

      # The Hash codings of a CodeableConcept Hash; [] for anything else.
      def self.codings(concept)
        codings = concept.is_a?(Hash) ? concept["coding"] : nil
        codings.is_a?(Array) ? codings.grep(Hash) : []
      end
      private_class_method :codings

      # Immutable outcome of one +run+. +loaded?+ is true only when +error+
      # is nil. On failure +resources+, +patient_count+, and
      # +transaction_time+ are nil. +supplied_elements+ is
      # BulkExport.supplied_elements of +resources+ when loaded, [] otherwise.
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

        def supplied_elements
          loaded? ? BulkExport.supplied_elements(resources) : []
        end
      end

      # Internal failure carrying a caller-safe message. Never raised past +run+.
      class ExportFailure < StandardError; end

      # Transport failure whose message is the original exception class only.
      class TransportError < StandardError; end

      # Total seconds waited in one +run+, against +max_wait+. A new budget is
      # made per run, so a BulkExport run again starts from zero.
      class WaitBudget
        def initialize(limit)
          @limit = limit
          @spent = 0
        end

        def allows?(seconds)
          @spent + seconds <= @limit
        end

        def spend(seconds)
          @spent += seconds
        end
      end

      def initialize(base_url:, group_id:, source:, token_provider:,
        transport: HttpTransport.new, sleeper: Kernel.method(:sleep),
        logger: nil, max_wait: DEFAULT_MAX_WAIT, clock: -> { Time.now }, types: DEFAULT_TYPES)
        @base_url = normalize_base_url(base_url)
        @origin = origin_of(URI.parse(@base_url))
        @group_id = validate_group_id(group_id)
        @source = validate_source(source)
        @token_provider = validate_token_provider(token_provider)
        @transport = transport
        @sleeper = sleeper
        @logger = logger
        @max_wait = validate_max_wait(max_wait)
        @clock = validate_clock(clock)
        @types = validate_types(types)
      end

      def run(since: nil)
        validate_since!(since)
        since = since.nil? ? nil : since.dup.freeze
        token = nil
        begin
          token = fetch_token
          execute(since, token)
        rescue ExportFailure => e
          failure_result(e.message, since, token)
        rescue TransportError => e
          failure_result("transport failed: #{e.message}", since, token)
        rescue StandardError => e
          failure_result("export failed: #{e.class}", since, token)
        end
      end

      # Net::HTTP transport used only when the caller does not inject one.
      # Sets open and read timeouts, leaves TLS verification at the library
      # default, does not follow redirects, and does not retry. Passes
      # +uri.hostname+ (IPv6 without brackets) to Net::HTTP. Returns +status+
      # (Integer), +headers+ (lower-cased String keys), and +body+ (String).
      # A 3xx is returned as a failure status; it is not requested again.
      class HttpTransport
        OPEN_TIMEOUT = 60
        READ_TIMEOUT = 60

        Response = Struct.new(:status, :headers, :body, keyword_init: true)

        def call(method:, url:, headers:)
          raise ArgumentError, "unsupported HTTP method" unless method.to_s.upcase == "GET"

          uri = URI.parse(url)
          Net::HTTP.start(
            uri.hostname,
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

      def execute(since, token)
        budget = WaitBudget.new(@max_wait)
        status_url = request_kickoff(token, since, budget)
        manifest = poll_status(status_url, token, since, budget)
        resources = download_all(manifest, token)
        commit(resources, manifest.fetch(:transaction_time), since)
      end

      def fetch_token
        token = @token_provider.call
      rescue StandardError => e
        fail!("token provider failed: #{e.class}")
      else
        fail!("token provider returned no token") unless usable_token?(token)
        token.dup.freeze
      end

      def usable_token?(token)
        token.is_a?(String) && !token.strip.empty? && !token.match?(TOKEN_BREAK)
      end

      def request_kickoff(token, since, budget)
        response = get_when_not_busy(kickoff_url(since), kickoff_headers(token), budget)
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

      def kickoff_url(since)
        params = [ [ "_outputFormat", NDJSON_MEDIA ], [ "_type", @types.join(",") ] ]
        params << [ "_since", since ] if since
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

      def poll_status(status_url, token, since, budget)
        loop do
          response = get_when_not_busy(status_url, status_headers(token), budget)
          case response.status
          when 200
            return accept_manifest(response.body, since)
          when 202
            seconds = retry_after_seconds(response.headers)
            wait_within_budget(budget, seconds, "bulk export: export in progress, waiting #{seconds}s")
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

      # Send the same request, with the same headers, until the answer is not
      # 429 or 503. A busy answer's body is ignored; its Retry-After delay is
      # waited within the run's budget.
      def get_when_not_busy(url, headers, budget)
        loop do
          response = get(url, headers)
          return response unless BUSY_STATUSES.include?(response.status)

          seconds = retry_after_seconds(response.headers)
          wait_within_budget(budget, seconds, "bulk export: server busy (#{response.status}), waiting #{seconds}s")
        end
      end

      # Checked before sleeping, so a large delay never starts.
      def wait_within_budget(budget, seconds, message)
        fail!("timed out waiting for the export") unless budget.allows?(seconds)

        log(message)
        wait(seconds)
        budget.spend(seconds)
      end

      def retry_after_seconds(headers)
        raw = header(headers, "retry-after")
        return DEFAULT_RETRY_AFTER if raw.nil?

        text = raw.strip
        return at_least_min_retry(Integer(text, 10)) if text.match?(/\A-?\d+\z/)

        date = http_date(text)
        return DEFAULT_RETRY_AFTER if date.nil?

        at_least_min_retry((date.to_r - current_time.to_r).ceil)
      end

      def http_date(text)
        Time.httpdate(text)
      rescue ArgumentError
        nil
      end

      def at_least_min_retry(seconds)
        seconds < MIN_RETRY_AFTER ? MIN_RETRY_AFTER : seconds
      end

      def wait(seconds)
        @sleeper.call(seconds)
      rescue StandardError => e
        fail!("wait failed: #{e.class}")
      end

      def accept_manifest(body, since)
        manifest = parse_json_object(body)
        fail!("manifest is malformed") unless manifest
        reject_operation_outcome!(manifest)

        transaction_time = manifest["transactionTime"]
        fail!("manifest transactionTime is invalid") unless fhir_instant?(transaction_time)
        reject_transaction_time_bounds!(transaction_time, since)

        requires_access_token = manifest["requiresAccessToken"]
        unless requires_access_token == true || requires_access_token == false
          fail!("manifest requiresAccessToken is invalid")
        end

        reject_manifest_errors!(manifest)
        reject_manifest_deleted!(manifest)
        {
          transaction_time: transaction_time,
          requires_access_token: requires_access_token,
          files: output_files(manifest)
        }
      end

      # Incremental exports must not move backward, and a manifest must not
      # claim a transactionTime more than +MAX_FUTURE_SKEW+ seconds after the
      # clock. Both instants are FHIR instants here; compare the moments, not
      # the strings, so offsets agree.
      def reject_transaction_time_bounds!(transaction_time, since)
        parsed = parse_export_instant(transaction_time)
        since_time = since.nil? ? nil : parse_export_instant(since)
        fail!("manifest transactionTime is before since") if since_time && parsed < since_time
        fail!("manifest transactionTime is in the future") if parsed > current_time + MAX_FUTURE_SKEW
      end

      def parse_export_instant(value)
        Time.iso8601(value)
      rescue ArgumentError
        fail!("manifest transactionTime is invalid")
      end

      # A raising clock is reported by class only. A non-Time return is too,
      # so the value itself is never interpolated into the error.
      def current_time
        now = @clock.call
      rescue StandardError => e
        fail!("clock failed: #{e.class}")
      else
        fail!("clock failed: #{now.class}") unless now.is_a?(Time)
        now
      end

      # A 200 poll body can be an OperationOutcome rather than a manifest.
      # Name its issue codes and do not read the rest of the document.
      def reject_operation_outcome!(manifest)
        return unless manifest["resourceType"] == "OperationOutcome"

        codes = named_issue_codes(manifest)
        fail!(codes ? "operation outcome: #{codes.join(", ")}" : "status poll failed")
      end

      def reject_manifest_errors!(manifest)
        fail!("manifest error is missing") unless manifest.key?("error")

        errors = manifest["error"]
        fail!("manifest error is invalid") unless errors.is_a?(Array)
        fail!("manifest reported errors") unless errors.empty?
      end

      def reject_manifest_deleted!(manifest)
        return unless manifest.key?("deleted")

        deleted = manifest["deleted"]
        fail!("manifest deleted is invalid") unless deleted.is_a?(Array)
        return if deleted.empty?

        fail!("manifest lists deleted resources, which this slice does not apply")
      end

      def output_files(manifest)
        output = manifest["output"]
        fail!("manifest output is invalid") unless output.is_a?(Array)

        output.each_with_index.map { |entry, index| output_file(entry, index + 1) }
      end

      def output_file(entry, index)
        fail!("output #{index} is invalid") unless entry.is_a?(Hash)

        type = entry["type"]
        fail!("output #{index} type is invalid") unless resource_type?(type)
        fail!("output #{index} (#{type}) is an error file") if type == "OperationOutcome"
        fail!("output #{index} (#{type}) was not requested") unless @types.include?(type)

        url = entry["url"]
        fail!("output #{index} (#{type}) url is invalid") unless url.is_a?(String) && http_url?(url)

        {
          index: index,
          type: type,
          url: url,
          count: output_count(entry, index, type)
        }
      end

      def resource_type?(type)
        type.is_a?(String) && RESOURCE_TYPES.include?(type)
      end

      def valid_resource_id?(id)
        id.is_a?(String) && !id.empty?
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
        fail!("#{label} url is not allowed") unless output_url_allowed?(file[:url])
        if requires_access_token && !same_origin?(file[:url])
          fail!("#{label} is outside the export origin")
        end

        response = get(file[:url], download_headers(token, requires_access_token))
        fail!(download_error(label, response)) unless response.status == 200

        length = content_length(response.headers)
        if length == :absent && file[:count].nil?
          fail!("#{label} completeness cannot be verified")
        end
        fail!("#{label} is malformed") unless response.body.is_a?(String)
        verify_length!(label, response.body, length)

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

      def verify_length!(label, body, length)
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
        fail!("#{label} is malformed") unless valid_resource_id?(resource["id"])
        resource
      rescue JSON::ParserError, EncodingError
        fail!("#{label} is malformed")
      end

      def commit(resources, transaction_time, since)
        if since.nil? && resources.none? { |resource| resource["resourceType"] == "Patient" }
          fail!("export returned no patients")
        end

        begin
          loaded = Rook::Ingest.load(ResourceFeed.new(resources: resources, source: @source))
          success_result(loaded, transaction_time, since)
        rescue DuplicateResourceError
          fail!("load rejected the export: duplicate resource")
        rescue MalformedResourceError
          fail!("load rejected the export: malformed resource")
        rescue DuplicateSourceError
          fail!("load rejected the export: duplicate source")
        rescue StandardError => e
          fail!("load rejected the export: #{e.class}")
        end
      end

      def success_result(resources, transaction_time, since)
        patient_count = resources.count { |resource| resource["resourceType"] == "Patient" }
        Result.new(
          resources: resources,
          patient_count: patient_count,
          transaction_time: transaction_time,
          error: nil,
          report: "loaded #{patient_count} patients",
          provenance: provenance(:loaded, transaction_time, since)
        )
      end

      def failure_result(message, since, token)
        message = redact_failure_message(message, token)
        log("bulk export: could not read: #{message}")
        Result.new(
          resources: nil,
          patient_count: nil,
          transaction_time: nil,
          error: message,
          report: "could not read: #{message}",
          provenance: provenance(:could_not_read, nil, since)
        )
      end

      # The run's token is server-side credential material. A failure reason
      # that contains it is discarded whole, before it is stored, logged, or
      # reported.
      def redact_failure_message(message, token)
        if token.is_a?(String) && !token.empty? && message.include?(token)
          "export failed"
        else
          message
        end
      end

      def provenance(status, transaction_time, since)
        {
          source_id: frozen_copy(@source.id),
          group_id: frozen_copy(@group_id),
          since: frozen_copy(since),
          transaction_time: frozen_copy(transaction_time),
          types: @types,
          status: status
        }.freeze
      end

      def frozen_copy(value)
        value.is_a?(String) ? value.dup.freeze : value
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
      rescue StandardError
        nil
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
        raise ArgumentError, "group_id must be one path segment" if text == "." || text == ".."

        text.dup.freeze
      end

      def validate_token_provider(token_provider)
        unless token_provider.respond_to?(:call)
          raise ArgumentError, "token_provider must respond to call"
        end

        token_provider
      end

      def validate_types(types)
        unless types.is_a?(Array) && !types.empty? && types.all? { |type| requestable_type?(type) }
          raise ArgumentError, "types must be a non-empty Array of FHIR resource type names"
        end
        raise ArgumentError, "types must not repeat a type" unless types.uniq.length == types.length
        raise ArgumentError, "types must include Patient" unless types.include?("Patient")

        types.map { |type| type.dup.freeze }.freeze
      end

      def requestable_type?(type)
        resource_type?(type) && type != "OperationOutcome"
      end

      def validate_clock(clock)
        raise ArgumentError, "clock must respond to call" unless clock.respond_to?(:call)

        clock
      end

      def validate_max_wait(max_wait)
        if real_number?(max_wait) && max_wait.finite? && max_wait >= 0
          return max_wait
        end

        raise ArgumentError, "max_wait must be a finite non-negative number"
      end

      def real_number?(value)
        value.is_a?(Integer) || value.is_a?(Float) || value.is_a?(Rational)
      end

      def validate_since!(since)
        return if since.nil?
        return if fhir_instant?(since)

        raise ArgumentError, "since must be a FHIR instant"
      end

      def normalize_base_url(base_url)
        uri = URI.parse(base_url.to_s)
        unless http_base?(uri)
          raise ArgumentError, "base_url must be an http(s) URL"
        end
        unless https_or_loopback?(uri)
          raise ArgumentError, "base_url must be https"
        end

        "#{origin_of(uri)}#{uri.path.to_s.sub(%r{/\z}, "")}"
      rescue URI::InvalidURIError
        raise ArgumentError, "base_url must be an http(s) URL"
      end

      def http_base?(uri)
        uri.is_a?(URI::HTTP) && !uri.host.to_s.empty? && !uri.userinfo && !uri.query && !uri.fragment
      end

      def https_or_loopback?(uri)
        scheme = uri.scheme.to_s.downcase
        return true if scheme == "https"
        return false unless scheme == "http"

        loopback_host?(uri.hostname)
      end

      # Http only when the base is loopback. Same-origin outputs are trusted
      # whatever the host. Other origins must pass +restricted_output_host?+.
      def output_url_allowed?(url)
        uri = URI.parse(url)
        return false unless uri.is_a?(URI::HTTP) && !uri.host.to_s.empty?
        return false unless output_scheme_allowed?(uri)
        return true if origin_of(uri) == @origin

        !restricted_output_host?(uri.hostname)
      rescue URI::Error
        false
      end

      def output_scheme_allowed?(uri)
        scheme = uri.scheme.to_s.downcase
        scheme == "https" || (scheme == "http" && loopback_base?)
      end

      def loopback_base?
        loopback_host?(URI.parse(@base_url).hostname)
      end

      # True unless +host+ is an allowed canonical IP literal or DNS name.
      # Names are not resolved; see the class comment.
      def restricted_output_host?(host)
        name = ipv6_unbracketed(host.to_s)
        return true if name.empty?

        address = canonical_ip_address(name)
        return reserved_ip?(address) if address

        !allowed_output_dns_name?(name)
      end

      def ipv6_unbracketed(host)
        return host unless host.start_with?("[") && host.end_with?("]")

        host[1..-2].to_s
      end

      def canonical_ip_address(host)
        IPAddr.new(host)
      rescue IPAddr::Error
        nil
      end

      def reserved_ip?(address)
        embedded = embedded_ipv4(address)
        return ipv4_reserved?(embedded) if embedded

        ranges = address.ipv4? ? IPV4_RESERVED : IPV6_RESERVED
        ranges.any? { |range| range.include?(address) }
      end

      # IPv4 carried inside an IPv6 literal, or nil. Mapped, compatible, and
      # NAT64 addresses store it in the low 32 bits. 6to4 stores it in bits
      # 16–47 (a right shift of 80).
      def embedded_ipv4(address)
        return nil unless address.ipv6?

        if ipv4_in_low_bits?(address)
          ipv4_from_u32(address.to_i & 0xffffffff)
        elsif SIXTOFOUR_PREFIX.include?(address)
          ipv4_from_u32((address.to_i >> 80) & 0xffffffff)
        end
      end

      def ipv4_in_low_bits?(address)
        IPV4_MAPPED_PREFIX.include?(address) ||
          IPV4_COMPATIBLE_PREFIX.include?(address) ||
          NAT64_PREFIX.include?(address)
      end

      def ipv4_from_u32(value)
        octets = [
          (value >> 24) & 0xff,
          (value >> 16) & 0xff,
          (value >> 8) & 0xff,
          value & 0xff
        ]
        IPAddr.new(octets.join("."))
      end

      def ipv4_reserved?(address)
        IPV4_RESERVED.any? { |range| range.include?(address) }
      end

      def allowed_output_dns_name?(name)
        labels = dns_labels(name)
        return false if labels.empty? || labels.any?(&:empty?)

        labels.last.match?(DNS_TLD_LABEL) && !special_use_dns?(labels)
      end

      def dns_labels(name)
        name.delete_suffix(".").split(".", -1)
      end

      def special_use_dns?(labels)
        last = labels.last
        return true if SPECIAL_USE_DNS_LABELS.any? { |label| last.casecmp?(label) }
        return false if labels.length < 2

        labels[-2].casecmp?("home") && labels[-1].casecmp?("arpa")
      end

      def loopback_host?(host)
        name = host.to_s
        return false if name.empty?
        return true if name.casecmp("localhost").zero?

        IPAddr.new(name).loopback?
      rescue IPAddr::Error
        false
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

      # Parse +reference+ on its own. It must already be an absolute http(s)
      # URL with a host. A relative reference is rejected and is not joined
      # to +base_url+.
      def resolve_reference(reference)
        resolved = URI.parse(reference)
        return nil unless resolved.is_a?(URI::HTTP) && resolved.absolute? && !resolved.host.to_s.empty?

        resolved.to_s
      rescue URI::Error
        nil
      end

      def escape_path_segment(value)
        URI.encode_www_form_component(value).gsub("+", "%20")
      end

      # A FHIR instant: full date, seconds, a timezone, and at most 9
      # fractional digits. Time.iso8601 accepts dates that roll over
      # (31 February), timestamps with no timezone, and longer fractions, so
      # the shape is checked and the calendar fields must round-trip.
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
        return nil unless parsed.is_a?(Hash) && parsed["resourceType"] == "OperationOutcome"

        named_issue_codes(parsed)
      end

      def named_issue_codes(parsed)
        issues = parsed["issue"]
        return nil unless issues.is_a?(Array)

        codes = []
        issues.each do |issue|
          code = normalized_issue_code(issue)
          next if code.nil? || codes.include?(code)

          codes << code
          break if codes.length >= MAX_NAMED_ISSUE_CODES
        end
        codes.empty? ? nil : codes
      end

      def normalized_issue_code(issue)
        return nil unless issue.is_a?(Hash) && issue.key?("code")

        code = issue["code"]
        return "unknown" unless code.is_a?(String)

        ISSUE_TYPES.include?(code) ? code : "unknown"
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
