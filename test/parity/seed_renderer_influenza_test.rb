# frozen_string_literal: true

require "test_helper"
require "date"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/seed_renderer"

# SeedRenderer renders influenza facts (rook#257).
class SeedRendererInfluenzaTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  SEEDER = ParityHarness::FilemanSeeder
  SEEDABLE_PATH = File.expand_path("fixtures/seedable_population.yml", __dir__).freeze

  def test_seeding_entries_pin_the_three_influenza_seed_methods
    assert_equal :seed_immunization, RENDERER::SEEDING.fetch("immunizations").fetch(:method)
    assert_equal :seed_contraindication, RENDERER::SEEDING.fetch("contraindications").fetch(:method)
    assert_equal :seed_refusal, RENDERER::SEEDING.fetch("refusals").fetch(:method)
  end

  def test_seeder_exposes_the_three_methods_with_expected_keywords
    assert_equal %i[cvx dfn visit_ien].sort,
      SEEDER.instance_method(:seed_immunization).parameters.filter_map { |k, n| n if k == :keyreq }.sort
    assert_equal %i[cvx dfn reason date].sort,
      SEEDER.instance_method(:seed_contraindication).parameters.filter_map { |k, n| n if k == :keyreq }.sort
    assert_equal %i[cvx dfn reason date].sort,
      SEEDER.instance_method(:seed_refusal).parameters.filter_map { |k, n| n if k == :keyreq }.sort
  end

  def test_immunization_row_renders_seed_immunization_with_refs
    calls = render_rp801(immunizations: [ { "cvx" => "150", "visit" => "v1" } ])
    imm = calls.find { |c| c.fetch(:method) == :seed_immunization }
    assert_equal({ visit_ien: { ref: "RP801/v1" }, dfn: { ref: "RP801" }, cvx: "150" }, imm.fetch(:args))
  end

  def test_contraindication_row_renders_seed_contraindication
    date = Date.new(2019, 3, 1)
    calls = render_rp801(contraindications: [ { "cvx" => "150", "reason" => "Anaphylaxis", "date" => date } ])
    contra = calls.find { |c| c.fetch(:method) == :seed_contraindication }
    assert_equal({ dfn: { ref: "RP801" }, cvx: "150", reason: "Anaphylaxis", date: date }, contra.fetch(:args))
  end

  def test_refusal_row_renders_seed_refusal
    date = Date.new(2025, 10, 1)
    calls = render_rp801(refusals: [ { "cvx" => "150", "reason" => "N", "date" => date } ])
    refusal = calls.find { |c| c.fetch(:method) == :seed_refusal }
    assert_equal({ dfn: { ref: "RP801" }, cvx: "150", reason: "N", date: date }, refusal.fetch(:args))
  end

  def test_per_patient_order_puts_influenza_facts_after_exams_and_before_problems
    calls = render_rp801(
      exams: [ { "code" => "30", "visit" => "v1" } ],
      immunizations: [ { "cvx" => "150", "visit" => "v1" } ],
      contraindications: [ { "cvx" => "141", "reason" => "Anaphylaxis", "date" => Date.new(2020, 1, 1) } ],
      refusals: [ { "cvx" => "150", "reason" => "R", "date" => Date.new(2025, 10, 1) } ],
      problems: [ { "code" => "E11.9", "status" => "active", "entered" => Date.new(2018, 6, 15), "snomed_ct" => "44054006" } ]
    )
    methods = calls.select { |c| c.fetch(:parity_id) == "RP801" }.map { |c| c.fetch(:method) }
    imm_idx = methods.index(:seed_immunization)
    contra_idx = methods.index(:seed_contraindication)
    refusal_idx = methods.index(:seed_refusal)
    exam_idx = methods.index(:seed_exam)
    problem_idx = methods.index(:seed_problem)
    assert exam_idx < imm_idx, "immunization follows exams"
    assert imm_idx < contra_idx && contra_idx < refusal_idx && refusal_idx < problem_idx
  end

  def test_shipped_population_renders_the_six_influenza_patients_facts
    calls = RENDERER.new(POP.load).render
    immunizations = calls.select { |c| c.fetch(:method) == :seed_immunization }
    contras = calls.select { |c| c.fetch(:method) == :seed_contraindication }
    refusals = calls.select { |c| c.fetch(:method) == :seed_refusal }
    assert_equal %w[RP026 RP030 RP031], immunizations.map { |c| c.fetch(:parity_id) }.sort
    assert_equal [ "RP027" ], contras.map { |c| c.fetch(:parity_id) }
    assert_equal %w[RP028 RP029], refusals.map { |c| c.fetch(:parity_id) }.sort
  end

  private

  def render_rp801(**facts)
    data = YAML.safe_load_file(SEEDABLE_PATH, permitted_classes: [ Date ], aliases: false)
    patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
    facts.each { |key, rows| patient[key.to_s] = rows }
    RENDERER.new(POP.new(data)).render
  end
end
