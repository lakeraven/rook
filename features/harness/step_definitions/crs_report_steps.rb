# frozen_string_literal: true

# Steps for features/harness/crs_report.feature (rook#146).

require "date"
require "time"
require_relative "../../../test/parity/support/rpc_fake_twin"
require_relative "../../parity/support/crs_twin"
require_relative "../../parity/support/crs_report"
require_relative "../../parity/support/fileman_seeder"
require_relative "../../parity/support/lab_taxonomy_setup"

module HarnessCrsReportWorld
  FIXTURE = File.expand_path("../../../test/parity/fixtures/crs_npl_glycemic_control.txt", __dir__)
  GLYCEMIC_DESCRIPTIONS = {
    2 => "List of diabetic patients with a documented A1c.",
    3 => "List of diabetic patients without a documented A1c.",
    4 => "List of diabetic patients with poor Glycemic control (A1c than (>) 9)."
  }.freeze
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def crs_report_class = ParityHarness::CrsReport

  def crs_fixture_lines = File.readlines(FIXTURE, chomp: true)

  def crs_live_twin = (@crs_live_twin ||= ParityHarness::CrsTwin.from_env)

  def crs_seeder = (@crs_seeder ||= ParityHarness::FilemanSeeder.new(crs_live_twin))

  def crs_first_community_name
    ParityHarness::RpcDoubles.rpms_rpc!
    crs_live_twin.as_registration do
      rows = RpmsRpc::DdrFileman.list_all(file: "9999999.05", fields: "@;.01", xref: "#", page: 500)
      harness_assert rows.any?, "COMMUNITY file 9999999.05 must list at least one entry on the twin"
      rows.first.fetch(:pieces).first
    end
  end

  def crs_lines_without_poor_control_section(lines)
    out = lines.dup
    start_idx = out.index { |l| l.include?("poor Glycemic control") }
    return out if start_idx.nil?

    end_idx = out.index.with_index { |l, i| i > start_idx && l.start_with?("Total # of patients on list: 0") }
    out.slice!(start_idx..end_idx)
    out
  end
end
World(HarnessCrsReportWorld)

After("@harness") { @crs_live_twin&.close }

Given("a seeded diabetic patient with an A1c of 10 in the period") do
  ParityHarness::RpcDoubles.rpms_rpc!
  ParityHarness::LabTaxonomySetup.new(crs_live_twin).run
  community = crs_first_community_name
  @community = community
  letters = ("A".."Z").to_a
  id = "CRS" + 6.times.map { letters.sample }.join
  @dfn = crs_seeder.seed_patient(id: id, sex: "F", dob: Date.new(1970, 3, 3), community: community)
  problem_ien = crs_seeder.seed_problem(
    dfn: @dfn, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic",
    entered: Date.new(2019, 1, 15), onset: Date.new(2019, 1, 15)
  )
  visit1 = crs_seeder.seed_visit(dfn: @dfn, date: Date.new(2025, 3, 15), clinic: "28")
  crs_seeder.seed_pov(visit_ien: visit1, dfn: @dfn, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: problem_ien)
  visit2 = crs_seeder.seed_visit(dfn: @dfn, date: Date.new(2025, 5, 1), clinic: "28")
  crs_seeder.seed_pov(visit_ien: visit2, dfn: @dfn, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: problem_ien)
  resulted = Time.new(2025, 5, 1, 9, 0, 0)
  crs_seeder.seed_lab(visit_ien: visit2, dfn: @dfn, loinc: "4548-4", value: "10", resulted: resulted)

  report = crs_report_class.new(crs_live_twin)
  report.ensure_site!(community: community)
  @hrn = report.hrn(@dfn)
end

Then("the patient is in the poor glycemic control numerator") do
  numerators = @report_result.dig("Diabetes: Glycemic Control", "numerator", "Poor Glycemic Control (GPRA)")
  harness_assert numerators.include?(@hrn), "expected HRN #{@hrn} in poor glycemic control numerator, got #{numerators.inspect}"
end

# -- live: diabetic without A1c -------------------------------------------------

Given("a seeded diabetic patient with no A1c in the period") do
  ParityHarness::RpcDoubles.rpms_rpc!
  community = crs_first_community_name
  @community = community
  letters = ("A".."Z").to_a
  id = "CRS" + 6.times.map { letters.sample }.join
  @dfn = crs_seeder.seed_patient(id: id, sex: "F", dob: Date.new(1970, 3, 3), community: community)
  problem_ien = crs_seeder.seed_problem(
    dfn: @dfn, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic",
    entered: Date.new(2019, 1, 15), onset: Date.new(2019, 1, 15)
  )
  visit1 = crs_seeder.seed_visit(dfn: @dfn, date: Date.new(2025, 3, 15), clinic: "28")
  crs_seeder.seed_pov(visit_ien: visit1, dfn: @dfn, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: problem_ien)
  visit2 = crs_seeder.seed_visit(dfn: @dfn, date: Date.new(2025, 9, 10), clinic: "28")
  crs_seeder.seed_pov(visit_ien: visit2, dfn: @dfn, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: problem_ien)

  report = crs_report_class.new(crs_live_twin)
  report.ensure_site!(community: community)
  @hrn = report.hrn(@dfn)
end

When("the CRS National GPRA report runs for the period") do
  report = crs_report_class.new(crs_live_twin)
  @report_result = report.run(period: HarnessCrsReportWorld::PERIOD)
end

Then("the patient is in its denominator") do
  denominator = @report_result.dig("Diabetes: Glycemic Control", "denominator")
  harness_assert denominator.include?(@hrn), "expected HRN #{@hrn} in denominator, got #{denominator.inspect}"
end

Then("the patient is not in the poor glycemic control numerator") do
  numerators = @report_result.dig("Diabetes: Glycemic Control", "numerator", "Poor Glycemic Control (GPRA)")
  harness_assert numerators.is_a?(Array), "numerator must be an Array, got #{numerators.inspect}"
  harness_assert !numerators.include?(@hrn),
    "expected HRN #{@hrn} not in poor glycemic control numerator, got #{numerators.inspect}"
end

# -- offline: missing measure ---------------------------------------------------

Given("the report output lacks a measure the harness asked for") do
  @parse_lines = crs_lines_without_poor_control_section(crs_fixture_lines)
  @parse_measures = [ crs_report_class::GLYCEMIC_CONTROL ]
  @parse_descriptions = HarnessCrsReportWorld::GLYCEMIC_DESCRIPTIONS
end

When("the output is parsed") do
  @parse_error = nil
  begin
    @parse_result = crs_report_class.parse(@parse_lines, measures: @parse_measures, descriptions: @parse_descriptions)
  rescue ParityHarness::CrsReport::OutputError => e
    @parse_error = e
  end
end

Then("parsing raises naming the measure") do
  harness_assert @parse_error, "expected OutputError, got result #{@parse_result.inspect}"
  harness_assert @parse_error.message.include?("Diabetes: Glycemic Control"),
    "error must name the measure: #{@parse_error.message}"
end

# -- offline: M error on run ----------------------------------------------------

When("the CRS National GPRA report runs with a server error from report output") do
  ParityHarness::RpcDoubles.rpms_rpc!
  require "rpms_rpc/api/crs"

  twin = ParityHarness::RpcDoubles::FakeTwin.new
  report = crs_report_class.new(twin)
  period = HarnessCrsReportWorld::PERIOD
  site = [ { location: { ien: ParityHarness::RpcDoubles::DIVISION.fetch(:ien) },
             community_taxonomy: { ien: 7, name: "ZZROOK PARITY COMMUNITIES" } } ]

  @run_error = nil
  RpmsRpc::Crs.stub(:site_parameters, site) do
    RpmsRpc::Crs.stub(:queue_patient_lists, ->(**) { { report_ien: 1, raw: "" } }) do
      RpmsRpc::Crs.stub(:wait_for_report, ->(*) { { status: RpmsRpc::Crs::COMPLETED } }) do
        RpmsRpc::Crs.stub(:report_output, ->(*) { raise RpmsRpc::Crs::ServerError, "MUMPS error at PRINT+1" }) do
          RpmsRpc::DdrFileman.stub(:gets_entry, ->(*) {
            { fields: { "1101" => { text: [ "List" ] } }, error: false, malformed: false }
          }) do
            begin
              report.run(period: period)
            rescue ParityHarness::CrsReport::Error => e
              @run_error = e
            end
          end
        end
      end
    end
  end
end

Then("CRS report running raises a harness error") do
  harness_assert @run_error.is_a?(ParityHarness::CrsReport::Error), "expected CrsReport::Error, got #{@run_error.inspect}"
end

# -- live: BP control and depression screening (rook#192) -----------------------

Given("a seeded hypertensive patient with a BP of 128\\/78 in the period") do
  ParityHarness::RpcDoubles.rpms_rpc!
  community = crs_first_community_name
  @community = community
  letters = ("A".."Z").to_a
  id = "CRS" + 6.times.map { letters.sample }.join
  @dfn = crs_seeder.seed_patient(id: id, sex: "M", dob: Date.new(1965, 4, 4), community: community)
  problem_ien = crs_seeder.seed_problem(
    dfn: @dfn, icd_code: "I10.", snomed_ct: "38341003", status: "Chronic",
    entered: Date.new(2019, 1, 15), onset: Date.new(2019, 1, 15)
  )
  visit1 = crs_seeder.seed_visit(dfn: @dfn, date: Date.new(2025, 2, 10), clinic: "28")
  crs_seeder.seed_pov(visit_ien: visit1, dfn: @dfn, icd_code: "I10.", snomed_ct: "38341003", problem_ien: problem_ien)
  visit2 = crs_seeder.seed_visit(dfn: @dfn, date: Date.new(2025, 6, 10), clinic: "28")
  crs_seeder.seed_pov(visit_ien: visit2, dfn: @dfn, icd_code: "I10.", snomed_ct: "38341003", problem_ien: problem_ien)
  crs_seeder.seed_measurement(visit_ien: visit2, dfn: @dfn, type: "BP", value: "128/78")

  report = crs_report_class.new(crs_live_twin)
  report.ensure_site!(community: community)
  @hrn = report.hrn(@dfn)
end

Given("a seeded adult patient with a PHQ-9 screening in the period") do
  ParityHarness::RpcDoubles.rpms_rpc!
  community = crs_first_community_name
  @community = community
  letters = ("A".."Z").to_a
  id = "CRS" + 6.times.map { letters.sample }.join
  @dfn = crs_seeder.seed_patient(id: id, sex: "F", dob: Date.new(1980, 5, 5), community: community)
  visit = crs_seeder.seed_visit(dfn: @dfn, date: Date.new(2025, 4, 2), clinic: "28")
  crs_seeder.seed_measurement(visit_ien: visit, dfn: @dfn, type: "PHQ9", value: 3)

  report = crs_report_class.new(crs_live_twin)
  report.ensure_site!(community: community)
  @hrn = report.hrn(@dfn)
end

Then("the patient is in the BP control numerator and denominator") do
  measure = @report_result.fetch("Controlling High Blood Pressure - Million Hearts")
  numerators = measure.dig("numerator", "Controlled BP (GPRA)")
  harness_assert numerators.include?(@hrn),
    "expected HRN #{@hrn} in BP control numerator, got #{numerators.inspect}"
  denominator = measure.fetch("denominator")
  harness_assert denominator.include?(@hrn),
    "expected HRN #{@hrn} in BP control denominator, got #{denominator.inspect}"
end

Then("the patient is in the depression screening numerator") do
  numerators = @report_result.dig(
    "Depression Screening", "numerator", "Documented Depression Screening (18+ UP) (GPRA)"
  )
  harness_assert numerators.include?(@hrn),
    "expected HRN #{@hrn} in depression screening numerator, got #{numerators.inspect}"
end
