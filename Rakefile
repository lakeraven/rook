# frozen_string_literal: true

require "bundler/setup"
require "bundler/gem_tasks"
require "rake/testtask"
require "open3"
require "digest"
require "pathname"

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
  RENDERING_KEY = "crs-v26/source/GPRAMeasuresV260.txt"
  LIST = File.join(EVIDENCE_DIR, "contact_omissions.json")
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md")
  PDF_SECTION = "## The published PDF (not committed)"
  TEXT_SECTION = "## The committed text rendering"
  SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  PDFTOTEXT_ROW = /^\|\s*pdftotext\s*\|\s*(.+?)\s*\|\s*$/
  module_function

  def provenance_section(heading)
    lines = File.read(PROVENANCE, encoding: "UTF-8").lines
    start = lines.index { |line| line.strip == heading }
    abort "PROVENANCE.md has no section #{heading.inspect}; stop" unless start
    lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }.join
  end

  def pdf_sha256_recorded
    row = provenance_section(PDF_SECTION).match(SHA256_ROW)
    abort "PROVENANCE.md has no sha256 row under #{PDF_SECTION.inspect}; stop" unless row
    row[1]
  end

  def pdftotext_recorded
    row = provenance_section(TEXT_SECTION).match(PDFTOTEXT_ROW)
    abort "PROVENANCE.md has no pdftotext row; stop" unless row
    row[1]
  end

  # `pdftotext -v` prints "pdftotext version 24.02.0" on stderr.
  def pdftotext_installed
    out, = Open3.capture2e("pdftotext", "-v")
    abort "pdftotext -v reported no version; stop" unless out.match?(/version\s+\S+/)
    "poppler #{out[/version\s+(\S+)/, 1]}"
  rescue Errno::ENOENT
    abort "pdftotext is not on PATH; install poppler-utils (PROVENANCE.md records #{pdftotext_recorded}); stop"
  end

  def rendering_sha256_recorded
    row = provenance_section(TEXT_SECTION).match(SHA256_ROW)
    abort "PROVENANCE.md has no sha256 row under #{TEXT_SECTION.inspect}; stop" unless row
    row[1]
  end

  # Omits with the rendering's entry, lints the result against the raw text, and
  # only then writes. Reports line numbers and the sha256, never text.
  def write_rendering(raw)
    entry = ContactOmission.entry(ContactOmission.load_list(LIST), RENDERING_KEY)
    omitted = ContactOmission.omit(raw, entry)
    offenses = ContactOmission.lint_file(RENDERING_KEY, omitted, entry, rendering: raw)
    abort "#{offenses.join("\n")}\nthe rendering is not clean; nothing written; stop" unless offenses.empty?

    File.binwrite(RENDERING, omitted)
    report_rendering(entry, omitted)
  rescue ContactOmission::Refused => error
    abort "#{error.message}; nothing written; stop"
  end

  def report_rendering(entry, omitted)
    sha256 = Digest::SHA256.hexdigest(omitted)
    recorded = rendering_sha256_recorded
    puts "replaced lines: #{entry['lines'].map { |item| item['line'] }.join(', ')}"
    puts "rendering sha256: #{sha256}"
    puts "#{sha256 == recorded ? 'equals' : 'does not equal'} the rendering sha256 recorded in PROVENANCE.md (#{recorded})"
  end

  # Omits one listed file in place with its entry.
  def omit_file(file)
    relative = Pathname.new(File.expand_path(file)).relative_path_from(Pathname.new(EVIDENCE_DIR)).to_s
    abort "#{file} is not under docs/measures/evidence; stop" if relative.start_with?("..")
    text = File.binread(file).force_encoding(Encoding::UTF_8)
    abort "#{relative} is not valid UTF-8 text; stop" unless text.valid_encoding?
    entry = ContactOmission.entry(ContactOmission.load_list(LIST), relative)
    omitted = ContactOmission.omit(text, entry)
    offenses = ContactOmission.lint_file(relative, omitted, entry, rendering: text)
    abort "#{offenses.join("\n")}\nnot clean; nothing written; stop" unless offenses.empty?

    File.binwrite(file, omitted)
    puts "#{relative}: replaced lines: #{entry['lines'].map { |item| item['line'] }.join(', ')}"
  rescue ContactOmission::Refused => error
    abort "#{error.message}; nothing written; stop"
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
    installed = EvidenceTasks.pdftotext_installed
    recorded = EvidenceTasks.pdftotext_recorded
    abort "pdftotext is #{installed}, PROVENANCE.md records #{recorded}; stop" unless installed == recorded
    EvidenceTasks.write_rendering(ContactOmission.pdf_text(pdf))
  end

  desc "Replace the listed owner and contact lines of a file with the omission marker (FILE=<path>)"
  task :omit_contacts do
    require_relative "test/support/contact_omission"

    EvidenceTasks.omit_file(EvidenceTasks.required_path("FILE"))
  end

  desc "Fail when a committed rendering or extract does not match the contact omission list"
  task :contact_lint do
    require_relative "test/support/contact_omission"

    offenses = ContactOmission.offenses(EvidenceTasks::EVIDENCE_DIR, list_path: EvidenceTasks::LIST)
    abort offenses.join("\n") unless offenses.empty?
    puts "no owner or contact lines under docs/measures/evidence"
  end
end

# Measure definitions as data (rook#232). The same code as bin/measure-definitions;
# PROGRAM and RELEASE default to the one release there is.
module DefinitionsTasks
  module_function

  def run(command, release: true)
    require "rook/definitions"
    require "rook/definition_programs"

    argv = release ? [ command, ENV.fetch("PROGRAM", "ihs-crs"), ENV.fetch("RELEASE", "26.0") ] : [ command ]
    status = Rook::Definitions::Cli.run(argv)
    abort unless status.zero?
  end
end

namespace :definitions do
  desc "Extract the definitions from the pinned rendering into definitions/ (PROGRAM, RELEASE)"
  task :extract do
    DefinitionsTasks.run("extract")
  end

  desc "Write definitions/definitions.lock.json, which pins the fixed set of shared files"
  task :lock do
    DefinitionsTasks.run("lock", release: false)
  end

  desc "Fail when the committed definitions differ from a fresh extraction or break a lock (PROGRAM, RELEASE)"
  task :check do
    DefinitionsTasks.run("check")
  end
end
