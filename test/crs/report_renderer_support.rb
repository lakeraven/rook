# frozen_string_literal: true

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
  BANNER = "Synthetic data. CRS v25 logic for 5 measures, tested against scenarios written from the " \
           "CRS v25 specification. Not yet compared with an actual CRS run."
  MATCHES = "matches CRS on the synthetic parity population"
  NOT_VERIFIED = "not verified"
  NO_A1C_HEADING = "Diabetic patients without a documented A1c"
  DEP12_TITLE = "Depression Screening (12-17)"

  module_function

  def load_rpms_report
    population = POP.load
    root = Dir.mktmpdir
    feeds = RENDERER.new(population).render("rpms", root: root)
    resources = Rook::Ingest.load(*feeds)
    report = Rook::Crs::NationalGpraReport.new(resources: resources, period: population.period)
    [ report, feeds.map(&:source), population.period, root, resources ]
  end

  def committed_parity_table
    JSON.parse(File.read(COMMITTED_TABLE, encoding: "UTF-8"))
  end

  def verified_parity_table(base = committed_parity_table)
    table = JSON.parse(JSON.generate(base))
    table["complete"] = true
    table["incomplete_reasons"] = []
    table["golden_master"] = table.fetch("golden_master").merge("source" => "crs-recording")
    table
  end

  def parity_label_for(result)
    measure = result.measure
    case measure
    when Rook::Crs::Measures::PoorGlycemicControl then "Poor Glycemic Control"
    when Rook::Crs::Measures::GoodGlycemicControl then "Good Glycemic Control"
    when Rook::Crs::Measures::ControllingHighBloodPressure then "Controlling High Blood Pressure"
    when Rook::Crs::Measures::DepressionScreening
      measure.stratum_label == "12-17" ? "Depression Screening 12-17" : "Depression Screening 18+"
    else
      raise "unknown measure #{measure.class}"
    end
  end

  def renderer_for(report, sources, parity_table)
    require "rook/crs/report_renderer"
    Rook::Crs::ReportRenderer.new(report, sources: sources, parity_table: parity_table)
  end

  def row_fragment(text, result)
    text.include?(result.measure.title) &&
      text.include?(result.denominator.to_s) &&
      text.include?(result.numerator.to_s)
  end

  def rate_cell_for_row(text, title)
    section = text[/#{Regexp.escape(title)}.*/]
    return nil unless section

    if section.include?("n/a")
      "n/a"
    else
      section[/\d+\.\d%/]
    end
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
end
