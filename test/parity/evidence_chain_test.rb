# frozen_string_literal: true

require "test_helper"
require "digest"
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

  def lock_path(dir)
    File.join(dir, "evidence.lock.json")
  end

  def read_lock(dir)
    JSON.parse(File.read(lock_path(dir)))
  end

  def write_lock(dir, lock)
    File.write(lock_path(dir), "#{JSON.pretty_generate(lock)}\n")
  end

  def relock_extract(dir, basename)
    path = File.join(dir, "spec", basename)
    lock = read_lock(dir)
    lock["extracts"][basename] = Digest::SHA256.file(path).hexdigest
    write_lock(dir, lock)
  end

  def glycemic_path(dir)
    File.join(dir, "spec", SAMPLE_EXTRACT)
  end

  def rendering_lines(dir)
    text = File.read(File.join(dir, "source", "GPRAMeasuresV260.txt"))
    EvidenceChain.split_lines(text)
  end

  def lines_range_from_header(header)
    line = header.each_line.find { |l| l.match?(/\ALines: \d+-\d+/) }
    fail "extract header missing Lines" unless line

    m = line.match(/\ALines: (\d+)-(\d+)/)
    [ m[1].to_i, m[2].to_i ]
  end

  def omitted_from_header(header)
    line = header.each_line.find { |l| l.start_with?("Omitted lines:") }&.chomp
    fail "extract header missing Omitted lines" unless line

    raw = line.sub(/\AOmitted lines: /, "")
    return [] if raw.match?(/\Anone(?:\s*\([^)]*\))?\s*\z/)

    raw.gsub(/\([^)]*\)/, "").scan(/\d+/).map(&:to_i)
  end

  def build_body_from_rendering(dir, first, last, omitted)
    src = rendering_lines(dir)
    kept = (first..last).reject { |n| omitted.include?(n) }
    "#{kept.map { |n| src[n - 1] }.join("\n")}\n"
  end

  def assert_lock_clean(dir, context = "")
    lock_offenses = EvidenceChain.lock_offenses(dir)
    assert_empty lock_offenses, "#{context}lock_offenses must be clean:\n#{lock_offenses.join("\n")}"
  end

  def assert_extract_offense(dir, basename)
    offenses = EvidenceChain.extract_offenses(dir)
    assert_offense_names(offenses, basename)
  end

  def mutate_glycemic(dir, header: nil, body: nil)
    original = File.read(glycemic_path(dir))
    orig_header, orig_body = original.split("\n\n", 2)
    header = orig_header if header.nil?
    body = orig_body if body.nil?
    File.write(glycemic_path(dir), "#{header.rstrip}\n\n#{body}")
    relock_extract(dir, SAMPLE_EXTRACT)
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

  # --- Rule A: body re-derivation with re-locked checksum (lock clean) ---
  def test_glycemic_body_one_character_edit_relocked
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      body = body.sub("glycemic", "glycemix")
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  # --- Rule B: owner contact omission ---
  def test_glycemic_owner_line_in_body_when_omitted_none
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, = original.split("\n\n", 2)
      first, last = lines_range_from_header(header)
      header = header.lines.map do |line|
        line.start_with?("Omitted lines:") ? "Omitted lines: none\n" : line
      end.join
      body = build_body_from_rendering(dir, first, last, [])
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
      assert offenses.any? { |msg| msg.include?("Owner") || msg.include?("466") },
             "expected owner-names omission offense, got:\n#{offenses.join("\n")}"
    end
  end

  def test_glycemic_omitted_lines_see_above_is_offense
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      header = header.lines.map do |line|
        line.start_with?("Omitted lines:") ? "Omitted lines: see above\n" : line
      end.join
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      offenses = EvidenceChain.extract_offenses(dir)
      assert_offense_names(offenses, SAMPLE_EXTRACT)
      assert offenses.any? { |msg| msg.include?("Omitted") },
             "expected Omitted lines offense, got:\n#{offenses.join("\n")}"
      refute offenses.any? { |msg| msg.include?("body does not match rendering") },
             "expected offense about Omitted lines, not body re-derivation:\n#{offenses.join("\n")}"
    end
  end

  # --- Rule C: section overrun in body ---
  def test_glycemic_lines_extend_into_next_section_heading
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, = original.split("\n\n", 2)
      first = 463
      last = 539
      omitted = [ 466 ]
      src = rendering_lines(dir)
      pages = EvidenceChain.pages_label(
        EvidenceChain.page_number(src, first),
        EvidenceChain.page_number(src, last)
      )
      header = header.lines.map do |line|
        case line.chomp
        when /\ALines: / then "Lines: #{first}-#{last}\n"
        when /\APages: / then "Pages: #{pages}\n"
        else line
        end
      end.join
      body = build_body_from_rendering(dir, first, last, omitted)
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  # --- Rule D: strict extract header ---
  def test_glycemic_duplicate_source_sha256_header_line
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      header = header.lines.flat_map do |line|
        next [ line ] unless line.start_with?("Source sha256:")

        [ line, line ]
      end.join
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  def test_glycemic_unknown_header_line
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      lines = header.lines
      insert_at = lines.index { |l| l.start_with?("Section:") }
      lines.insert(insert_at, "Archive: should-not-appear\n")
      mutate_glycemic(dir, header: lines.join, body: body)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  def test_glycemic_source_line_names_v250_pdf
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      header = header.lines.map do |line|
        line.start_with?("Source:") ? line.sub("V260", "V250") : line
      end.join
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  def test_glycemic_lines_header_zero_padded
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      header = header.lines.map do |line|
        line.start_with?("Lines:") ? "Lines: 0463-537\n" : line
      end.join
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  def test_glycemic_header_line_uses_crlf
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      crlf_header = header.lines.map { |line| "#{line.chomp}\r\n" }.join
      File.binwrite(glycemic_path(dir), "#{crlf_header}\n#{body}")
      relock_extract(dir, SAMPLE_EXTRACT)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  def test_glycemic_section_title_does_not_match_source_heading
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      header = header.lines.map do |line|
        if line.start_with?("Section:")
          "Section: 2.1.2 Diabetes: Glycemic Controll\n"
        else
          line
        end
      end.join
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  # --- Rule E: banner ---
  def test_glycemic_banner_line_altered
    with_v26_copy do |dir|
      original = File.read(glycemic_path(dir))
      header, body = original.split("\n\n", 2)
      header = header.sub("do not edit", "do not change")
      mutate_glycemic(dir, header: header, body: body)
      assert_lock_clean(dir)
      assert_extract_offense(dir, SAMPLE_EXTRACT)
    end
  end

  # --- Rule F: lock offenses ---
  def test_lock_empty_extracts_map
    with_v26_copy do |dir|
      lock = read_lock(dir)
      lock["extracts"] = {}
      write_lock(dir, lock)
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, EvidenceChain::LOCK_NAME)
    end
  end

  def test_lock_rogue_file_in_spec_subdirectory
    with_v26_copy do |dir|
      sub = File.join(dir, "spec", "sub")
      FileUtils.mkdir_p(sub)
      File.write(File.join(sub, "rogue.txt"), "not an extract\n")
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, "rogue.txt")
    end
  end

  def test_lock_symlink_under_spec
    with_v26_copy do |dir|
      spec = File.join(dir, "spec")
      File.symlink("depression-screening.txt", File.join(spec, "symlink-extract.txt"))
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, "symlink-extract.txt")
    end
  end

  def test_lock_text_rendering_file_must_be_relative_source_path
    with_v26_copy do |dir|
      lock = read_lock(dir)
      lock["spec_source"]["text_rendering"]["file"] = "/etc/GPRAMeasuresV260.txt"
      write_lock(dir, lock)
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, EvidenceChain::LOCK_NAME)
    end
  end

  def test_lock_pinned_extract_missing_on_disk
    with_v26_copy do |dir|
      File.delete(File.join(dir, "spec", "depression-screening.txt"))
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, "depression-screening.txt")
    end
  end

  def test_lock_spec_source_sha256_wrong_vs_provenance
    with_v26_copy do |dir|
      lock = read_lock(dir)
      lock["spec_source"]["sha256"] = "0" * 64
      write_lock(dir, lock)
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, EvidenceChain::LOCK_NAME)
    end
  end

  def test_lock_text_rendering_bytes_differ_from_lock
    with_v26_copy do |dir|
      path = File.join(dir, "source", "GPRAMeasuresV260.txt")
      File.open(path, "ab") { |io| io.write("x") }
      offenses = EvidenceChain.lock_offenses(dir)
      assert_offense_names(offenses, "GPRAMeasuresV260.txt")
    end
  end

  def test_provenance_pdf_and_text_sha256_rows_swapped
    with_v26_copy do |dir|
      path = File.join(dir, "source", "PROVENANCE.md")
      text = File.read(path)
      pdf_sha = text[EvidenceChain::SHA256_ROW, 1]
      text_sha = text.scan(EvidenceChain::SHA256_ROW).map { |row| row[0] }[1]
      swapped = text.sub("`#{pdf_sha}`", "`TMP_PDF_PLACEHOLDER`")
                    .sub("`#{text_sha}`", "`#{pdf_sha}`")
                    .sub("`TMP_PDF_PLACEHOLDER`", "`#{text_sha}`")
      File.write(path, swapped)
      offenses = EvidenceChain.lock_offenses(dir)
      assert offenses.any? { |msg| msg.include?(EvidenceChain::LOCK_NAME) || msg.include?("PROVENANCE.md") },
             "expected provenance mismatch offense, got:\n#{offenses.join("\n")}"
    end
  end

  # --- Rule G: citations ---
  def test_citation_v25_backticked_path_with_not_superseded_parenthetical
    body = <<~MD
      `evidence/crs-v#{25}/spec/populations.txt` (not superseded)
      evidence/crs-v26/spec/populations.txt
    MD
    with_tmp_citation_file("tmp-dossier.md", body) do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "tmp-dossier.md")
    end
  end

  def test_citation_v25_prose_superseded_without_literal_marker
    body = <<~MD
      `evidence/crs-v#{25}/spec/populations.txt` (current; this superseded the v24 text)
      evidence/crs-v26/spec/populations.txt
    MD
    with_tmp_citation_file("tmp-dossier.md", body) do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "tmp-dossier.md")
    end
  end

  def test_citation_path_with_parent_directory_segment
    body = <<~MD
      See evidence/crs-v26/../crs-v26/spec/populations.txt
      evidence/crs-v26/spec/populations.txt
    MD
    with_tmp_citation_file("tmp-dossier.md", body) do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "tmp-dossier.md")
      assert offenses.any? { |msg| msg.include?("..") },
             "expected parent-directory segment offense, got:\n#{offenses.join("\n")}"
    end
  end

  def test_citation_stem_must_match_locked_extract_name
    with_tmp_citation_file("depression-screening.md",
                           "evidence/crs-v26/spec/populations.txt\n") do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "depression-screening.md")
    end
  end

  def test_citation_stem_matching_feature_citing_own_extract_is_clean
    body = <<~FEATURE
      evidence/crs-v26/spec/depression-screening.txt
      evidence/crs-v26/spec/populations.txt
    FEATURE
    with_tmp_citation_file("depression_screening.feature", body) do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_empty offenses, offenses.join("\n")
    end
  end

  def test_citation_orig_suffix_does_not_count_as_extract
    body = "evidence/crs-v26/spec/populations.txt.orig\n"
    with_tmp_citation_file("tmp-dossier.md", body) do |path|
      offenses = EvidenceChain.citation_offenses([ path ], lock: v26_lock)
      assert_offense_names(offenses, "tmp-dossier.md")
    end
  end
end
