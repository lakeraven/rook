# frozen_string_literal: true

# Steps for features/harness/dental_parity.feature (rook#150).
#
# The CRS golden master is recorded from the twin (rake parity:record_golden
# on a configured twin) and committed; these steps read that committed
# recording and the committed parity table, and never run the twin. An empty
# CRS numerator is absence of data, so it must never read "matches CRS". "When the parity table is generated" is
# the parity_table_steps.rb step: it reads render_root, @golden_master_path
# and @causes_path, which the Given steps here set.

require "date"
require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../parity/support/parity_population"
require_relative "../../parity/support/population_renderer"
require_relative "../../parity/support/parity_table"

module DentalParityHarnessWorld
  TABLE = ParityHarness::ParityTable
  RENDERER = ParityHarness::PopulationRenderer
  DENTAL_LABELS = [ "Dental Access", "Dental Sealants", "Topical Fluoride" ].freeze
  SEALANTS = "Dental Sealants"
  EMPTY_NUMERATOR_LABELS = [ "Dental Sealants", "Topical Fluoride" ].freeze
  COMMITTED_TABLE = File.expand_path("../../parity/report/parity_table.json", __dir__).freeze
  CRS_FIXTURE = File.expand_path("../../../test/fixtures/parity/crs-v26-2025-01-01_2025-12-31.json", __dir__).freeze
  COMMITTED_CAUSES = File.expand_path("../../parity/mismatch_causes.yml", __dir__).freeze

  def dental_assert(condition, message)
    raise "dental parity assertion failed: #{message}" unless condition
  end

  def dental_population
    @dental_population ||= ParityHarness::ParityPopulation.load
  end

  def dental_patient(parity_id)
    dental_population.patients.find { |patient| patient.parity_id == parity_id } ||
      raise("dental parity assertion failed: population lacks #{parity_id}")
  end

  def dental_crs_age_on(date, dob) = ((date - dob).to_i * 4) / 1461

  def dental_committed_golden
    path = TABLE.crs_golden_path(dental_population)
    dental_assert(File.file?(path), "committed CRS golden master #{File.basename(path)} is missing")
    JSON.parse(File.read(path, encoding: "UTF-8"))
  end

  def dental_committed_parity_table
    dental_assert(File.file?(COMMITTED_TABLE), "committed parity_table.json is missing")
    JSON.parse(File.read(COMMITTED_TABLE, encoding: "UTF-8"))
  end

  def dental_rook_in_denominator?(platform, parity_id, label)
    Dir.mktmpdir("dental-parity-render-") do |root|
      feeds = RENDERER.new(dental_population).render(platform, root: root)
      report = Rook::Crs::NationalGpraReport.new(
        resources: Rook::Ingest.load(*feeds), period: dental_population.period, sources: feeds.map(&:source)
      )
      report.in_denominator?("#{platform}-#{parity_id.downcase}", label)
    end
  end

  def dental_supplemental_fact_cause?(platform, parity_id, label)
    causes = YAML.safe_load_file(COMMITTED_CAUSES, permitted_classes: [ Date ], aliases: false).fetch("causes")
    causes.any? do |cause|
      cause["measure"] == label && cause["platform"] == platform && cause["population"] == "denominator" &&
        cause["rook"] == "out" && cause["cause"] == "supplemental-fact" &&
        Array(cause["parity_ids"]).include?(parity_id)
    end
  end
end

World(DentalParityHarnessWorld)

Given("the parity population includes a dental visit, a dental exam and sealant and fluoride age-edge patients") do
  dental = dental_population.patients.select { |patient| Array(patient.cohorts).include?("dental") }
  dental_assert(dental.map(&:parity_id) == %w[RP022 RP023 RP024 RP025],
    "expected RP022-RP025 in the dental cohort, got #{dental.map(&:parity_id).inspect}")
  dental_assert(dental_patient("RP022").dentals == [ { "code" => "0180", "visit" => "v1" } ],
    "RP022 must carry V DENTAL 0180 on its visit")
  dental_assert(dental_patient("RP023").exams == [ { "code" => "30", "visit" => "v1" } ],
    "RP023 must carry V EXAM 30 on its visit")
  start = dental_population.period.begin
  ages = %w[RP022 RP024 RP025].to_h { |id| [ id, dental_crs_age_on(start, dental_patient(id).dob) ] }
  dental_assert(ages == { "RP022" => 9, "RP024" => 15, "RP025" => 1 },
    "sealant and fluoride denominator patients must be CRS age 9, 15 and 1, got #{ages.inspect}")
end

When("the committed golden master recorded from the twin is read") do
  @dental_golden = dental_committed_golden
  dental_assert(@dental_golden.fetch("source") == "crs", "the golden master must be a CRS recording")
  dental_assert(@dental_golden.fetch("population_hash") == dental_population.content_hash,
    "the CRS golden master must be recorded for the population with the dental patients")
end

Then("it lists patient-level membership for access, sealants and topical fluoride") do
  measures = @dental_golden.fetch("measures")
  ids = dental_population.parity_ids
  DentalParityHarnessWorld::DENTAL_LABELS.each do |label|
    row = measures[label]
    dental_assert(row.is_a?(Hash), "golden master lacks #{label}")
    %w[denominator numerator exclusion].each do |kind|
      list = row[kind]
      dental_assert(list.is_a?(Array), "#{label} #{kind} is not a list")
      dental_assert((list - ids).empty?, "#{label} #{kind} names ids outside the population: #{(list - ids).inspect}")
    end
    dental_assert(!row.fetch("denominator").empty?, "#{label} denominator is empty")
  end
  access = measures.fetch("Dental Access").fetch("numerator")
  dental_assert((%w[RP022 RP023] - access).empty?,
    "RP022 (V DENTAL 0180) and RP023 (V EXAM 30) must be in the Dental Access numerator, got #{access.inspect}")
  report = dental_committed_parity_table
  DentalParityHarnessWorld::EMPTY_NUMERATOR_LABELS.each do |label|
    numerator = measures.fetch(label).fetch("numerator")
    dental_assert(numerator.empty?, "#{label} numerator must be empty on the twin, got #{numerator.inspect}")
    entry = report.fetch("measures").find { |item| item.fetch("measure") == label }
    dental_assert(entry, "committed parity table lacks #{label}")
    dental_assert(entry.fetch("crs_parity") != DentalParityHarnessWorld::TABLE::MATCHES_CRS,
      "#{label} has an empty CRS numerator, so the committed parity table must not read " \
      "#{DentalParityHarnessWorld::TABLE::MATCHES_CRS.inspect}")
  end
end

Given("rook and CRS disagree on one patient's sealant numerator") do
  harness_renderer.render("rpms", root: render_root)
  golden = JSON.parse(File.read(DentalParityHarnessWorld::CRS_FIXTURE, encoding: "UTF-8"))
  sealants = golden.fetch("measures").fetch(DentalParityHarnessWorld::SEALANTS)
  dental_assert(sealants.fetch("denominator").include?("RP022"), "RP022 must be in the CRS sealant denominator")
  sealants["numerator"] = (sealants.fetch("numerator") + [ "RP022" ]).uniq.sort
  dir = File.join(render_root, "dental-golden")
  FileUtils.mkdir_p(dir)
  @golden_master_path = File.join(dir, File.basename(DentalParityHarnessWorld::CRS_FIXTURE))
  File.write(@golden_master_path, "#{JSON.pretty_generate(golden)}\n")
  @dental_mismatch_id = "RP022"
end

Given("no cause is recorded for that patient") do
  @causes_path = File.join(render_root, "dental-empty-causes.yml")
  File.write(@causes_path, YAML.dump({ "causes" => [] }))
end

Then("the build fails naming the patient's parity id and the measure") do
  error = @generate_error
  dental_assert(error.is_a?(DentalParityHarnessWorld::TABLE::UnexplainedMismatch),
    "expected UnexplainedMismatch, got #{error.inspect}")
  dental_assert(error.message.include?(@dental_mismatch_id), "message must name #{@dental_mismatch_id}: #{error.message}")
  dental_assert(error.message.include?(DentalParityHarnessWorld::SEALANTS),
    "message must name #{DentalParityHarnessWorld::SEALANTS}: #{error.message}")
end

Given("a synthetic patient who turns 16 during the period") do
  period = dental_population.period
  @dental_boundary = dental_population.patients.find do |patient|
    sixteenth = patient.dob.next_year(16)
    period.cover?(sixteenth) && dental_crs_age_on(period.begin, patient.dob) == 15
  end
  dental_assert(@dental_boundary, "expected a parity patient who turns 16 inside the period")
  dental_assert(@dental_boundary.parity_id == "RP024", "expected RP024, got #{@dental_boundary.parity_id}")
end

When("CRS and rook both run the sealant measure") do
  parity_id = @dental_boundary.parity_id
  label = DentalParityHarnessWorld::SEALANTS
  @dental_crs_denominator = dental_committed_golden.fetch("measures").fetch(label, {}).fetch("denominator", [])
  @dental_rook_denominator = DentalParityHarnessWorld::RENDERER::PLATFORMS.to_h do |platform|
    [ platform, dental_rook_in_denominator?(platform, parity_id, label) ]
  end
end

Then("both keep the patient in the denominator") do
  parity_id = @dental_boundary.parity_id
  label = DentalParityHarnessWorld::SEALANTS
  dental_assert(@dental_crs_denominator.include?(parity_id), "CRS leaves #{parity_id} out of the #{label} denominator")
  # rook#255: rook reads beneficiary class and GPRA community from each
  # platform's supplemental feed, so no supplemental-fact cause may stand in
  # for the patient on any platform.
  @dental_rook_denominator.each do |platform, kept|
    dental_assert(!dental_supplemental_fact_cause?(platform, parity_id, label),
      "#{platform}: mismatch_causes.yml must not record a supplemental-fact cause for #{parity_id}")
    dental_assert(kept, "rook leaves #{parity_id} out of the #{label} denominator on #{platform}")
  end
end
