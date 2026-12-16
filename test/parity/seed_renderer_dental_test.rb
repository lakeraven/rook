# frozen_string_literal: true

require "test_helper"
require "date"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/seed_renderer"

# SeedRenderer renders dental facts (rook#150): each dentals row is one
# seed_dental call and each exams row one seed_exam call, each with
# visit_ien: (ref to that visit), dfn: (ref to the patient) and code:.
# Per patient: seed_patient, visits, vitals, labs, dentals, exams, problems,
# POVs, deceased.
class SeedRendererDentalTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  SEEDER = ParityHarness::FilemanSeeder
  SEEDABLE_PATH = File.expand_path("fixtures/seedable_population.yml", __dir__).freeze

  def test_dentals_and_exams_seeding_entries_pin_seed_dental_and_seed_exam
    assert_equal :seed_dental, RENDERER::SEEDING.fetch("dentals").fetch(:method)
    assert_equal :seed_exam, RENDERER::SEEDING.fetch("exams").fetch(:method)
  end

  def test_seeder_exposes_seed_dental_and_seed_exam_with_the_rendered_keywords
    %i[seed_dental seed_exam].each do |method|
      assert_includes SEEDER.public_instance_methods(false), method
      required = SEEDER.instance_method(method).parameters.filter_map { |kind, name| name if kind == :keyreq }
      assert_equal %i[code dfn visit_ien], required.sort, method
    end
  end

  def test_a_dental_row_renders_one_seed_dental_call_with_refs_and_code
    calls = render_rp801(dentals: [ { "code" => "0180", "visit" => "v2" } ])
    dental = calls.select { |call| call.fetch(:method) == :seed_dental }
    assert_equal 1, dental.size
    assert_equal "RP801", dental.first.fetch(:parity_id)
    assert_equal({ visit_ien: { ref: "RP801/v2" }, dfn: { ref: "RP801" }, code: "0180" }, dental.first.fetch(:args))
  end

  def test_an_exam_row_renders_one_seed_exam_call_with_refs_and_code
    calls = render_rp801(exams: [ { "code" => "30", "visit" => "v1" } ])
    exams = calls.select { |call| call.fetch(:method) == :seed_exam }
    assert_equal 1, exams.size
    assert_equal({ visit_ien: { ref: "RP801/v1" }, dfn: { ref: "RP801" }, code: "30" }, exams.first.fetch(:args))
  end

  def test_per_patient_order_puts_dentals_and_exams_after_labs_and_before_problems
    calls = render_rp801(
      vitals: [ { "type" => "BP", "systolic" => 128, "diastolic" => 78, "visit" => "v1" } ],
      labs: [ { "loinc" => "4548-4", "value" => 9.0, "unit" => "%", "resulted" => "2025-03-01T09:00:00Z", "visit" => "v1" } ],
      dentals: [ { "code" => "0180", "visit" => "v1" }, { "code" => "0180", "visit" => "v2" } ],
      exams: [ { "code" => "30", "visit" => "v2" } ],
      problems: [ { "code" => "E11.9", "status" => "active", "entered" => Date.new(2018, 6, 15), "snomed_ct" => "44054006" } ],
      povs: [ { "code" => "E11.9", "visit" => "v1", "snomed_ct" => "44054006" } ]
    )
    methods = calls.select { |call| call.fetch(:parity_id) == "RP801" }.map { |call| call.fetch(:method) }
    assert_equal %i[seed_patient seed_visit seed_visit seed_measurement seed_lab seed_dental seed_dental seed_exam
      seed_problem seed_pov], methods
  end

  def test_dental_and_exam_calls_keep_population_order_and_unique_refs
    calls = render_rp801(
      dentals: [ { "code" => "0180", "visit" => "v2" }, { "code" => "0180", "visit" => "v1" } ],
      exams: [ { "code" => "30", "visit" => "v1" }, { "code" => "30", "visit" => "v2" } ]
    )
    dental_visits = calls.select { |c| c.fetch(:method) == :seed_dental }.map { |c| c.dig(:args, :visit_ien, :ref) }
    exam_visits = calls.select { |c| c.fetch(:method) == :seed_exam }.map { |c| c.dig(:args, :visit_ien, :ref) }
    assert_equal %w[RP801/v2 RP801/v1], dental_visits
    assert_equal %w[RP801/v1 RP801/v2], exam_visits
    refs = calls.map { |call| call.fetch(:ref) }
    assert_equal refs.uniq, refs
  end

  def test_dental_calls_are_frozen
    calls = render_rp801(dentals: [ { "code" => "0180", "visit" => "v1" } ])
    dental = calls.find { |call| call.fetch(:method) == :seed_dental }
    assert dental.frozen?
    assert dental.fetch(:args).frozen?
    assert dental.dig(:args, :code).frozen?
  end

  def test_shipped_population_renders_rp022_seed_dental_and_rp023_seed_exam
    calls = RENDERER.new(POP.load).render
    dental = calls.select { |call| call.fetch(:method) == :seed_dental }
    exams = calls.select { |call| call.fetch(:method) == :seed_exam }
    assert_equal [ [ "RP022", { visit_ien: { ref: "RP022/v1" }, dfn: { ref: "RP022" }, code: "0180" } ] ],
      dental.map { |call| [ call.fetch(:parity_id), call.fetch(:args) ] }
    assert_equal [ [ "RP023", { visit_ien: { ref: "RP023/v1" }, dfn: { ref: "RP023" }, code: "30" } ] ],
      exams.map { |call| [ call.fetch(:parity_id), call.fetch(:args) ] }
  end

  def test_shipped_rp024_and_rp025_render_patient_and_visit_only
    calls = RENDERER.new(POP.load).render
    %w[RP024 RP025].each do |parity_id|
      methods = calls.select { |call| call.fetch(:parity_id) == parity_id }.map { |call| call.fetch(:method) }
      assert_equal %i[seed_patient seed_visit], methods, parity_id
    end
  end

  private

  def render_rp801(**facts)
    data = YAML.safe_load_file(SEEDABLE_PATH, permitted_classes: [ Date ], aliases: false)
    patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
    facts.each { |key, rows| patient[key.to_s] = rows }
    RENDERER.new(POP.new(data)).render
  end
end
