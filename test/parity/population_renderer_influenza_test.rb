# frozen_string_literal: true

require "test_helper"
require "date"
require "fileutils"
require "json"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"

# Influenza facts rendered to FHIR (rook#257), identical on every platform.
class PopulationRendererInfluenzaTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  GPRA = Rook::Crs::NationalGpraReport
  T = Rook::Crs::Terminology
  PEDS = "Influenza 6 months-17"
  ADULT = "Influenza 18+"

  def setup
    @root = Dir.mktmpdir
  end

  def teardown
    FileUtils.rm_rf(@root)
  end

  def test_each_immunization_row_renders_one_completed_immunization_on_every_platform
    population = POP.new(document)
    RENDERER::PLATFORMS.each do |platform|
      RENDERER.new(population).render(platform, root: @root)
      rows = primary(platform, "Immunization").select { |r| r.fetch("id").include?("-immunization-") }
      pid = "#{platform}-rp000"
      assert_equal [ "#{pid}-immunization-1" ], rows.map { |r| r.fetch("id") }, platform

      imm = rows.first
      assert_equal "completed", imm.fetch("status")
      assert_equal({ "system" => T::CVX, "code" => "150" }, imm.dig("vaccineCode", "coding", 0))
      assert_equal({ "reference" => "Patient/#{pid}" }, imm.fetch("patient"))
      assert_equal({ "reference" => "Encounter/#{pid}-encounter-1" }, imm.fetch("encounter"))
      assert_equal "2025-10-15", imm.fetch("occurrenceDateTime")
    end
  end

  def test_each_refusal_row_renders_one_not_done_immunization_without_encounter
    population = POP.new(document(refusals: [ { "cvx" => "150", "reason" => "N", "date" => Date.new(2025, 10, 1) } ]))
    RENDERER::PLATFORMS.each do |platform|
      RENDERER.new(population).render(platform, root: @root)
      pid = "#{platform}-rp000"
      rows = primary(platform, "Immunization").select { |r| r.fetch("id").include?("-refusal-") }
      assert_equal [ "#{pid}-refusal-1" ], rows.map { |r| r.fetch("id") }, platform

      refusal = rows.first
      assert_equal "not-done", refusal.fetch("status")
      assert_equal({ "system" => T::CVX, "code" => "150" }, refusal.dig("vaccineCode", "coding", 0))
      assert_equal({ "system" => T::PCC_REFUSAL_REASON_SYSTEM, "code" => "N" },
        refusal.dig("statusReason", "coding", 0))
      assert_equal({ "reference" => "Patient/#{pid}" }, refusal.fetch("patient"))
      assert_equal "2025-10-01", refusal.fetch("occurrenceDateTime")
      refute refusal.key?("encounter"), platform
    end
  end

  def test_each_contraindication_row_renders_one_allergy_intolerance
    population = POP.new(document(contraindications: [
      { "cvx" => "150", "reason" => "Anaphylaxis", "date" => Date.new(2019, 3, 1) }
    ]))
    RENDERER::PLATFORMS.each do |platform|
      RENDERER.new(population).render(platform, root: @root)
      pid = "#{platform}-rp000"
      rows = primary(platform, "AllergyIntolerance")
      assert_equal [ "#{pid}-contraindication-1" ], rows.map { |r| r.fetch("id") }, platform

      ai = rows.first
      assert_equal({ "system" => T::ALLERGY_CLINICAL_SYSTEM, "code" => "active" },
        ai.dig("clinicalStatus", "coding", 0))
      assert_equal({ "system" => T::ALLERGY_VERIFICATION_SYSTEM, "code" => "confirmed" },
        ai.dig("verificationStatus", "coding", 0))
      assert_equal({ "system" => T::CVX, "code" => "150" }, ai.dig("code", "coding", 0))
      manifestation = ai.dig("reaction", 0, "manifestation", 0, "coding", 0)
      assert_equal({ "system" => T::IMMUNIZATION_CONTRAINDICATION_SYSTEM, "code" => "Anaphylaxis" },
        manifestation)
      assert_equal({ "reference" => "Patient/#{pid}" }, ai.fetch("patient"))
      assert_equal "2019-03-01", ai.fetch("recordedDate")
    end
  end

  def test_shipped_rp026_renders_its_immunization_on_v1
    population = POP.load
    RENDERER.new(population).render("rpms", root: @root)
    imm = primary("rpms", "Immunization").find { |r| r.fetch("id") == "rpms-rp026-immunization-1" }
    refute_nil imm, "RP026 immunization must render"
    assert_equal "150", imm.dig("vaccineCode", "coding", 0, "code")
    assert_equal "2025-10-15", imm.fetch("occurrenceDateTime")
  end

  def test_rpms_rendering_puts_each_influenza_patient_where_the_issue_expects
    population = POP.load
    feeds = RENDERER.new(population).render("rpms", root: @root)
    report = GPRA.new(resources: Rook::Ingest.load(*feeds), period: population.period)
    shipped = {
      "RP026" => [ true, true ],
      "RP027" => [ true, true ],
      "RP028" => [ true, true ],
      "RP029" => [ true, false ],
      "RP030" => [ true, false ],
      "RP031" => [ true, true ]
    }
    shipped.each do |parity_id, (expect_d, expect_n)|
      rid = "rpms-#{parity_id.downcase}"
      ped_d = report.in_denominator?(rid, PEDS)
      ped_n = report.in_numerator?(rid, PEDS)
      adult_d = report.in_denominator?(rid, ADULT)
      adult_n = report.in_numerator?(rid, ADULT)
      in_d = ped_d || adult_d
      in_n = ped_n || adult_n
      assert_equal expect_d, in_d, "#{parity_id} denominator"
      assert_equal expect_n, in_n, "#{parity_id} numerator"
      case parity_id
      when "RP026"
        assert ped_d && ped_n && !adult_d
      when "RP027", "RP028", "RP031"
        assert adult_d && adult_n && !ped_d
      when "RP029"
        assert adult_d && !adult_n && !ped_d
      when "RP030"
        assert ped_d && !ped_n && !adult_d
      end
    end
  end

  private

  def primary(platform, type)
    path = File.join(@root, platform, "primary_fhir", "#{type}.ndjson")
    return [] unless File.exist?(path)

    File.readlines(path, chomp: true).reject(&:empty?).map { |line| JSON.parse(line) }
  end

  def document(**extra)
    base = {
      "period" => { "start" => Date.new(2025, 1, 1), "end" => Date.new(2025, 12, 31) },
      "communities" => [ { "name" => "ZZROOKPARITY ALPHA", "gpra_taxonomy" => true } ],
      "patients" => [
        {
          "parity_id" => "RP000",
          "name" => "ZZROOKPARITY,IZA",
          "sex" => "F",
          "dob" => Date.new(2015, 9, 1),
          "beneficiary" => "01",
          "community" => "ZZROOKPARITY ALPHA",
          "cohorts" => [ "influenza" ],
          "visits" => [ { "key" => "v1", "date" => Date.new(2025, 10, 15), "service_category" => "A", "clinic" => "28" } ],
          "povs" => [],
          "problems" => [],
          "labs" => [],
          "vitals" => [],
          "immunizations" => [ { "cvx" => "150", "visit" => "v1" } ],
          "contraindications" => [],
          "refusals" => []
        }
      ]
    }
    extra.each { |key, value| base["patients"][0][key.to_s] = value }
    base
  end
end
