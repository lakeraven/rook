# frozen_string_literal: true

# Steps for features/definitions/crs_v25_definitions.feature (rook#233, first slice).
# Reuses DefinitionsWorld (crs_v26_definitions_steps.rb) for assertions and scratch
# directories; step texts are distinct from the v26 steps.

require "fileutils"
require_relative "../../../test/support/definitions_v25_helpers"

module DefinitionsV25World
  V25 = DefinitionsV25Spec

  def v25_require_provenance!
    problem = V25.provenance_problem
    defs_assert problem.nil?, problem
  end

  def v25_run_extract(*options)
    defs_assert File.file?(DefinitionsSpec::CLI), "bin/measure-definitions is missing"
    @v25_out = File.join(defs_tmpdir, "out")
    FileUtils.mkdir_p(@v25_out)
    stdout, @v25_stderr, @v25_status = V25.run_cli("extract", V25::PROGRAM, V25::RELEASE, "--out", @v25_out, *options)
    @v25_output = "#{stdout}#{@v25_stderr}"
  end
end

World(DefinitionsV25World)

When("the v25 source record is read") do
  v25_require_provenance!
  @v25_spec_source = DefinitionsV25Spec.evidence_spec_source
end

Then("its PDF sha256 equals the spec_source hash in the v25 evidence lock") do
  cell = DefinitionsV25Spec.provenance_row(DefinitionsV25Spec::PDF_HEADING, "sha256")
  match = cell.match(/\A`([0-9a-f]{64})`\z/)
  defs_assert match, "the v25 PDF sha256 row is not a backticked 64-hex value: #{cell.inspect}"
  defs_assert match[1] == @v25_spec_source.fetch("sha256"), "the v25 PDF sha256 differs from the evidence lock's"
  defs_assert match[1] == DefinitionsV25Spec::PDF_SHA256, "the v25 PDF sha256 is not the pinned #{DefinitionsV25Spec::PDF_SHA256}"
end

Then("no PDF is committed anywhere in the repository") do
  pdfs = DefinitionsV25Spec.committed_pdfs
  defs_assert pdfs.empty?, "PDFs are committed:\n#{pdfs.join("\n")}"
end

Then("its URL and page count are recorded as pending") do
  %w[URL Pages].each do |field|
    value = DefinitionsV25Spec.provenance_row(DefinitionsV25Spec::PDF_HEADING, field)
    defs_assert value == DefinitionsV25Spec::PENDING, "the v25 #{field} row reads #{value.inspect}, not #{DefinitionsV25Spec::PENDING.inspect}"
  end
end

When("the extractor runs for release 25.0 without its rendering") do
  defs_assert !File.exist?(DefinitionsV25Spec::RENDERING), "the v25 rendering is committed; this scenario expects it pending"
  v25_run_extract
end

Given("a v25 rendering whose sha256 differs from its provenance record") do
  v25_require_provenance!
  @v25_rendering, @v25_provenance, @v25_expected_sha, @v25_actual_sha = DefinitionsV25Spec.write_wrong_hash_fixture(defs_tmpdir)
end

When("the extractor runs for release 25.0") do
  v25_run_extract("--rendering", @v25_rendering, "--provenance", @v25_provenance)
end

Then("the v25 extraction exits non-zero naming {string}") do |name|
  defs_assert !@v25_status.success?, "extract 25.0 exited 0:\n#{@v25_output}"
  defs_assert !@v25_stderr.include?("unknown release"), "release 25.0 is not known:\n#{@v25_stderr}"
  defs_assert @v25_stderr.include?(name), "stderr does not name #{name}:\n#{@v25_stderr}"
end

Then("the v25 extraction exits non-zero naming the expected and actual sha256") do
  defs_assert !@v25_status.success?, "extract 25.0 exited 0 on a rendering with the wrong hash:\n#{@v25_output}"
  defs_assert @v25_stderr.include?(@v25_expected_sha), "stderr does not name the expected sha256:\n#{@v25_stderr}"
  defs_assert @v25_stderr.include?(@v25_actual_sha), "stderr does not name the actual sha256:\n#{@v25_stderr}"
end

Then("the v25 extraction writes nothing") do
  defs_assert defs_nothing_written(@v25_out), "a refused v25 extraction wrote files"
end
