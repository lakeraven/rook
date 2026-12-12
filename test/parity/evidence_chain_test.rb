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

  def assert_single_line_changed(original, modified, line_match)
    orig_lines = original.lines
    mod_lines = modified.lines
    assert_equal orig_lines.size, mod_lines.size
    changed = orig_lines.zip(mod_lines).each_with_index.select { |(a, b), _| a != b }
    assert_equal 1, changed.size, "expected exactly one changed line, got #{changed.size}"
    changed_line = changed.first[0][1].chomp
    assert changed_line.match?(line_match), "expected changed line to match #{line_match}, got: #{changed_line}"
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

      File.write(path, "# tamper\n", mode: "a")
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_extract_pages_header_off_by_one
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      original = File.read(path)
      modified = original.lines.map do |line|
        chomped = line.chomp
        if (m = chomped.match(/\APages: (\d+)(?:-(\d+))?$/))
          first = m[1].to_i
          last = m[2]
          new_line = last ? "Pages: #{first - 1}-#{last}" : "Pages: #{first - 1}"
          "#{new_line}\n"
        else
          line
        end
      end.join
      assert_single_line_changed(original, modified, /\APages: /)
      File.write(path, modified)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_extract_lines_range_stops_short_of_section_end
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      body = File.read(path)
      body = body.lines.map do |line|
        chomped = line.chomp
        if (m = chomped.match(/\ALines: (\d+)-(\d+)$/))
          first = m[1]
          last = m[2].to_i - 1
          "Lines: #{first}-#{last}\n"
        else
          line
        end
      end.join
      File.write(path, body)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_non_owner_omitted_line
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      original = File.read(path)
      lines_match = original.each_line.find { |l| l.match?(/\ALines: (\d+)-(\d+)$/) }
      assert lines_match, "extract header must declare Lines: first-last"
      first = lines_match[/\ALines: (\d+)-/, 1].to_i
      last = lines_match[/-(\d+)$/, 1].to_i
      omit_line = first + 1
      rendering_path = File.join(dir, "source", "GPRAMeasuresV260.txt")
      assert File.exist?(rendering_path), "text rendering required to locate omitted-line body text"
      source_line = File.readlines(rendering_path, chomp: true)[omit_line - 1]

      header, body = original.split("\n\n", 2)
      refute_nil body, "extract must have a header and body"
      omitted_header = header.each_line.find { |l| l.start_with?("Omitted lines:") }.chomp
      already_omitted = if omitted_header =~ /\AOmitted lines: none\b/
        []
      else
        omitted_header.sub(/\AOmitted lines: /, "").sub(/\s*\(.*\z/, "").scan(/\d+/).map(&:to_i)
      end
      refute_includes already_omitted, omit_line
      new_omitted = if already_omitted.empty?
        "Omitted lines: #{omit_line} (test)"
      else
        rest = omitted_header.sub(/\AOmitted lines: /, "")
        "Omitted lines: #{rest}, #{omit_line} (test)"
      end
      header = header.lines.map do |line|
        line.start_with?("Omitted lines:") ? "#{new_omitted}\n" : line
      end.join

      rendering_lines = File.readlines(rendering_path, chomp: true)
      body_lines = (first..last).reject { |n| already_omitted.include?(n) }.map { |n| rendering_lines[n - 1] }
      delete_at = body_lines.index(source_line)
      refute_nil delete_at, "body must still contain source line #{omit_line}"
      body_lines.delete_at(delete_at)
      File.write(path, "#{header.chomp}\n\n#{body_lines.join("\n")}\n")
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_wrong_source_sha256_in_extract_header
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      body = File.read(path)
      body = body.lines.map do |line|
        if line.chomp.match?(/\ASource sha256: \h{64}$/)
          "Source sha256: #{'0' * 64}\n"
        else
          line
        end
      end.join
      File.write(path, body)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
    end
  end

  def test_citation_cites_v25_populations_without_superseded
    body = <<~MD
      See evidence/crs-v#{25}/spec/populations.txt
      Current evidence/crs-v26/spec/populations.txt
    MD
    with_tmp_citation_file("tmp-dossier.md", body) do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "tmp-dossier.md")
      assert offenses.any? { |msg| msg.include?("v25") || msg.include?("crs-v" + "25") }, # superseded history naming
             "expected offense to name v25 as current, got:\n#{offenses.join("\n")}"
    end
  end

  def test_extract_section_header_wrong_section_number
    with_v26_copy do |dir|
      path = File.join(dir, "spec", SAMPLE_EXTRACT)
      assert File.exist?(path), "#{SAMPLE_EXTRACT} must exist under v26 spec"

      body = File.read(path)
      body = body.lines.map do |line|
        line.start_with?("Section:") ? line.sub("2.1.2", "2.1.3") : line
      end.join
      File.write(path, body)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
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
