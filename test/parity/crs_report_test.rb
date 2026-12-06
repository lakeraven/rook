# frozen_string_literal: true

require "test_helper"
require "json"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_report"

class CrsReportTest < Minitest::Test
  include ParityHarness::RpcDoubles

  REPORT = ParityHarness::CrsReport
  REPORT_ERROR = ParityHarness::CrsReport::Error
  OUTPUT_ERROR = ParityHarness::CrsReport::OutputError
  BQI_OK_REPLY = "7\u0000I00010RESULT^T01024MSG^I00010CTXIEN\u001E1^^3472\u001E"
  SUPPORT_DIR = File.expand_path("../../features/parity/support", __dir__)
  FIXTURE = File.expand_path("fixtures/crs_npl_glycemic_control.txt", __dir__)

  GLYCEMIC_DESCRIPTIONS = {
    2 => "List of diabetic patients with a documented A1c.",
    3 => "List of diabetic patients without a documented A1c.",
    4 => "List of diabetic patients with poor Glycemic control (A1c than (>) 9)."
  }.freeze

  M_SIGNS = [ /yottadb/i, /\^DIE\b/, /\^DIC\b/, /\^DIQ\b/, /\^XLFDT/, /\^BGPXDU/, /IO\.popen/, /\bHALT\b/, /ydb_gbldir/ ].freeze

  def fixture_lines = File.readlines(FIXTURE, chomp: true)

  def parse(lines, measures: REPORT::MEASURES, descriptions: GLYCEMIC_DESCRIPTIONS)
    REPORT.parse(lines, measures: measures, descriptions: descriptions)
  end

  # -- parse: fixture -----------------------------------------------------------

  def test_parse_fixture_puts_the_patient_in_the_denominator_not_the_poor_control_numerator
    result = parse(fixture_lines)
    measure = result.fetch("Diabetes: Glycemic Control")

    assert_includes measure.fetch("denominator"), "990060"
    assert_equal [], measure.dig("numerator", "Poor Glycemic Control (GPRA)")
    assert_equal({}, measure.fetch("exclusion"))

    patient = measure.dig("patients", "990060")
    assert_equal "ZZROOKPARITY,PG", patient.fetch("name")
    assert_equal %w[UPDM AD AAD], patient.fetch("denominators")

    assert_equal result, JSON.parse(JSON.generate(result))
  end

  def test_parse_puts_the_patient_in_the_numerator_when_the_fixture_shows_poor_control
    lines = fixture_lines
    start = lines.index { |l| l.include?("poor Glycemic control") }
    total_idx = lines.index.with_index { |l, i| i > start && l.start_with?("Total # of patients on list: 0") }
    lines[total_idx] = "ZZROOKPARITY,PG         990060 SYNTHVLG      F   54  03/03/70 09/10/25  09/10/25"
    lines.insert(total_idx + 1, "UPDM,AD,AAD")

    result = parse(lines)
    numerators = result.dig("Diabetes: Glycemic Control", "numerator", "Poor Glycemic Control (GPRA)")

    assert_equal [ "990060" ], numerators
  end

  def test_parse_omits_a_denominator_list_patient_whose_evidence_lacks_the_denominator_code
    lines = fixture_lines
    header = "List of diabetic patients without a documented A1c."
    start_idx = lines.index { |l| l.start_with?(header) }
    evidence_idx = lines.index.with_index { |l, i| i > start_idx && l.strip == "UPDM,AD,AAD" }
    lines[evidence_idx] = "AD,AAD"

    result = parse(lines)

    refute_includes result.dig("Diabetes: Glycemic Control", "denominator"), "990060"
  end

  # -- parse: OutputError -------------------------------------------------------

  def test_parse_raises_on_empty_lines
    error = assert_raises(OUTPUT_ERROR) { parse([]) }
    assert_includes error.message, "Diabetes: Glycemic Control"
  end

  def test_parse_raises_when_a_requested_list_description_is_missing
    error = assert_raises(OUTPUT_ERROR) { parse(lines_without_poor_control_section(fixture_lines)) }
    assert_includes error.message, "Diabetes: Glycemic Control"
  end

  def test_parse_raises_when_a_list_section_has_no_patients_and_no_explicit_zero
    lines = fixture_lines
    header = "List of diabetic patients without a documented A1c."
    start_idx = lines.index { |l| l.start_with?(header) }
    patient_idx = lines.index.with_index { |l, i| i > start_idx && l.include?("990060") }
    lines.slice!(patient_idx, 2)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
  end

  def test_parse_raises_when_a_description_appears_more_than_once
    lines = fixture_lines
    header = lines.find { |l| l.start_with?("List of diabetic patients without a documented A1c.") }
    insert_at = lines.index(header)
    lines.insert(insert_at, header)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
  end

  def test_parse_raises_when_a_patient_line_has_no_evidence_line
    lines = fixture_lines
    drop = lines.index.with_index { |l, i| l.strip == "UPDM,AD,AAD" && lines[i - 1].include?("990060") }
    lines.delete_at(drop)

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
  end

  def test_parse_raises_when_a_line_carries_a_mumps_error
    lines = fixture_lines + [ "MUMPS error at BGPGUTL+42" ]

    error = assert_raises(OUTPUT_ERROR) { parse(lines) }
    assert_includes error.message, "Diabetes: Glycemic Control"
  end

  # -- run: RPC errors and validation -------------------------------------------

  def test_run_re_raises_crs_errors_as_crs_report_error
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    [
      [ RpmsRpc::Crs::ServerError, :report_output, ->(*) { raise RpmsRpc::Crs::ServerError, "server blew up" } ],
      [ RpmsRpc::Crs::QueueRefusedError, :queue, ->(*) { raise RpmsRpc::Crs::QueueRefusedError, "queue refused" } ],
      [ RpmsRpc::Crs::TimeoutError, :wait, ->(*) { raise RpmsRpc::Crs::TimeoutError, "timed out" } ]
    ].each do |error_class, stub_key, stub_body|
      twin = FakeTwin.new
      report = REPORT.new(twin)
      stubs = { stub_key => stub_body }

      raised = assert_raises(REPORT::Error) do
        with_run_stubs(twin, **stubs) { report.run(period: period) }
      end
      assert_kind_of error_class, raised.cause
    end
  end

  def test_run_raises_not_configured_without_site_parameters_for_the_operator_division
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    assert_raises(REPORT::NotConfigured) do
      with_run_stubs(twin, site_parameters: []) { report.run(period: period) }
    end
  end

  def test_run_requires_a_one_year_period
    twin = FakeTwin.new
    report = REPORT.new(twin)

    assert_raises(ArgumentError) { report.run(period: Date.new(2025, 1, 1)..Date.new(2025, 6, 30)) }
  end

  def test_run_queues_glycemic_control_lists_as_the_operator
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    twin = FakeTwin.new
    queued = nil
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)
    report = REPORT.new(twin)

    with_run_stubs(twin, queue: lambda { |**kwargs|
      queued = kwargs
      { report_ien: 42, raw: "" }
    }) do
      report.run(period: period)
    end

    refute_nil queued, "queue_patient_lists must be called"
    assert_equal [ 4, 2, 3 ].sort, queued.fetch(:lists).fetch(3).sort
    assert_equal Date.new(2025, 12, 31), queued.dig(:period, :ends)
  end

  def test_run_calls_crs_apis_as_the_operator
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    with_run_stubs(twin) { report.run(period: period) }

    %i[site_parameters queue_patient_lists wait_for_report report_output].each do |api|
      assert_operator_persona(twin, api)
    end
  end

  def test_run_raises_output_error_when_report_output_is_empty
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    assert_raises(OUTPUT_ERROR) do
      with_run_stubs(twin, report_output: ->(*) { [] }) { report.run(period: period) }
    end
  end

  def test_run_parsed_result_matches_parse_of_fixture_descriptions
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    result = with_run_stubs(twin) { report.run(period: period) }
    expected = parse(fixture_lines)

    assert_equal expected, result
  end

  def test_run_raises_when_list_description_lookup_returns_nil
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    error = assert_raises(REPORT_ERROR) do
      with_run_stubs(twin, gets: ->(*) { nil }) { report.run(period: period) }
    end
    assert_match(/\b4\b/, error.message)
  end

  def test_run_raises_when_list_description_lookup_reports_error
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    error = assert_raises(REPORT_ERROR) do
      with_run_stubs(twin, gets: ->(*) { { fields: {}, error: true, malformed: false } }) { report.run(period: period) }
    end
    assert_match(/\b2\b|\b3\b|\b4\b/, error.message)
  end

  def test_run_raises_when_list_description_has_no_1101_text
    twin = FakeTwin.new
    report = REPORT.new(twin)
    period = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

    error = assert_raises(REPORT_ERROR) do
      with_run_stubs(twin, gets: lambda { |*, **|
        { fields: { "1101" => { text: [] } }, error: false, malformed: false }
      }) { report.run(period: period) }
    end
    assert_match(/\b2\b|\b3\b|\b4\b/, error.message)
  end

  # -- hrn -----------------------------------------------------------------------

  def test_hrn_returns_hrn_at_the_operator_division
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    report = REPORT.new(twin)
    dfn = 101

    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "5", pieces: [ "5", "111" ] }, { ien: "2", pieces: [ "2", "990060" ] } ]
    end

    RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
      assert_equal "990060", report.hrn(dfn)
    end

    call = twin.calls_to(:list_all).first
    assert_equal :operator, call.persona
    assert_equal "9000001.41", call.kwargs.fetch(:file)
    assert_equal ",#{dfn},", call.kwargs.fetch(:iens)
  end

  def test_hrn_raises_when_the_operator_division_has_no_facility_entry
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    report = REPORT.new(twin)

    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "5", pieces: [ "5", "111" ] } ]
    end

    assert_raises(REPORT_ERROR) do
      RpmsRpc::DdrFileman.stub(:list_all, list_stub) { report.hrn(101) }
    end
  end

  # -- ensure_site! --------------------------------------------------------------

  def test_ensure_site_returns_existing_taxonomy_without_operator_writes
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/taxonomy"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    taxonomy = { ien: 88, name: "ZZROOK PARITY COMMUNITIES" }
    members_payload = {
      name: taxonomy.fetch(:name),
      kind: :code,
      file: "9999999.05",
      members: [ { low: "EXAMPLE TOWN", high: "", code_system: nil } ]
    }

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: taxonomy } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      members_payload
    end

    RpmsRpc::Crs.stub(:site_parameters, site_stub) do
      RpmsRpc::Taxonomy.stub(:members, members_stub) do
        assert_equal taxonomy, report.ensure_site!(community: "EXAMPLE TOWN")
      end
    end
    assert_empty recorder.writes
    call = twin.calls_to(:taxonomy_members).first
    refute_nil call
    assert_equal :operator, call.persona
    assert_equal taxonomy.fetch(:name), call.args.first
  end

  def test_ensure_site_raises_not_configured_when_existing_taxonomy_lacks_community
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/taxonomy"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    taxonomy = { ien: 88, name: "ZZROOK PARITY COMMUNITIES" }
    members_payload = {
      name: taxonomy.fetch(:name),
      kind: :code,
      file: "9999999.05",
      members: [ { low: "OTHER TOWN", high: "", code_system: nil } ]
    }

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: taxonomy } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      members_payload
    end

    error = assert_raises(REPORT::NotConfigured) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::Taxonomy.stub(:members, members_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
    assert_includes error.message, taxonomy.fetch(:name)
    assert_includes error.message, "EXAMPLE TOWN"
    assert_empty recorder.writes
  end

  def test_ensure_site_raises_when_existing_taxonomy_members_lookup_fails
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/taxonomy"

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    taxonomy = { ien: 88, name: "ZZROOK PARITY COMMUNITIES" }

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      [ { location: { ien: DIVISION.fetch(:ien) }, community_taxonomy: taxonomy } ]
    end
    members_stub = lambda do |name|
      twin.record(:taxonomy_members, [ name ], {})
      raise RpmsRpc::Taxonomy::NotFoundError, "no taxonomy is named #{name.inspect}"
    end

    assert_raises(REPORT_ERROR) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::Taxonomy.stub(:members, members_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
    assert_empty recorder.writes
  end

  def test_ensure_site_creates_taxonomy_and_parameters_when_the_division_has_none
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    reads = 0
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      reads += 1
      reads == 1 ? [] : [ { location: { ien: DIVISION.fetch(:ien) },
                          community_taxonomy: { ien: 3472, name: "ZZROOK PARITY COMMUNITIES" } } ]
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end

    RpmsRpc::Crs.stub(:site_parameters, site_stub) do
      RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
        result = report.ensure_site!(community: "EXAMPLE TOWN")
        assert_equal({ ien: 3472, name: "ZZROOK PARITY COMMUNITIES" }, result)
      end
    end

    assert_equal 2, recorder.writes.size
    assert_includes recorder.writes[0].flatten.join, "BQI UPDATE COMM TAXONOMY"
    assert_includes recorder.writes[0].flatten.join, "AMQQTNAR=ZZROOK PARITY COMMUNITIES"
    assert_equal "BQIRPC", recorder.contexts[0]
    assert_includes recorder.writes[1].flatten.join, "BGPG 25 SAVE SITE PARAMETERS"
    assert_includes recorder.writes[1].flatten.join, "2|3472|2|N"
    assert_equal "BGPGRPC", recorder.contexts[1]
  end

  def test_ensure_site_raises_not_configured_when_read_back_has_no_division_entry
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      []
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end

    assert_raises(REPORT::NotConfigured) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
  end

  def test_ensure_site_raises_when_bqi_result_is_not_success
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    attach_operator_rpc_recorder(twin, bqi_reply: "7\u0000I00010RESULT^T010240MSG^\u001E")
    report = REPORT.new(twin)

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      []
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "12", pieces: [ "EXAMPLE TOWN" ] } ]
    end

    assert_raises(REPORT_ERROR) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
  end

  def test_ensure_site_raises_for_unknown_community_before_any_write
    ParityHarness::RpcDoubles.rpms_rpc!

    twin = FakeTwin.new
    recorder = attach_operator_rpc_recorder(twin)
    report = REPORT.new(twin)
    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      []
    end
    list_stub = lambda do |*_, **kwargs|
      twin.record(:list_all, [], kwargs)
      [ { ien: "13", pieces: [ "OTHER TOWN" ] } ]
    end

    assert_raises(REPORT_ERROR) do
      RpmsRpc::Crs.stub(:site_parameters, site_stub) do
        RpmsRpc::DdrFileman.stub(:list_all, list_stub) do
          report.ensure_site!(community: "EXAMPLE TOWN")
        end
      end
    end
    assert_empty recorder.writes
  end

  # -- harness lint --------------------------------------------------------------

  def test_crs_report_support_carries_no_direct_mode_m
    path = File.join(SUPPORT_DIR, "crs_report.rb")
    source = File.read(path).gsub(/^\s*#.*$/, "")
    M_SIGNS.each do |sign|
      refute_match sign, source, "crs_report.rb carries direct-mode M (#{sign.source})"
    end
  end

  private

  def lines_without_poor_control_section(lines)
    out = lines.dup
    start_idx = out.index { |l| l.include?("poor Glycemic control") }
    return out if start_idx.nil?

    end_idx = out.index.with_index { |l, i| i > start_idx && l.start_with?("Total # of patients on list: 0") }
    out.slice!(start_idx..end_idx)
    out
  end

  def assert_operator_persona(twin, api)
    calls = twin.calls_to(api)
    refute_empty calls, "#{api} must be called"
    calls.each { |c| assert_equal :operator, c.persona, "#{api} must run as :operator" }
  end

  OperatorRpcRecorder = Struct.new(:writes, :contexts, keyword_init: true)

  def attach_operator_rpc_recorder(twin, bqi_reply: BQI_OK_REPLY)
    writes = []
    contexts = []
    twin.operator_cia.define_singleton_method(:call_rpc_global_array) do |*a|
      writes << a
      bqi_reply
    end
    twin.operator_cia.define_singleton_method(:with_context) do |ctx, &blk|
      contexts << ctx
      blk.call
    end
    OperatorRpcRecorder.new(writes: writes, contexts: contexts)
  end

  def with_run_stubs(twin, site_parameters: nil, queue: nil, wait: nil, report_output: nil, gets: nil)
    ParityHarness::RpcDoubles.rpms_rpc!
    require "rpms_rpc/api/crs"

    site_parameters ||= [
      { location: { ien: DIVISION.fetch(:ien) },
        community_taxonomy: { ien: 7, name: "ZZROOK PARITY COMMUNITIES" } }
    ]
    queue ||= ->(**) { { report_ien: 1, raw: "" } }
    wait ||= ->(*) { { status: RpmsRpc::Crs::COMPLETED } }
    report_output ||= ->(*) { fixture_lines }

    site_stub = lambda do |*_, **|
      twin.record(:site_parameters, [], {})
      site_parameters
    end

    queue_stub = lambda do |*_, **kwargs|
      twin.record(:queue_patient_lists, [], kwargs)
      queue.call(**kwargs)
    end

    wait_stub = lambda do |*args, **kwargs|
      twin.record(:wait_for_report, args, kwargs)
      wait.call(*args, **kwargs)
    end

    output_stub = lambda do |*args, **kwargs|
      twin.record(:report_output, args, kwargs)
      report_output.call(*args, **kwargs)
    end

    default_gets = lambda do |*, **kwargs|
      twin.record(:gets_entry, [], kwargs)
      ien = kwargs.fetch(:iens).to_s.delete_suffix(",").to_i
      text = GLYCEMIC_DESCRIPTIONS.fetch(ien) { raise "unexpected list ien #{ien}" }
      { fields: { "1101" => { internal: text, external: text, text: [ text ] } }, error: false, malformed: false }
    end
    gets_stub = if gets
      lambda do |*args, **kwargs|
        twin.record(:gets_entry, [], kwargs)
        gets.call(*args, **kwargs)
      end
    else
      default_gets
    end

    RpmsRpc::Crs.stub(:site_parameters, site_stub) do
      RpmsRpc::Crs.stub(:queue_patient_lists, queue_stub) do
        RpmsRpc::Crs.stub(:wait_for_report, wait_stub) do
          RpmsRpc::Crs.stub(:report_output, output_stub) do
            RpmsRpc::DdrFileman.stub(:gets_entry, gets_stub) do
              yield
            end
          end
        end
      end
    end
  end
end
