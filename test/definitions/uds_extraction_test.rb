# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"
require_relative "../support/definitions_uds_helpers"

# The extractor knows hrsa-uds 2025 and fails closed while its rendering is pending
# (rook#241, first slice). With no committed rendering, a provenance note that records no
# rendering sha256, a rendering whose sha256 differs from the one recorded, or a pinned
# rendering that is not a recognised UDS manual, it exits non-zero and writes nothing.
class DefinitionsUdsExtractionTest < Minitest::Test
  include DefinitionsTestHelpers

  U = DefinitionsUdsSpec

  def require_uds_api!
    problem = U.api_load_problem
    flunk problem if problem
  end

  def require_provenance!
    problem = U.provenance_problem
    flunk problem if problem
  end

  def assert_empty_dir(dir)
    assert_empty U.entries_under(dir), "a refused extraction must write nothing under #{dir}"
  end

  def scratch_out(dir)
    out = File.join(dir, "out")
    FileUtils.mkdir_p(out)
    out
  end

  # Runs `extract hrsa-uds 2025 --out out *options`; asserts it exits non-zero, knows the
  # release, and writes nothing. Returns stderr.
  def refused_cli_extract(out, *options)
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    stdout, stderr, status = U.run_cli("extract", U::PROGRAM, U::RELEASE, "--out", out, *options)
    refute status.success?, "extract #{U::PROGRAM} #{U::RELEASE} must exit non-zero:\n#{stdout}#{stderr}"
    refute_match U::UNKNOWN, stderr, "#{U::PROGRAM} #{U::RELEASE} must be known to the extractor"
    assert_empty_dir(out)
    stderr
  end

  def refused_api_extract(out, **options)
    require_uds_api!
    error = assert_raises(Rook::Definitions::ExtractionError) { U.extract(out, **options) }
    refute_match U::UNKNOWN, error.message, "#{U::PROGRAM} #{U::RELEASE} must be known to the extractor"
    assert_empty_dir(out)
    error.message
  end

  # --- no rendering committed ---------------------------------------------------------

  def test_cli_extract_without_the_rendering_fails_naming_it
    refute File.exist?(U::RENDERING), "this test expects the UDS rendering not to be committed yet"
    with_tmpdir do |dir|
      stderr = refused_cli_extract(scratch_out(dir))
      assert_includes stderr, U::RENDERING_NAME, "stderr names the missing rendering"
    end
  end

  def test_extract_api_without_the_rendering_fails_naming_it
    with_tmpdir do |dir|
      message = refused_api_extract(scratch_out(dir))
      assert_includes message, U::RENDERING_NAME
    end
  end

  # --- pending provenance -----------------------------------------------------------------

  def test_cli_extract_with_a_rendering_but_pending_provenance_fails
    require_provenance!
    with_tmpdir do |dir|
      rendering = U.write_synthetic_rendering(dir)
      stderr = refused_cli_extract(scratch_out(dir), "--rendering", rendering, "--provenance", U::PROVENANCE)
      assert_match(/records no sha256/, stderr, "stderr says the provenance note records no rendering sha256")
    end
  end

  def test_extract_api_with_a_rendering_but_pending_provenance_fails
    require_provenance!
    with_tmpdir do |dir|
      rendering = U.write_synthetic_rendering(dir)
      message = refused_api_extract(scratch_out(dir), rendering: rendering, provenance: U::PROVENANCE)
      assert_match(/records no sha256/, message)
    end
  end

  # --- wrong hash ----------------------------------------------------------------------------

  def test_cli_extract_refuses_a_rendering_with_the_wrong_hash
    require_provenance!
    with_tmpdir do |dir|
      rendering, provenance, expected, actual = U.write_wrong_hash_fixture(dir)
      refute_equal expected, actual
      stderr = refused_cli_extract(scratch_out(dir), "--rendering", rendering, "--provenance", provenance)
      assert_includes stderr, expected, "stderr names the expected sha256"
      assert_includes stderr, actual, "stderr names the actual sha256"
    end
  end

  def test_extract_api_refuses_a_rendering_with_the_wrong_hash
    require_provenance!
    with_tmpdir do |dir|
      rendering, provenance, expected, actual = U.write_wrong_hash_fixture(dir)
      message = refused_api_extract(scratch_out(dir), rendering: rendering, provenance: provenance)
      assert_includes message, expected
      assert_includes message, actual
    end
  end

  # --- a pinned rendering that is not a recognised manual --------------------------------------

  def test_cli_extract_refuses_a_pinned_rendering_it_cannot_parse
    require_provenance!
    with_tmpdir do |dir|
      rendering, provenance = U.write_pinned_fixture(dir)
      stderr = refused_cli_extract(scratch_out(dir), "--rendering", rendering, "--provenance", provenance)
      assert_match(/hrsa-uds|2025/, stderr, "stderr names the program or release it refused")
    end
  end

  def test_extract_api_refuses_a_pinned_rendering_it_cannot_parse
    require_provenance!
    with_tmpdir do |dir|
      rendering, provenance = U.write_pinned_fixture(dir)
      message = refused_api_extract(scratch_out(dir), rendering: rendering, provenance: provenance)
      assert_match(/hrsa-uds|2025/, message)
    end
  end
end
