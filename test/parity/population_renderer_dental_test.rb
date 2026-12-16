# frozen_string_literal: true

require "test_helper"
require "date"
require "fileutils"
require "json"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"

# Dental facts rendered to FHIR (rook#150), the same on every platform:
#
#   dentals row -> Procedure <patient id>-dental-<n>, status completed,
#                  code.coding[0] { RPMS_DENTAL_SYSTEM, code }, subject,
#                  encounter (that visit's Encounter), performedDateTime
#                  (the visit date), in Procedure.ndjson
#   exams row   -> Observation <patient id>-exam-<n>, status final,
#                  code.coding[0] { PCC_EXAM_SYSTEM, code }, subject,
#                  encounter, effectiveDateTime (the visit date)
class PopulationRendererDentalTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  T = Rook::Crs::Terminology

  def setup
    @root = Dir.mktmpdir
  end

  def teardown
    FileUtils.rm_rf(@root)
  end

  def test_each_dental_row_renders_one_procedure_on_every_platform
    population = POP.new(document)
    RENDERER::PLATFORMS.each do |platform|
      RENDERER.new(population).render(platform, root: @root)
      procedures = primary(platform, "Procedure")
      pid = "#{platform}-rp000"
      assert_equal [ "#{pid}-dental-1", "#{pid}-dental-2" ], procedures.map { |r| r.fetch("id") }, platform

      first, second = procedures
      assert_equal "Procedure", first.fetch("resourceType")
      assert_equal "completed", first.fetch("status")
      assert_equal({ "system" => T::RPMS_DENTAL_SYSTEM, "code" => "0180" }, first.dig("code", "coding", 0))
      assert_equal({ "reference" => "Patient/#{pid}" }, first.fetch("subject"))
      assert_equal({ "reference" => "Encounter/#{pid}-encounter-2" }, first.fetch("encounter"))
      assert_equal "2025-05-20", first.fetch("performedDateTime")

      assert_equal({ "system" => T::RPMS_DENTAL_SYSTEM, "code" => "0190" }, second.dig("code", "coding", 0))
      assert_equal({ "reference" => "Encounter/#{pid}-encounter-1" }, second.fetch("encounter"))
      assert_equal "2025-02-03", second.fetch("performedDateTime")
    end
  end

  def test_each_exam_row_renders_one_observation_on_every_platform
    population = POP.new(document)
    RENDERER::PLATFORMS.each do |platform|
      RENDERER.new(population).render(platform, root: @root)
      pid = "#{platform}-rp000"
      exams = primary(platform, "Observation").select { |r| r.fetch("id").start_with?("#{pid}-exam-") }
      assert_equal [ "#{pid}-exam-1" ], exams.map { |r| r.fetch("id") }, platform

      exam = exams.first
      assert_equal "final", exam.fetch("status")
      assert_equal({ "system" => T::PCC_EXAM_SYSTEM, "code" => "30" }, exam.dig("code", "coding", 0))
      assert_equal({ "reference" => "Patient/#{pid}" }, exam.fetch("subject"))
      assert_equal({ "reference" => "Encounter/#{pid}-encounter-1" }, exam.fetch("encounter"))
      assert_equal "2025-02-03", exam.fetch("effectiveDateTime")
    end
  end

  def test_dental_resources_are_identical_across_platforms_apart_from_ids
    population = POP.new(document)
    shapes = RENDERER::PLATFORMS.map do |platform|
      RENDERER.new(population).render(platform, root: @root)
      dental = primary(platform, "Procedure") +
        primary(platform, "Observation").select { |r| r.fetch("id").include?("-exam-") }
      JSON.generate(dental).gsub("#{platform}-rp000", "PATIENT")
    end
    assert_equal 1, shapes.uniq.size, "dental resources differ between platforms"
  end

  def test_population_without_dental_rows_writes_no_procedure_file
    data = document
    data["patients"][0].delete("dentals")
    data["patients"][0].delete("exams")
    population = POP.new(data)
    RENDERER.new(population).render("rpms", root: @root)
    refute File.exist?(File.join(@root, "rpms", "primary_fhir", "Procedure.ndjson"))
    observations = primary("rpms", "Observation")
    refute observations.any? { |r| r.fetch("id").include?("-exam-") }
  end

  def test_a_re_render_without_dental_rows_removes_a_stale_procedure_file
    RENDERER.new(POP.new(document)).render("epic", root: @root)
    assert File.exist?(File.join(@root, "epic", "primary_fhir", "Procedure.ndjson"))
    data = document
    data["patients"][0].delete("dentals")
    RENDERER.new(POP.new(data)).render("epic", root: @root)
    refute File.exist?(File.join(@root, "epic", "primary_fhir", "Procedure.ndjson"))
  end

  def test_shipped_rp022_renders_its_v_dental_0180_and_rp023_its_exam_30
    population = POP.load
    RENDERER.new(population).render("rpms", root: @root)
    procedures = primary("rpms", "Procedure")
    rp022 = procedures.select { |r| r.dig("subject", "reference") == "Patient/rpms-rp022" }
    assert_equal [ "rpms-rp022-dental-1" ], rp022.map { |r| r.fetch("id") }
    assert_equal "0180", rp022.first.dig("code", "coding", 0, "code")
    assert_equal "2025-05-20", rp022.first.fetch("performedDateTime")

    exam = primary("rpms", "Observation").find { |r| r.fetch("id") == "rpms-rp023-exam-1" }
    refute_nil exam, "RP023's DENTAL EXAM must render"
    assert_equal "30", exam.dig("code", "coding", 0, "code")
    assert_equal "2025-04-10", exam.fetch("effectiveDateTime")
  end

  private

  def primary(platform, type)
    path = File.join(@root, platform, "primary_fhir", "#{type}.ndjson")
    return [] unless File.exist?(path)

    File.readlines(path, chomp: true).reject(&:empty?).map { |line| JSON.parse(line) }
  end

  def document
    {
      "period" => { "start" => Date.new(2025, 1, 1), "end" => Date.new(2025, 12, 31) },
      "communities" => [ { "name" => "ZZROOKPARITY ALPHA", "gpra_taxonomy" => true } ],
      "patients" => [
        {
          "parity_id" => "RP000",
          "name" => "ZZROOKPARITY,ADA",
          "sex" => "F",
          "dob" => Date.new(2015, 6, 1),
          "beneficiary" => "01",
          "community" => "ZZROOKPARITY ALPHA",
          "cohorts" => [ "dental" ],
          "visits" => [
            { "key" => "v1", "date" => Date.new(2025, 2, 3), "service_category" => "A", "clinic" => "28" },
            { "key" => "v2", "date" => Date.new(2025, 5, 20), "service_category" => "A", "clinic" => "28" }
          ],
          "povs" => [],
          "problems" => [],
          "labs" => [],
          "vitals" => [],
          "dentals" => [ { "code" => "0180", "visit" => "v2" }, { "code" => "0190", "visit" => "v1" } ],
          "exams" => [ { "code" => "30", "visit" => "v1" } ]
        }
      ]
    }
  end
end
