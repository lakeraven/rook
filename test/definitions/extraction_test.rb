# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# bin/measure-definitions extract ihs-crs 26.0 (rook#232): the committed output
# is exactly what the extractor writes, every run writes the same bytes, and any
# failure writes nothing.
class DefinitionsExtractionTest < Minitest::Test
  include DefinitionsTestHelpers

  def test_extraction_reproduces_the_committed_release_byte_for_byte
    require_definitions_api!
    with_tmpdir do |out|
      written = D.extract(out)
      assert_equal written.sort, written, "Extract.call returns the written paths sorted"
      assert_equal D.generated_rels, written, "the extractor writes the topics, populations, index, release JSON and lock"
      written.each do |rel|
        committed_path = definitions_path(rel)
        assert File.file?(committed_path), "definitions/#{rel} is written but not committed"
        assert File.binread(committed_path) == File.binread(File.join(out, rel)),
               "definitions/#{rel} differs from a fresh extraction: re-run bin/measure-definitions extract"
      end
    end
  end

  def test_no_stale_file_sits_in_the_committed_release
    hand_written = [ "#{D::RELEASE_REL}/source.yaml" ]
    on_disk = D.files_under(D::RELEASE_DIR).map { |rel| "#{D::RELEASE_REL}/#{rel}" }
    refute_empty on_disk, "definitions/#{D::RELEASE_REL}/ is not committed"
    expected = D.generated_rels.select { |rel| rel.start_with?("#{D::RELEASE_REL}/") } + hand_written
    assert_equal expected.sort, on_disk.sort
  end

  def test_two_runs_write_identical_bytes
    require_definitions_api!
    with_tmpdir do |first|
      with_tmpdir do |second|
        assert_equal D.extract(first), D.extract(second)
        assert_equal D.files_under(first), D.files_under(second)
        D.files_under(first).each do |rel|
          assert File.binread(File.join(first, rel)) == File.binread(File.join(second, rel)),
                 "#{rel} differs between two runs"
        end
      end
    end
  end

  def test_a_rendering_that_does_not_match_provenance_is_refused_naming_both_hashes
    require_definitions_api!
    with_tmpdir do |dir|
      rendering, provenance, expected, actual = D.write_mismatched_fixture(dir)
      refute_equal expected, actual
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      error = assert_raises(Rook::Definitions::ExtractionError) do
        D.extract(out, rendering: rendering, provenance: provenance)
      end
      assert_includes error.message, expected, "the message names the sha256 PROVENANCE.md records"
      assert_includes error.message, actual, "the message names the sha256 of the file read"
      assert_nothing_written(out)
    end
  end

  def test_a_topic_without_numerators_fails_naming_topic_and_subsection
    require_definitions_api!
    with_tmpdir do |dir|
      rendering, provenance = D.write_numberless_fixture(dir)
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      error = assert_raises(Rook::Definitions::ExtractionError) do
        D.extract(out, rendering: rendering, provenance: provenance)
      end
      refute_includes error.message, D.rendering_sha256, "the hash check must pass; the structure check fails"
      assert_includes error.message, "2.1.2 Diabetes: Glycemic Control"
      assert_includes error.message, "Numerators"
      assert_nothing_written(out)
    end
  end

  # Amendment: fail closed on numbering and on stray text, naming the section.
  def assert_tampered_extraction_fails(naming:)
    require_definitions_api!
    with_tmpdir do |dir|
      rendering, provenance = D.write_tampered_fixture(dir) { |text| yield text }
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      error = assert_raises(Rook::Definitions::ExtractionError) do
        D.extract(out, rendering: rendering, provenance: provenance)
      end
      refute_includes error.message, D.rendering_sha256, "the hash check must pass; the structure check fails"
      Array(naming).each { |needle| assert_match needle, error.message }
      assert_nothing_written(out)
    end
  end

  def test_an_out_of_sequence_item_number_fails_naming_section_and_number
    assert_tampered_extraction_fails(naming: [ /2\.1\.2\.4/, /(?<![\d.])5(?![\d.])/ ]) do |text|
      D.tamper(text, "          4. Good control: A1c less than (<) 8.", "          5. Good control: A1c less than (<) 8.")
    end
  end

  def test_a_stray_sentence_before_item_one_fails_naming_the_section
    assert_tampered_extraction_fails(naming: /2\.1\.2\.4/) do |text|
      D.tamper(text, "          1. Hemoglobin A1c documented during the Report Period.\n",
               "          Patients are counted once.\n          1. Hemoglobin A1c documented during the Report Period.\n")
    end
  end

  def test_a_stray_line_under_a_topic_heading_fails_naming_the_topic
    assert_tampered_extraction_fails(naming: /2\.4\.3/) do |text|
      D.tamper(text, "2.4.3     Colorectal Cancer Screening\n",
               "2.4.3     Colorectal Cancer Screening\n          Patients are counted once.\n")
    end
  end

  def test_a_heading_printed_with_one_space_is_still_recognised
    require_definitions_api!
    with_tmpdir do |dir|
      rendering, provenance = D.write_tampered_fixture(dir) do |text|
        D.tamper(text, "2.1.2.6   GPRA 2026 Target\n", "2.1.2.6 GPRA 2026 Target\n")
      end
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      D.extract(out, rendering: rendering, provenance: provenance)
      topic = D.load_data(File.join(out, D.topic_rel("diabetes-glycemic-control")))
      target = topic["target"]
      refute_nil target, "2.1.2.6 GPRA 2026 Target is a heading even with one space"
      assert_equal glycemic["target"].values_at("id", "section", "page", "pdf_page", "text"),
                   target.values_at("id", "section", "page", "pdf_page", "text")
      assert_equal glycemic["patient_lists"], topic["patient_lists"], "2.1.2.7 is not swallowed by the target"
    end
  end

  def test_an_unknown_program_or_release_is_refused_by_name
    require_definitions_api!
    with_tmpdir do |out|
      error = assert_raises(Rook::Definitions::ExtractionError) do
        Rook::Definitions::Extract.call(program: "no-such-program", release: D::RELEASE, out: out)
      end
      assert_includes error.message, "no-such-program"
      error = assert_raises(Rook::Definitions::ExtractionError) do
        Rook::Definitions::Extract.call(program: D::PROGRAM, release: "99.9", out: out)
      end
      assert_includes error.message, "99.9"
      assert_nothing_written(out)
    end
  end

  def test_extractor_version_is_a_string
    require_definitions_api!
    assert_kind_of String, Rook::Definitions::EXTRACTOR_VERSION
    refute_empty Rook::Definitions::EXTRACTOR_VERSION
  end

  def test_cli_extracts_into_out
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |out|
      _stdout, stderr, status = D.run_cli("extract", D::PROGRAM, D::RELEASE, "--out", out)
      assert status.success?, "extract must exit 0: #{stderr}"
      assert_equal D.generated_rels, D.files_under(out)
    end
  end

  def test_cli_refuses_a_mismatched_rendering_naming_both_hashes
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |dir|
      rendering, provenance, expected, actual = D.write_mismatched_fixture(dir)
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      _stdout, stderr, status = D.run_cli("extract", D::PROGRAM, D::RELEASE, "--out", out,
                                          "--rendering", rendering, "--provenance", provenance)
      refute status.success?, "a mismatched rendering must exit non-zero"
      assert_includes stderr, expected
      assert_includes stderr, actual
      assert_nothing_written(out)
    end
  end

  def test_cli_refuses_a_topic_without_numerators
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |dir|
      rendering, provenance = D.write_numberless_fixture(dir)
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      _stdout, stderr, status = D.run_cli("extract", D::PROGRAM, D::RELEASE, "--out", out,
                                          "--rendering", rendering, "--provenance", provenance)
      refute status.success?, "a topic without Numerators must exit non-zero"
      assert_includes stderr, "2.1.2 Diabetes: Glycemic Control"
      assert_includes stderr, "Numerators"
      assert_nothing_written(out)
    end
  end

  def test_cli_check_passes_on_the_committed_release
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    stdout, stderr, status = D.run_cli("check", D::PROGRAM, D::RELEASE)
    assert status.success?, "check must find the committed release current:\n#{stdout}#{stderr}"
  end
end
