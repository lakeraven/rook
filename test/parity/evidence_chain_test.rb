# frozen_string_literal: true

require "test_helper"
require "json"
require "fileutils"
require "tmpdir"
require_relative "../support/evidence_chain"

class EvidenceChainTest < Minitest::Test
  EVIDENCE_V26_DIR = File.expand_path("../../docs/measures/evidence/crs-v26", __dir__).freeze
  SAMPLE_EXTRACT = "diabetes-glycemic-control.txt"

  def v26_lock
    @v26_lock ||= JSON.parse(File.read(File.join(EVIDENCE_V26_DIR, "evidence.lock.json")))
  end

  def with_v26_copy
    parent = Dir.mktmpdir("evidence-chain-")
    dest = File.join(parent, "crs-v26")
    FileUtils.cp_r(EVIDENCE_V26_DIR, dest)
    yield dest
  ensure
    FileUtils.rm_rf(parent)
  end

  def with_tmp_citation_file(basename, body)
    dir = Dir.mktmpdir("evidence-cite-")
    path = File.join(dir, basename)
    File.write(path, body)
    yield path
  ensure
    FileUtils.rm_rf(dir)
  end

  def assert_offense_names(offenses, basename)
    refute_empty offenses, "expected an offense naming #{basename}"
    assert offenses.any? { |msg| msg.include?(basename) },
           "expected offense to name #{basename}, got:\n#{offenses.join("\n")}"
  end

  def test_extra_unpinned_extract_in_spec
    with_v26_copy do |dir|
      spec_dir = File.join(dir, "spec")
      FileUtils.mkdir_p(spec_dir)
      name = "unpinned-extra.txt"
      File.write(File.join(spec_dir, name), "[EVIDENCE EXTRACT — do not edit by hand]\n\nbody\n")
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, name)
    end
  end

  def test_edited_extract_checksum_mismatch
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      File.write(path, File.read(path) + "# tamper\n", mode: "a")
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_extract_pages_header_off_by_one
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      body = File.read(path)
      body = body.sub(/^Pages: (.+)$/m) do
        pages = Regexp.last_match(1)
        if pages =~ /\A(\d+)-(\d+)\z/
          first = Regexp.last_match(1).to_i
          last = Regexp.last_match(2).to_i
          "Pages: #{first - 1}-#{last}"
        else
          n = pages.to_i
          "Pages: #{n - 1}"
        end
      end
      File.write(path, body)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_extract_lines_range_stops_short_of_section_end
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      body = File.read(path)
      body = body.sub(/^Lines: (\d+)-(\d+)$/m) do
        first = Regexp.last_match(1)
        last = Regexp.last_match(2).to_i - 1
        "Lines: #{first}-#{last}"
      end
      File.write(path, body)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_non_owner_omitted_line
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      body = File.read(path)
      unless body.match?(/^Omitted lines: none/m)
        body = body.sub(/^Omitted lines: .+$/m, "Omitted lines: 99999 (bogus)")
      else
        body = body.sub(/^Omitted lines: none/m, "Omitted lines: 99999 (bogus)")
      end
      File.write(path, body)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_wrong_source_sha256_in_extract_header
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      body = File.read(path)
      body = body.sub(/^Source sha256: \h{64}$/m, "Source sha256: #{'0' * 64}")
      File.write(path, body)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_citation_cites_v25_populations_without_superseded
    with_tmp_citation_file("tmp-dossier.md", "See evidence/crs-v25/spec/populations.txt\n") do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "tmp-dossier.md")
    end
  end

  def test_citation_v25_superseded_plus_valid_v26_is_clean
    body = <<~MD
      Old evidence/crs-v25/spec/populations.txt (superseded)
      Current evidence/crs-v26/spec/populations.txt
    MD
    with_tmp_citation_file("tmp-dossier.md", body) do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_empty offenses, offenses.join("\n")
    end
  end

  def test_citation_names_v26_extract_not_in_lock
    with_tmp_citation_file("tmp-dossier.md", "See evidence/crs-v26/spec/not-in-lock.txt\n") do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "tmp-dossier.md")
    end
  end

  def test_citation_missing_any_v26_extract
    with_tmp_citation_file("tmp-dossier.md", "No evidence citation here.\n") do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "tmp-dossier.md")
    end
  end
end
