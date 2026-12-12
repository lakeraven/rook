# frozen_string_literal: true

# Steps for features/harness/evidence_chain_v26.feature (rook#214).

require "fileutils"
require "json"
require "tmpdir"
require_relative "../../../test/support/evidence_chain"

module EvidenceChainHarnessWorld
  REPO_ROOT = File.expand_path("../../..", __dir__).freeze
  EVIDENCE_V26_DIR = File.join(REPO_ROOT, "docs/measures/evidence/crs-v26").freeze
  DOSSIER_DIR = File.join(REPO_ROOT, "docs/measures").freeze
  FEATURES_DIR = File.join(REPO_ROOT, "features/parity").freeze
  NON_DOSSIER_DOCS = %w[README.md fhir-mapping.md].freeze

  def harness_assert(condition, message)
    raise "harness assertion failed: #{message}" unless condition
  end

  def dossier_paths
    Dir[File.join(DOSSIER_DIR, "*.md")].reject { |p| NON_DOSSIER_DOCS.include?(File.basename(p)) }
  end

  def parity_feature_paths
    Dir[File.join(FEATURES_DIR, "*.feature")]
  end

  module_function :dossier_paths, :parity_feature_paths
end

World(EvidenceChainHarnessWorld)

Before do
  @evidence_tmp_v26 = nil
end

After do
  FileUtils.rm_rf(@evidence_tmp_v26) if @evidence_tmp_v26
end

When("the evidence lint runs") do
  lock_path = File.join(EvidenceChainHarnessWorld::EVIDENCE_V26_DIR, "evidence.lock.json")
  @v26_lock = JSON.parse(File.read(lock_path))
  paths = EvidenceChainHarnessWorld.dossier_paths + EvidenceChainHarnessWorld.parity_feature_paths
  harness_assert paths.any?, "expected dossiers and parity features to lint"
  @evidence_citation_paths = paths
  @evidence_citation_offenses = EvidenceChain.citation_offenses(paths, lock: @v26_lock)
end

Then(%r{\Aevery parity feature and dossier cites an extract under evidence/crs-v26\z}) do
  offenses = @evidence_citation_offenses || []
  harness_assert offenses.empty?,
                  "evidence citation lint must be clean:\n#{offenses.join("\n")}"
  (@evidence_citation_paths || []).each do |path|
    body = File.read(path)
    harness_assert body.match?(%r{evidence/crs-v26/spec/[\w-]+\.txt}),
                   "#{File.basename(path)} must cite evidence/crs-v26/spec/<extract>.txt"
  end
end

Given(%r{\Aan extract under evidence/crs-v26 whose checksum is not in evidence\.lock\.json\z}) do
  @evidence_tmp_v26 = Dir.mktmpdir("harness-v26-evidence-")
  dest = File.join(@evidence_tmp_v26, "crs-v26")
  FileUtils.cp_r(EvidenceChainHarnessWorld::EVIDENCE_V26_DIR, dest)
  spec_dir = File.join(dest, "spec")
  FileUtils.mkdir_p(spec_dir)
  @unpinned_extract_name = "harness-unpinned-extract.txt"
  File.write(
    File.join(spec_dir, @unpinned_extract_name),
    "[EVIDENCE EXTRACT — do not edit by hand]\n\nunpinned\n"
  )
end

When(%r{\Aevidence_lock_test\.rb runs\z}) do
  harness_assert @evidence_tmp_v26, "tmp v26 evidence tree missing"
  v26_copy = File.join(@evidence_tmp_v26, "crs-v26")
  @evidence_lock_offenses = EvidenceChain.lock_offenses(v26_copy)
end

Then("it fails naming the extract") do
  offenses = @evidence_lock_offenses || []
  name = @unpinned_extract_name || "extract"
  harness_assert offenses.any? { |msg| msg.include?(name) },
                  "lock lint must name #{name}:\n#{offenses.join("\n")}"
end
