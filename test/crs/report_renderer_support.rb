# frozen_string_literal: true

require "cgi/escape"
require "json"
require "date"
require "fileutils"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"

module CrsReportRendererTestSupport
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  COMMITTED_TABLE = File.expand_path("../../features/parity/report/parity_table.json", __dir__).freeze
  NO_A1C_HEADING = "Diabetic patients without a documented A1c"
  DEP12_TITLE = "Depression Screening (12-17)"
  DEP18_TITLE = "Depression Screening (18+)"
  CONTROL_LABEL = "Controlling High Blood Pressure"
  CONTROL_TITLE = "Controlling High Blood Pressure — Million Hearts"
  DEP18_LABEL = "Depression Screening 18+"

  def renderer_constants
    require "rook/crs/report_renderer"
    Rook::Crs::ReportRenderer
  end

  def report_renderer_available?
    return @report_renderer_available if defined?(@report_renderer_available)

    @report_renderer_available = begin
      require "rook/crs/report_renderer"
      true
    rescue LoadError
      false
    end
  end

  def banner
    "Synthetic data. Targets CRS 26.0. Logic for 5 measures is encoded from the previous " \
      "CRS release's specification and not yet updated for 26.0. Compared with a CRS 26.0 recording on " \
      "the synthetic parity population only; see the parity table."
  end

  def matches_status
    renderer_constants::MATCHES
  end

  def not_verified_status
    renderer_constants::NOT_VERIFIED
  end

  def load_platform_report(platform)
    population = POP.load
    root = Dir.mktmpdir
    feeds = RENDERER.new(population).render(platform, root: root)
    resources = Rook::Ingest.load(*feeds)
    report = Rook::Crs::NationalGpraReport.new(resources: resources, period: population.period)
    [ report, feeds.map(&:source), population.period, root, resources ]
  end

  def load_rpms_report
    load_platform_report("rpms")
  end

  def committed_parity_table
    JSON.parse(File.read(COMMITTED_TABLE, encoding: "UTF-8"))
  end

  # Fail-closed "not verified" scenarios without mutating the committed report on disk.
  def incomplete_parity_table(base = committed_parity_table)
    table = JSON.parse(JSON.generate(base))
    table["complete"] = false
    table["incomplete_reasons"] = [ "synthetic incomplete table for not-verified renderer scenarios" ]
    table
  end

  # Complete crs-sourced table whose rpms counts match the report under test.
  def verified_parity_table(base = committed_parity_table)
    table = JSON.parse(JSON.generate(base))
    table["complete"] = true
    table["incomplete_reasons"] = []
    table["golden_master"] = (table["golden_master"] || {}).merge("source" => "crs")
    table["measures"] = verified_measure_rows(table.fetch("platforms"))
    table
  end

  def verified_measure_rows(platforms)
    @report.results.map { |result| verified_measure_row(result, platforms) }
  end

  def verified_measure_row(result, platforms)
    counts = {
      "numerator" => result.numerator,
      "denominator" => result.denominator,
      "exclusion" => nil
    }
    {
      "measure" => parity_label_for(result),
      "golden" => counts,
      "cells" => platforms.to_h { |platform| [ platform, verified_cell(counts) ] }
    }
  end

  def verified_cell(counts)
    {
      "status" => "determined",
      "numerator" => counts.fetch("numerator"),
      "denominator" => counts.fetch("denominator"),
      "exclusion" => nil,
      "mismatch_count" => 0,
      "mismatches" => []
    }
  end

  def parity_label_for(result)
    measure = result.measure
    case measure
    when Rook::Crs::Measures::PoorGlycemicControl then "Poor Glycemic Control"
    when Rook::Crs::Measures::GoodGlycemicControl then "Good Glycemic Control"
    when Rook::Crs::Measures::ControllingHighBloodPressure then CONTROL_LABEL
    when Rook::Crs::Measures::DepressionScreening
      measure.stratum_label == "12-17" ? "Depression Screening 12-17" : DEP18_LABEL
    else
      raise "unknown measure #{measure.class}"
    end
  end

  def renderer_for(report, sources, parity_table)
    renderer_constants.new(report, sources: sources, parity_table: parity_table)
  end

  def html_body_plain(html)
    body = html[/\<body\>(.*)\<\/body\>/m, 1]
    raise "HTML missing body" unless body

    CGI.unescapeHTML(body.gsub(/<[^>]*>/, " ")).squeeze(" ").strip
  end

  def text_measure_row(text, title)
    row = text.lines.find { |line| line.include?(title) }
    raise "no text row for #{title}" unless row

    row.chomp
  end

  def html_measure_row(html, title)
    escaped = CGI.escapeHTML(title)
    row = html.scan(/<tr[^>]*>.*?<\/tr>/mi).find { |tr| tr.include?(escaped) }
    raise "no HTML row for #{title}" unless row

    row
  end

  def row_tokens_after_title(line, title)
    line.sub(title, "").strip.split(/\s+/)
  end

  def tokens_immediately_num_then_den?(tokens, numerator, denominator)
    tokens.size >= 2 && tokens[0] == numerator.to_s && tokens[1] == denominator.to_s
  end

  def row_fragment(text, result)
    title = result.measure.title
    line = text.lines.find { |l| l.include?(title) }
    return false unless line

    tokens = row_tokens_after_title(line.chomp, title)
    tokens_immediately_num_then_den?(tokens, result.numerator, result.denominator)
  end

  def rate_text_for(result)
    result.denominator.zero? ? "n/a" : format("%.1f%%", result.rate_percent)
  end

  def assert_text_row_counts(line, title, result)
    tokens = row_tokens_after_title(line, title)
    assert tokens_immediately_num_then_den?(tokens, result.numerator, result.denominator),
      "expected #{result.numerator} then #{result.denominator} immediately after title on #{line.inspect}"
  end

  def assert_text_row_rate(line, title, result)
    rate = rate_text_for(result)
    tokens = row_tokens_after_title(line, title)
    assert_includes tokens, rate, "row #{line.inspect} missing rate #{rate}"
  end

  def assert_text_row_status(line, status)
    assert_includes line, status
  end

  def html_measure_cells_fragment(result, status)
    num = result.numerator.to_s
    den = result.denominator.to_s
    rate = CGI.escapeHTML(rate_text_for(result))
    st = CGI.escapeHTML(status)
    "<td>#{num}</td><td>#{den}</td><td>#{rate}</td><td>#{st}</td>"
  end

  def assert_html_row_cells(tr_html, result, status)
    fragment = html_measure_cells_fragment(result, status)
    assert_includes tr_html, fragment,
      "HTML row missing ordered count/rate/status cells #{fragment.inspect} in #{tr_html.inspect}"
  end

  def assert_measure_reads(text, html, title, status, result)
    line = text_measure_row(text, title)
    assert_text_row_status(line, status)
    assert_text_row_counts(line, title, result)
    assert_text_row_rate(line, title, result)
    tr = html_measure_row(html, title)
    assert_html_row_cells(tr, result, status)
  end

  def assert_measure_not_verified(text, html, title, result)
    assert_measure_reads(text, html, title, not_verified_status, result)
    line = text_measure_row(text, title)
    refute_includes line, matches_status
    tr = html_measure_row(html, title)
    refute_includes tr, CGI.escapeHTML(matches_status)
  end

  def assert_measure_matches(text, html, title, result)
    assert_measure_reads(text, html, title, matches_status, result)
    line = text_measure_row(text, title)
    refute_includes line, not_verified_status
  end

  def dep18_table_row(table)
    table.fetch("measures").find { |m| m.fetch("measure") == DEP18_LABEL }
  end

  def control_table_row(table)
    table.fetch("measures").find { |m| m.fetch("measure") == CONTROL_LABEL }
  end

  def html_escape_patient_fixture_resources
    beneficiary_ext = Rook::Crs::Terminology::IHS_BENEFICIARY_EXT
    gpra_ext = Rook::Crs::Terminology::GPRA_COMMUNITY_EXT
    icd = Rook::Crs::Terminology::ICD10
    clinic_system = Rook::Crs::Terminology::CLINIC_CODE_SYSTEM
    cond_cat = "http://terminology.hl7.org/CodeSystem/condition-category"
    act_system = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
    visit_dates = [ Date.new(2024, 6, 1), Date.new(2025, 6, 1), Date.new(2025, 9, 1) ]
    patient_id = "rpms-zzescape"

    encounters = visit_dates.each_with_index.map do |date, index|
      {
        "resourceType" => "Encounter",
        "id" => "enc-zzescape-#{index + 1}",
        "status" => "finished",
        "class" => { "code" => "AMB", "system" => act_system },
        "type" => [ { "coding" => [ { "system" => clinic_system, "code" => "01" } ] } ],
        "subject" => { "reference" => "Patient/#{patient_id}" },
        "period" => { "start" => date.iso8601 }
      }
    end

    povs = visit_dates.first(2).each_with_index.map do |date, index|
      {
        "resourceType" => "Condition",
        "id" => "pov-zzescape-#{index + 1}",
        "category" => [ { "coding" => [ { "system" => cond_cat, "code" => "encounter-diagnosis" } ] } ],
        "code" => { "coding" => [ { "system" => icd, "code" => "E11.9" } ] },
        "subject" => { "reference" => "Patient/#{patient_id}" },
        "encounter" => { "reference" => "Encounter/enc-zzescape-#{index + 1}" },
        "recordedDate" => date.iso8601
      }
    end

    [
      {
        "resourceType" => "Patient",
        "id" => patient_id,
        "name" => [ { "family" => "ZZTEST", "given" => [ "<script>", "O'Neil & \"Q\"" ] } ],
        "gender" => "female",
        "birthDate" => "1970-01-15",
        "extension" => [
          { "url" => beneficiary_ext, "valueCode" => "01" },
          { "url" => gpra_ext, "valueBoolean" => true }
        ]
      },
      *encounters,
      *povs,
      {
        "resourceType" => "Condition",
        "id" => "pl-zzescape",
        "clinicalStatus" => { "coding" => [ { "code" => "active" } ] },
        "category" => [ { "coding" => [ { "system" => cond_cat, "code" => "problem-list-item" } ] } ],
        "code" => { "coding" => [ { "system" => icd, "code" => "E11.9" } ] },
        "subject" => { "reference" => "Patient/#{patient_id}" },
        "recordedDate" => "2014-01-01",
        "onsetDateTime" => "2014-01-01"
      }
    ]
  end

  def injection_name_for_list
    "ZZTEST,A\nInjected 9 9 100.0% matches CRS on the synthetic parity population"
  end

  def resources_with_rp015_injection_name(resources)
    resources.map do |resource|
      next resource unless resource["resourceType"] == "Patient" && resource["id"] == "rpms-rp015"

      resource.merge("name" => [ { "text" => injection_name_for_list } ])
    end
  end
end
