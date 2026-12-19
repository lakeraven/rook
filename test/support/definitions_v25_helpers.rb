# frozen_string_literal: true

require_relative "definitions_helpers"

# Spec helpers for the CRS v25.0 source record and the extractor's release 25.0
# (rook#233, first slice). The v25 text rendering is not committed yet, so these
# helpers cover only what needs no rendering: the provenance note, the extractor
# knowing release 25.0 and failing closed, and the locks while 25.0 is pending.
#
# Used by test/definitions/v25_*_test.rb and features/definitions. Nothing here
# depends on Minitest or Cucumber; nothing here changes the v26 DefinitionsSpec constants.
module DefinitionsV25Spec
  D = DefinitionsSpec
  REPO_ROOT = D::REPO_ROOT
  PROGRAM = D::PROGRAM
  RELEASE = "25.0"
  V26_RELEASE = D::RELEASE
  RELEASE_REL = "#{PROGRAM}/#{RELEASE}".freeze
  LOCK_REL = "#{PROGRAM}/#{RELEASE}.lock.json".freeze
  SOURCE_YAML_REL = "#{RELEASE_REL}/source.yaml".freeze
  EVIDENCE_LOCK = File.join(REPO_ROOT, "docs/measures/evidence/crs-v25/evidence.lock.json").freeze
  SOURCE_DIR = File.join(REPO_ROOT, "docs/measures/evidence/crs-v25/source").freeze
  PDF_NAME = "GPRAMeasuresV250.pdf"
  RENDERING_NAME = "GPRAMeasuresV250.txt"
  RENDERING = File.join(SOURCE_DIR, RENDERING_NAME).freeze
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md").freeze
  # The v25 PDF sha256 the evidence lock already records (spec_source.sha256).
  PDF_SHA256 = "0026f6e99a1872f7f5e28c7b356ca69a1ab6252c328555537df50302feeca429"
  PENDING = "pending"
  PDF_HEADING = D::PDF_HEADING
  TEXT_HEADING = D::TEXT_HEADING
  SHA256_ROW = D::SHA256_ROW
  SHA256_CELL = /\A`?([0-9a-f]{64})`?\z/
  # A short synthetic rendering: no CRS structure at all.
  SYNTHETIC_RENDERING = "synthetic v25 rendering\f"

  module_function

  def api_load_problem
    problem = D.api_load_problem
    return problem if problem

    require "rook/crs/definitions"
    nil
  rescue LoadError, NameError => e
    "rook/crs/definitions could not be loaded: #{e.class}: #{e.message}"
  end

  # --- the evidence lock and the provenance note ------------------------------

  def evidence_spec_source
    JSON.parse(File.read(EVIDENCE_LOCK, encoding: "UTF-8")).fetch("spec_source")
  end

  # nil when the v25 provenance note is committed, else a message naming it.
  def provenance_problem
    return nil if File.file?(PROVENANCE)

    "docs/measures/evidence/crs-v25/source/PROVENANCE.md is not committed (rook#233)"
  end

  # The lines of a "## " section of the provenance note (heading excluded).
  def section_lines(heading, path = PROVENANCE)
    lines = File.read(path, encoding: "UTF-8").lines
    start = lines.index { |line| line.strip == heading } or raise "#{path} has no #{heading.inspect} heading"
    lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }
  end

  # The value cell of the `field` row under `heading`, stripped.
  def provenance_row(heading, field, path = PROVENANCE) = D.provenance_row(heading, field, path)

  # The rows of a section's markdown table, as [field, value] pairs.
  def table_rows(heading, path = PROVENANCE)
    section_lines(heading, path).filter_map do |line|
      cells = line.strip.split("|").map(&:strip)
      next unless line.strip.start_with?("|") && cells.size >= 3
      next if cells[1].match?(/\A-+\z/) || cells[1] == "Field"

      [ cells[1], cells[2] ]
    end
  end

  # A copy of the v25 PROVENANCE.md with a rendering sha256 row reading `sha` under
  # "## The committed text rendering".
  def provenance_with_rendering_sha(sha)
    lines = File.read(PROVENANCE, encoding: "UTF-8").lines
    start = lines.index { |line| line.strip == TEXT_HEADING } or raise "PROVENANCE.md has no #{TEXT_HEADING.inspect} heading"
    stop = ((start + 1)...lines.size).find { |i| lines[i].start_with?("## ") } || lines.size
    last_row = (start...stop).select { |i| lines[i].start_with?("|") }.max
    row = "| sha256 | `#{sha}` |\n"
    if last_row
      lines.insert(last_row + 1, row)
    else
      lines.insert(start + 1, "\n| Field | Value |\n|---|---|\n#{row}")
    end
    lines.join
  end

  # Writes a synthetic rendering and a provenance copy that pins a different sha256 into
  # dir; returns [rendering, provenance, expected_sha, actual_sha].
  def write_wrong_hash_fixture(dir)
    rendering = File.join(dir, RENDERING_NAME)
    File.binwrite(rendering, SYNTHETIC_RENDERING)
    actual = Digest::SHA256.file(rendering).hexdigest
    expected = Digest::SHA256.hexdigest("some other v25 rendering\f")
    provenance = File.join(dir, "PROVENANCE.md")
    File.write(provenance, provenance_with_rendering_sha(expected))
    [ rendering, provenance, expected, actual ]
  end

  # Writes the synthetic rendering alone into dir; returns its path.
  def write_synthetic_rendering(dir)
    rendering = File.join(dir, RENDERING_NAME)
    File.binwrite(rendering, SYNTHETIC_RENDERING)
    rendering
  end

  # --- the repository -----------------------------------------------------------

  def tracked_files
    IO.popen([ "git", "-C", REPO_ROOT, "ls-files", "-z" ], &:read).split("\0")
  end

  # Tracked files that are PDFs, by name or by their first bytes.
  def committed_pdfs
    tracked_files.select do |rel|
      path = File.join(REPO_ROOT, rel)
      rel.downcase.end_with?(".pdf") ||
        (File.file?(path) && File.open(path, "rb") { |f| f.read(4) } == "%PDF")
    end
  end

  # --- running the extractor ----------------------------------------------------

  def extract(out, **options)
    Rook::Definitions::Extract.call(program: PROGRAM, release: RELEASE, out: out, **options)
  end

  def run_cli(*args) = D.run_cli(*args)

  def entries_under(dir)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).reject { |p| [ ".", ".." ].include?(File.basename(p)) }
  end
end
