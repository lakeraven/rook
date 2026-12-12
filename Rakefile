# frozen_string_literal: true

require "bundler/setup"
require "bundler/gem_tasks"
require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "test"
  t.libs << "lib"
  t.test_files = FileList["test/**/*_test.rb"]
  t.verbose = false
end

task default: :test

# Cross-EHR parity table (rook#149). The harness is required inside the
# tasks so listing tasks does not load it.
module ParityTasks
  ROOT = File.expand_path(__dir__)
  module_function

  def report_dir = File.join(ROOT, "features/parity/report")

  def generation_args
    require_relative "features/parity/support/parity_population"
    require_relative "features/parity/support/population_renderer"
    require_relative "features/parity/support/parity_table"

    population = ParityHarness::ParityPopulation.load
    {
      population: population,
      renderings_root: ParityHarness::PopulationRenderer::DEFAULT_ROOT,
      golden_master_path: golden_master_path(population),
      causes_path: File.join(ROOT, "features/parity/mismatch_causes.yml")
    }
  end

  def render_platforms(population, root)
    renderer = ParityHarness::PopulationRenderer.new(population)
    ParityHarness::PopulationRenderer::PLATFORMS.each do |platform|
      renderer.render(platform, root: root)
    end
  end

  def golden_master_path(population)
    override = ENV.fetch("GOLDEN_MASTER", "")
    return override unless override.empty?

    ParityHarness::ParityTable.crs_golden_path(population)
  end

  def run
    yield
  rescue ParityHarness::ParityTable::Error, ArgumentError => error
    abort error.message
  end
end

namespace :parity do
  desc "Render the six platforms and write the cross-EHR parity table to features/parity/report"
  task :table do
    ParityTasks.run do
      args = ParityTasks.generation_args
      ParityTasks.render_platforms(args.fetch(:population), args.fetch(:renderings_root))
      ParityHarness::ParityTable.generate(**args).write(ParityTasks.report_dir)
    end
  end

  desc "Regenerate the cross-EHR parity table and abort when the committed report drifts"
  task :check do
    ParityTasks.run do
      args = ParityTasks.generation_args
      ParityTasks.render_platforms(args.fetch(:population), args.fetch(:renderings_root))
      ParityHarness::ParityTable.check!(committed_dir: ParityTasks.report_dir, **args)
    end
  end

  desc "Record the CRS golden master from the twin"
  task :record_golden do
    require_relative "features/parity/support/golden_master_recorder"

    recorder = ParityHarness::GoldenMasterRecorder
    population = ENV.fetch("GOLDEN_POPULATION", ParityHarness::ParityPopulation::DEFAULT_PATH)
    out_dir = ENV.fetch("GOLDEN_DIR", recorder::DEFAULT_DIR)
    begin
      golden = recorder.new(
        population_path: population,
        out_dir: out_dir,
        twin_image: ENV["ROOK_CRS_TWIN_IMAGE"]
      )
      path = golden.record
      puts path
      golden.omitted_measures.each do |label|
        puts "left out #{label}: no seeded patient in its CRS denominator"
      end
      golden.unmapped_measures.each do |label|
        puts "incomplete: #{label} has no CRS patient list mapped"
      end
      puts "complete: #{golden.complete? ? "yes" : "no"}"
    rescue recorder::Error => error
      abort error.message
    end
  end
end
