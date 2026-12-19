# frozen_string_literal: true

require "stringio"
require_relative "../support/definitions_test_helpers"
require_relative "../support/definitions_v25_helpers"

# The extractor knows CRS release 25.0 and fails closed while its rendering is pending
# (rook#233, first slice). Release 25.0 reuses the v26 parser (rook#268); with no committed
# rendering, a provenance note that records no rendering sha256, or a rendering whose
# sha256 differs from the one recorded, it exits non-zero and writes nothing.
class DefinitionsV25ExtractionTest < Minitest::Test
  include DefinitionsTestHelpers

  V = DefinitionsV25Spec

  def require_v25_api!
    problem = V.api_load_problem
    flunk problem if problem
  end

  def require_provenance!
    problem = V.provenance_problem
    flunk problem if problem
  end

  def layout(release = V::RELEASE)
    require_v25_api!
    Rook::Definitions::Extract.layout_for(V::PROGRAM, release)
  end

  def parse_error(layout)
    source = { "file" => "synthetic.txt", "sha256" => "0" * 64, "extractor" => {} }
    error = assert_raises(Rook::Definitions::ExtractionError) do
      layout.parse(V::SYNTHETIC_RENDERING, program: V::PROGRAM, release: V::RELEASE, source: source)
    end
    error.message
  end

  def assert_empty_dir(dir)
    assert_empty V.entries_under(dir), "a refused extraction must write nothing under #{dir}"
  end

  # --- the registered layout ------------------------------------------------------

  def test_release_25_is_registered_beside_26
    require_v25_api!
    registered = Rook::Definitions::Extract.registered
    assert_includes registered, [ V::PROGRAM, V::RELEASE ]
    assert_includes registered, [ V::PROGRAM, V::V26_RELEASE ]
  end

  def test_the_25_layout_reads_the_v25_evidence_inputs
    v25 = layout
    assert_equal V::RENDERING, v25.default_rendering
    assert_equal V::PROVENANCE, v25.default_provenance
    assert_equal V::RENDERING_NAME, v25.rendering_name
    assert_equal [ "source.yaml" ], v25.hand_written
  end

  def test_the_26_layout_is_unchanged
    v26 = layout(V::V26_RELEASE)
    assert_equal D::RENDERING, v26.default_rendering
    assert_equal D::PROVENANCE, v26.default_provenance
    assert_equal D::RENDERING_NAME, v26.rendering_name
  end

  def test_the_25_layout_parses_with_the_v26_parser
    v25_message = parse_error(layout)
    v26_message = parse_error(layout(V::V26_RELEASE))
    assert_equal v26_message, v25_message, "release 25.0 must reuse the v26 parser's structure check"
  end

  # --- no rendering committed ---------------------------------------------------------

  def test_cli_extract_without_the_rendering_fails_naming_it
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    refute File.exist?(V::RENDERING), "this test expects the v25 rendering not to be committed yet"
    with_tmpdir do |out|
      stdout, stderr, status = V.run_cli("extract", V::PROGRAM, V::RELEASE, "--out", out)
      refute status.success?, "extract 25.0 without a rendering must exit non-zero:\n#{stdout}#{stderr}"
      assert_includes stderr, V::RENDERING_NAME, "stderr names the missing rendering"
      refute_match(/unknown release/, stderr, "release 25.0 must be known")
      assert_empty_dir(out)
    end
  end

  def test_cli_run_without_the_rendering_fails_naming_it
    require_v25_api!
    with_tmpdir do |out|
      stdout = StringIO.new
      stderr = StringIO.new
      status = Rook::Definitions::Cli.run([ "extract", V::PROGRAM, V::RELEASE, "--out", out ], stdout: stdout, stderr: stderr)
      refute_equal 0, status, "extract 25.0 without a rendering must return non-zero:\n#{stdout.string}#{stderr.string}"
      assert_includes stderr.string, V::RENDERING_NAME, "stderr names the missing rendering"
      refute_match(/unknown release/, stderr.string, "release 25.0 must be known")
      assert_empty_dir(out)
    end
  end

  # --- pending provenance ---------------------------------------------------------------

  def test_cli_extract_with_a_rendering_but_pending_provenance_fails
    require_provenance!
    with_tmpdir do |dir|
      rendering = V.write_synthetic_rendering(dir)
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      stdout, stderr, status = V.run_cli("extract", V::PROGRAM, V::RELEASE, "--out", out, "--rendering", rendering)
      refute status.success?, "extract 25.0 against a pending provenance note must exit non-zero:\n#{stdout}#{stderr}"
      assert_match(/provenance note records no sha256 for the rendering/, stderr)
      assert_empty_dir(out)
    end
  end

  # --- wrong hash (rook#233 scenario 3) ----------------------------------------------------

  def test_cli_extract_refuses_a_rendering_with_the_wrong_hash
    require_provenance!
    with_tmpdir do |dir|
      rendering, provenance, expected, actual = V.write_wrong_hash_fixture(dir)
      refute_equal expected, actual
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      stdout, stderr, status = V.run_cli("extract", V::PROGRAM, V::RELEASE, "--out", out,
                                         "--rendering", rendering, "--provenance", provenance)
      refute status.success?, "a rendering with the wrong hash must be refused:\n#{stdout}#{stderr}"
      assert_includes stderr, expected, "stderr names the expected sha256"
      assert_includes stderr, actual, "stderr names the actual sha256"
      assert_empty_dir(out)
    end
  end

  def test_extract_api_refuses_a_rendering_with_the_wrong_hash
    require_v25_api!
    require_provenance!
    with_tmpdir do |dir|
      rendering, provenance, expected, actual = V.write_wrong_hash_fixture(dir)
      out = File.join(dir, "out")
      FileUtils.mkdir_p(out)
      error = assert_raises(Rook::Definitions::ExtractionError) do
        V.extract(out, rendering: rendering, provenance: provenance)
      end
      assert_includes error.message, expected
      assert_includes error.message, actual
      assert_empty_dir(out)
    end
  end

  # --- check ------------------------------------------------------------------------------

  def test_cli_check_25_fails_while_nothing_is_committed
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    stdout, stderr, status = V.run_cli("check", V::PROGRAM, V::RELEASE)
    refute status.success?, "check 25.0 has nothing to check against yet:\n#{stdout}#{stderr}"
    refute_match(/unknown release/, stderr, "release 25.0 must be known")
  end

  # --- locks while 25.0 is pending -----------------------------------------------------------

  def test_committed_definitions_still_have_no_lock_offenses
    require_v25_api!
    offenses = Rook::Definitions::Lock.offenses(D::DEFINITIONS_ROOT)
    assert_empty offenses, "lock offenses with release 25.0 registered:\n#{offenses.join("\n")}"
  end

  def test_an_unlocked_v25_source_yaml_is_an_offense
    require_v25_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      path = File.join(root, V::SOURCE_YAML_REL)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "schema_version: \"1\"\nkind: source\ntitle: Synthetic v25 source\n")
      offenses = Rook::Definitions::Lock.offenses(root)
      assert(offenses.any? { |o| o.include?(V::SOURCE_YAML_REL) && o.include?("not listed in any lock") },
             "an unlocked #{V::SOURCE_YAML_REL} must be named:\n#{offenses.join("\n")}")
    end
  end

  def test_a_v25_lock_without_definitions_is_an_offense
    require_v25_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.write(File.join(root, V::LOCK_REL), "#{JSON.generate({ 'release' => V::RELEASE, 'files' => {} })}\n")
      offenses = Rook::Definitions::Lock.offenses(root)
      assert(offenses.any? { |o| o.include?(V::LOCK_REL) },
             "a lock for 25.0 whose definitions are not committed must be named:\n#{offenses.join("\n")}")
    end
  end
end
