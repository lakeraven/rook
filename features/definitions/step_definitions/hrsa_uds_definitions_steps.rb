# frozen_string_literal: true

# Steps for features/definitions/hrsa_uds_definitions.feature (rook#241, first slice).
# Reuses DefinitionsWorld (crs_v26_definitions_steps.rb) for assertions and scratch
# directories; step texts are distinct from the CRS steps.

require "fileutils"
require "json"
require_relative "../../../test/support/definitions_uds_helpers"

module DefinitionsUdsWorld
  UDS = DefinitionsUdsSpec

  def uds_require_provenance!
    problem = UDS.provenance_problem
    defs_assert problem.nil?, problem
  end

  def uds_require_api!
    problem = UDS.api_load_problem
    defs_assert problem.nil?, problem
  end

  def uds_run_extract(*options)
    defs_assert File.file?(DefinitionsSpec::CLI), "bin/measure-definitions is missing"
    @uds_out = File.join(defs_tmpdir, "out")
    FileUtils.mkdir_p(@uds_out)
    stdout, @uds_stderr, @uds_status = UDS.run_cli("extract", UDS::PROGRAM, UDS::RELEASE, "--out", @uds_out, *options)
    @uds_output = "#{stdout}#{@uds_stderr}"
  end

  def uds_assert_refused
    defs_assert !@uds_status.success?, "extract #{UDS::PROGRAM} #{UDS::RELEASE} exited 0:\n#{@uds_output}"
    defs_assert !@uds_stderr.match?(UDS::UNKNOWN), "#{UDS::PROGRAM} #{UDS::RELEASE} is not known:\n#{@uds_stderr}"
  end

  def uds_offenses(root)
    uds_require_api!
    Rook::Definitions::Lock.offenses(root)
  end
end

World(DefinitionsUdsWorld)

# --- the schema stays program-neutral ------------------------------------------------

When("the schema test runs over ihs-crs and hrsa-uds") do
  defs_require_json_schemer!
  @uds_schema_rels = DefinitionsUdsSpec.schema_dir_rels
  @uds_program_rels = [ DefinitionsUdsSpec::CRS_PROGRAM, DefinitionsUdsSpec::PROGRAM ].to_h do |program|
    [ program, DefinitionsUdsSpec.program_data_rels(program) ]
  end
end

Then("both validate against the same schema version") do
  defs_assert @uds_schema_rels == [ DefinitionsSpec::SCHEMA_REL ],
              "definitions/schema/ holds #{@uds_schema_rels.inspect}, not only #{DefinitionsSpec::SCHEMA_REL}"
  @uds_program_rels.each do |program, rels|
    defs_assert rels.any?, "definitions/#{program}/ holds no data files to validate"
    offenses = DefinitionsSpec.schema_offenses(DefinitionsSpec::DEFINITIONS_ROOT, only: rels)
    defs_assert offenses.empty?, "#{program} schema offenses:\n#{offenses.first(40).join("\n")}"
    versions = rels.map { |rel| DefinitionsSpec.load_data(File.join(DefinitionsSpec::DEFINITIONS_ROOT, rel))["schema_version"] }.uniq
    defs_assert versions == [ "1" ], "#{program} data files have schema versions #{versions.inspect}, not [\"1\"]"
  end
end

Then("the schema names neither HRSA nor UDS") do
  text = DefinitionsUdsSpec.schema_text
  found = [ "UDS", "HRSA", "hrsa-uds" ].select { |word| text.include?(word) }
  defs_assert found.empty?, "the schema names #{found.inspect}; it must not assume a program"
end

# --- the program record -----------------------------------------------------------------

When("the hrsa-uds program record is read") do
  problem = DefinitionsUdsSpec.program_problem
  defs_assert problem.nil?, problem
end

Then("it records the HRSA issuer, US federal jurisdiction, annual manual cadence and public-domain terms") do
  offenses = DefinitionsUdsSpec.program_record_offenses
  offenses += DefinitionsSpec.yaml_style_offenses(DefinitionsUdsSpec.program_path, DefinitionsUdsSpec::PROGRAM_REL)
  defs_assert offenses.empty?, offenses.join("\n")
end

Then("definitions\\/hrsa-uds holds no 2025 release yet") do
  files = DefinitionsSpec.files_under(DefinitionsUdsSpec::PROGRAM_DIR)
  defs_assert files == [ "program.yaml" ], "definitions/hrsa-uds/ holds #{files.inspect}, not only program.yaml"
end

# --- the provenance note ------------------------------------------------------------------

When("the UDS 2025 provenance note is read") do
  uds_require_provenance!
end

Then("it names the 2025 Uniform Data System manual at its HRSA URL") do
  row = ->(field) { DefinitionsUdsSpec.provenance_row(DefinitionsUdsSpec::PDF_HEADING, field) }
  title = row.call("Title")
  defs_assert title.include?("Uniform Data System") && title.include?("2025"), "the Title row reads #{title.inspect}"
  defs_assert row.call("Publisher").include?("Health Resources and Services Administration"), "the Publisher is not HRSA"
  defs_assert row.call("File") == "`#{DefinitionsUdsSpec::PDF_NAME}`", "the File row does not name #{DefinitionsUdsSpec::PDF_NAME}"
  url = DefinitionsUdsSpec.bare(row.call("URL"))
  defs_assert url == DefinitionsUdsSpec::URL, "the URL row reads #{url.inspect}, not #{DefinitionsUdsSpec::URL}"
end

Then("its UDS page count and PDF sha256 are recorded as pending") do
  %w[Pages sha256].each do |field|
    value = DefinitionsUdsSpec.provenance_row(DefinitionsUdsSpec::PDF_HEADING, field)
    defs_assert value == DefinitionsUdsSpec::PENDING, "the #{field} row reads #{value.inspect}, not #{DefinitionsUdsSpec::PENDING.inspect}"
  end
end

Then("it records no sha256 for the UDS text rendering") do
  section = DefinitionsUdsSpec.section_lines(DefinitionsUdsSpec::TEXT_HEADING).join
  defs_assert section.include?(DefinitionsUdsSpec::RENDERING_NAME), "the rendering section does not name #{DefinitionsUdsSpec::RENDERING_NAME}"
  defs_assert DefinitionsUdsSpec.table_rows(DefinitionsUdsSpec::TEXT_HEADING).none? { |field, _| field == "sha256" },
              "the rendering is pending; its section must record no sha256"
  defs_assert !File.exist?(DefinitionsUdsSpec::RENDERING), "#{DefinitionsUdsSpec::RENDERING_NAME} is committed"
end

# --- extraction --------------------------------------------------------------------------

When("the extractor runs for hrsa-uds 2025 without its rendering") do
  defs_assert !File.exist?(DefinitionsUdsSpec::RENDERING), "the UDS rendering is committed; this scenario expects it pending"
  uds_run_extract
end

Given("a synthetic UDS rendering and the committed UDS provenance note") do
  uds_require_provenance!
  @uds_rendering = DefinitionsUdsSpec.write_synthetic_rendering(defs_tmpdir)
  @uds_provenance = DefinitionsUdsSpec::PROVENANCE
end

Given("a UDS rendering whose sha256 differs from its provenance record") do
  uds_require_provenance!
  @uds_rendering, @uds_provenance, @uds_expected_sha, @uds_actual_sha = DefinitionsUdsSpec.write_wrong_hash_fixture(defs_tmpdir)
end

Given("a synthetic UDS rendering pinned by its provenance record") do
  uds_require_provenance!
  @uds_rendering, @uds_provenance = DefinitionsUdsSpec.write_pinned_fixture(defs_tmpdir)
end

When("the extractor runs for hrsa-uds 2025") do
  uds_run_extract("--rendering", @uds_rendering, "--provenance", @uds_provenance)
end

Then("the UDS extraction exits non-zero naming {string}") do |name|
  uds_assert_refused
  defs_assert @uds_stderr.include?(name), "stderr does not name #{name}:\n#{@uds_stderr}"
end

Then("the UDS extraction exits non-zero saying the note records no sha256") do
  uds_assert_refused
  defs_assert @uds_stderr.match?(/records no sha256/), "stderr does not say the note records no sha256:\n#{@uds_stderr}"
end

Then("the UDS extraction exits non-zero naming the expected and actual sha256") do
  uds_assert_refused
  defs_assert @uds_stderr.include?(@uds_expected_sha), "stderr does not name the expected sha256:\n#{@uds_stderr}"
  defs_assert @uds_stderr.include?(@uds_actual_sha), "stderr does not name the actual sha256:\n#{@uds_stderr}"
end

Then("the UDS extraction exits non-zero naming the program or release") do
  uds_assert_refused
  defs_assert @uds_stderr.match?(/hrsa-uds|2025/), "stderr names neither hrsa-uds nor 2025:\n#{@uds_stderr}"
end

Then("the UDS extraction writes nothing") do
  defs_assert defs_nothing_written(@uds_out), "a refused UDS extraction wrote files"
end

# --- locks --------------------------------------------------------------------------------

Given("a scratch copy of definitions locked by the tool") do
  defs_assert File.file?(DefinitionsSpec::CLI), "bin/measure-definitions is missing"
  @uds_copy = DefinitionsSpec.copy_definitions(defs_tmpdir)
  _stdout, stderr, status = DefinitionsSpec.run_cli("lock", "--root", @uds_copy)
  defs_assert status.success?, "lock --root exited non-zero:\n#{stderr}"
end

Then("its shared lock pins {string}") do |rel|
  keys = JSON.parse(File.read(File.join(@uds_copy, DefinitionsSpec::SHARED_LOCK_REL), encoding: "UTF-8")).fetch("files").keys
  defs_assert keys.include?(rel), "the shared lock pins #{keys.inspect}, not #{rel}"
end

Then("a hand edit to {string} in the copy is named by the lock check") do |rel|
  path = File.join(@uds_copy, rel)
  defs_assert File.file?(path), "#{rel} is missing from the copy"
  File.open(path, "a") { |file| file.write("\n") }
  offenses = uds_offenses(@uds_copy)
  defs_assert offenses.any? { |o| o.include?(rel) && o.include?("differs from the checksum") },
              "a hand edit to #{rel} is not named:\n#{offenses.join("\n")}"
end

Then("a file at {string} in the copy is named as not listed in any lock") do |rel|
  path = File.join(@uds_copy, rel)
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, "schema_version: \"1\"\nkind: \"source\"\ntitle: \"Synthetic UDS source\"\n")
  offenses = uds_offenses(@uds_copy)
  defs_assert offenses.any? { |o| o.include?(rel) && o.include?("is not listed in any lock") },
              "#{rel} is not named as unlisted:\n#{offenses.join("\n")}"
end
