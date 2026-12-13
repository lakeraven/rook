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

# Contact omission for committed CRS renderings and extracts (rook#245). The
# support file is required inside the tasks so listing tasks does not load it.
module EvidenceTasks
  ROOT = File.expand_path(__dir__)
  EVIDENCE_DIR = File.join(ROOT, "docs/measures/evidence")
  SOURCE_DIR = File.join(EVIDENCE_DIR, "crs-v26/source")
  RENDERING = File.join(SOURCE_DIR, "GPRAMeasuresV260.txt")
  PDF_SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  module_function

  def pdf_sha256_recorded
    File.read(File.join(SOURCE_DIR, "PROVENANCE.md")).match(PDF_SHA256_ROW)[1]
  end

  def required_path(name)
    path = ENV.fetch(name, "")
    abort "#{name}=<path> is required" if path.empty?
    abort "#{name} does not name a file: #{path}" unless File.file?(path)
    path
  end
end

namespace :evidence do
  desc "Render the CRS v26 PDF with pdftotext and omit owner and contact lines (PDF=<path>)"
  task :render_v26 do
    require "digest"
    require_relative "test/support/contact_omission"

    pdf = EvidenceTasks.required_path("PDF")
    abort "PDF sha256 does not match PROVENANCE.md; stop" unless Digest::SHA256.file(pdf).hexdigest == EvidenceTasks.pdf_sha256_recorded
    File.write(EvidenceTasks::RENDERING, ContactOmission.render(pdf))
  end

  desc "Replace owner and contact lines in a text file with the omission marker (FILE=<path>)"
  task :omit_contacts do
    require_relative "test/support/contact_omission"

    file = EvidenceTasks.required_path("FILE")
    File.write(file, ContactOmission.omit(File.read(file)))
  end

  desc "Fail when a committed rendering or extract carries an owner or contact line"
  task :contact_lint do
    require_relative "test/support/contact_omission"

    offenses = ContactOmission.offenses(EvidenceTasks::EVIDENCE_DIR)
    abort offenses.join("\n") unless offenses.empty?
    puts "no owner or contact lines under docs/measures/evidence"
  end
end
