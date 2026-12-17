# frozen_string_literal: true

require_relative "definitions_helpers"
require_relative "definitions_v25_helpers"

# Spec helpers for the HRSA UDS program record and the extractor's hrsa-uds 2025 release
# (rook#241, first slice). The 2025 UDS Manual PDF cannot be fetched by the factory, so its
# sha256, page count and text rendering are pending; these helpers cover only what needs no
# rendering: the program record, the provenance note, the extractor knowing hrsa-uds 2025 and
# failing closed, and the locks while 2025 is pending.
#
# Used by test/definitions/uds_*_test.rb and features/definitions. Nothing here depends on
# Minitest or Cucumber; nothing here changes the CRS DefinitionsSpec constants.
module DefinitionsUdsSpec
  D = DefinitionsSpec
  V25 = DefinitionsV25Spec
  REPO_ROOT = D::REPO_ROOT
  DEFINITIONS_ROOT = D::DEFINITIONS_ROOT
  PROGRAM = "hrsa-uds"
  RELEASE = "2025"
  CRS_PROGRAM = D::PROGRAM
  CRS_RELEASE = D::RELEASE
  PROGRAM_REL = "#{PROGRAM}/program.yaml".freeze
  CRS_PROGRAM_REL = "#{CRS_PROGRAM}/program.yaml".freeze
  PROGRAM_DIR = File.join(DEFINITIONS_ROOT, PROGRAM).freeze
  RELEASE_REL = "#{PROGRAM}/#{RELEASE}".freeze
  LOCK_REL = "#{PROGRAM}/#{RELEASE}.lock.json".freeze
  SOURCE_YAML_REL = "#{RELEASE_REL}/source.yaml".freeze

  # The program record, keys in this order with these exact values.
  PROGRAM_RECORD = {
    "schema_version" => "1",
    "kind" => "program",
    "program" => PROGRAM,
    "issuer" => "Health Resources and Services Administration, Bureau of Primary Health Care",
    "jurisdiction" => "US federal",
    "release_cadence" => "annual manual, one per calendar reporting year",
    "source_terms" => "US federal work, public domain"
  }.freeze

  # The shared lock pins exactly these once hrsa-uds is registered.
  SHARED_LOCKED_RELS = [ "LICENSE", "README.md", PROGRAM_REL, CRS_PROGRAM_REL, D::SCHEMA_REL ].sort.freeze

  SOURCE_DIR_REL = "docs/measures/evidence/hrsa-uds-2025/source"
  SOURCE_DIR = File.join(REPO_ROOT, SOURCE_DIR_REL).freeze
  PROVENANCE_REL = "#{SOURCE_DIR_REL}/PROVENANCE.md".freeze
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md").freeze
  PDF_NAME = "2025-uds-manual.pdf"
  RENDERING_NAME = "2025-uds-manual.txt"
  RENDERING = File.join(SOURCE_DIR, RENDERING_NAME).freeze
  URL = "https://bphc.hrsa.gov/sites/default/files/bphc/compliance/2025-uds-manual.pdf"
  PENDING = "pending"
  PDF_HEADING = D::PDF_HEADING
  TEXT_HEADING = D::TEXT_HEADING
  SHA256_ROW = D::SHA256_ROW
  # A short synthetic rendering: no manual structure at all.
  SYNTHETIC_RENDERING = "synthetic UDS manual rendering\f"
  OTHER_RENDERING = "some other synthetic UDS manual rendering\f"
  # Messages saying the extractor does not know hrsa-uds 2025.
  UNKNOWN = /unknown (?:program|release)/

  module_function

  # nil when Rook::Definitions and the UDS layout load, else a message.
  def api_load_problem
    problem = D.api_load_problem
    return problem if problem

    require "rook/uds/definitions"
    nil
  rescue LoadError, NameError => e
    "rook/uds/definitions could not be loaded (rook#241 not built yet): #{e.class}: #{e.message}"
  end

  # --- the program record ---------------------------------------------------------

  def program_path = File.join(DEFINITIONS_ROOT, PROGRAM_REL)

  # nil when definitions/hrsa-uds/program.yaml is committed, else a message.
  def program_problem
    return nil if File.file?(program_path)

    "definitions/#{PROGRAM_REL} is not committed (rook#241)"
  end

  def program_record = D.load_data(program_path)

  def crs_program_record = D.load_data(File.join(DEFINITIONS_ROOT, CRS_PROGRAM_REL))

  # Offenses of the program record against PROGRAM_RECORD: keys and their order, then each value.
  def program_record_offenses
    return [ program_problem ] if program_problem

    record = program_record
    return [ "#{PROGRAM_REL} is not a mapping" ] unless record.is_a?(Hash)

    offenses = []
    unless record.keys == PROGRAM_RECORD.keys
      offenses << "#{PROGRAM_REL} keys are #{record.keys.inspect}, not #{PROGRAM_RECORD.keys.inspect} in that order"
    end
    PROGRAM_RECORD.each do |key, value|
      offenses << "#{PROGRAM_REL} #{key} is #{record[key].inspect}, not #{value.inspect}" unless record[key] == value
    end
    offenses
  end

  # Data files of a program under definitions/, relative to definitions/.
  def program_data_rels(program) = D.data_rels(DEFINITIONS_ROOT).select { |rel| rel.start_with?("#{program}/") }

  # Every file under definitions/schema/, relative to definitions/.
  def schema_dir_rels = D.files_under(DEFINITIONS_ROOT).select { |rel| rel.start_with?("schema/") }

  def schema_text = File.read(D::SCHEMA_PATH, encoding: "UTF-8")

  # --- the provenance note ------------------------------------------------------------

  def provenance_problem
    return nil if File.file?(PROVENANCE)

    "#{PROVENANCE_REL} is not committed (rook#241)"
  end

  def section_lines(heading, path = PROVENANCE) = V25.section_lines(heading, path)

  def provenance_row(heading, field, path = PROVENANCE) = D.provenance_row(heading, field, path)

  def table_rows(heading, path = PROVENANCE) = V25.table_rows(heading, path)

  # A cell without surrounding backticks.
  def bare(cell) = cell.to_s.strip.delete_prefix("`").delete_suffix("`")

  # A copy of the UDS PROVENANCE.md with a rendering sha256 row reading `sha` under
  # "## The committed text rendering".
  def provenance_with_rendering_sha(sha)
    lines = File.read(PROVENANCE, encoding: "UTF-8").lines
    start = lines.index { |line| line.strip == TEXT_HEADING } or raise "#{PROVENANCE_REL} has no #{TEXT_HEADING.inspect} heading"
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

  # --- fixtures -----------------------------------------------------------------------

  # Writes the synthetic rendering alone into dir; returns its path.
  def write_synthetic_rendering(dir)
    rendering = File.join(dir, RENDERING_NAME)
    File.binwrite(rendering, SYNTHETIC_RENDERING)
    rendering
  end

  # A synthetic rendering and a provenance copy that pins a different sha256;
  # returns [rendering, provenance, expected_sha, actual_sha].
  def write_wrong_hash_fixture(dir)
    rendering = write_synthetic_rendering(dir)
    actual = Digest::SHA256.file(rendering).hexdigest
    expected = Digest::SHA256.hexdigest(OTHER_RENDERING)
    provenance = File.join(dir, "PROVENANCE.md")
    File.write(provenance, provenance_with_rendering_sha(expected))
    [ rendering, provenance, expected, actual ]
  end

  # A synthetic rendering and a provenance copy that pins its own sha256, so the hash
  # check passes; returns [rendering, provenance].
  def write_pinned_fixture(dir)
    rendering = write_synthetic_rendering(dir)
    provenance = File.join(dir, "PROVENANCE.md")
    File.write(provenance, provenance_with_rendering_sha(Digest::SHA256.file(rendering).hexdigest))
    [ rendering, provenance ]
  end

  # --- the repository -------------------------------------------------------------------

  def tracked_files = V25.tracked_files

  def committed_pdfs = V25.committed_pdfs

  def entries_under(dir) = V25.entries_under(dir)

  # --- running the extractor --------------------------------------------------------------

  def extract(out, **options)
    Rook::Definitions::Extract.call(program: PROGRAM, release: RELEASE, out: out, **options)
  end

  def run_cli(*args) = D.run_cli(*args)
end
