# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"
require_relative "../support/definitions_uds_helpers"

# hrsa-uds is registered beside ihs-crs (rook#241, first slice): 2025 is known but pending
# (committed: false), so it has no release lock and its files stay unlisted, while the shared
# lock pins hrsa-uds/program.yaml like every registered program's program.yaml. Registering a
# second program breaks nothing for ihs-crs.
class DefinitionsUdsLockTest < Minitest::Test
  include DefinitionsTestHelpers

  U = DefinitionsUdsSpec

  def require_uds_api!
    problem = U.api_load_problem
    flunk problem if problem
  end

  def shared_lock_keys(root)
    JSON.parse(File.read(File.join(root, D::SHARED_LOCK_REL), encoding: "UTF-8")).fetch("files").keys
  end

  # --- registration ---------------------------------------------------------------------

  def test_hrsa_uds_2025_is_registered_as_pending
    require_uds_api!
    assert_includes Rook::Definitions::Extract.registered, [ U::PROGRAM, U::RELEASE ]
    refute_includes Rook::Definitions::Extract.committed, [ U::PROGRAM, U::RELEASE ],
                    "#{U::PROGRAM} #{U::RELEASE} is pending: committed: false"
    assert_includes Rook::Definitions::Extract.committed, [ U::CRS_PROGRAM, U::CRS_RELEASE ]
  end

  def test_the_extractor_knows_two_programs
    require_uds_api!
    assert_equal [ U::PROGRAM, U::CRS_PROGRAM ], Rook::Definitions::Extract.programs
  end

  def test_no_release_lock_is_demanded_for_the_pending_release
    require_uds_api!
    refute_includes Rook::Definitions::Lock.release_locks, U::LOCK_REL
  end

  # --- the shared lock ---------------------------------------------------------------------

  def test_the_committed_shared_lock_pins_both_program_records
    path = definitions_path(D::SHARED_LOCK_REL)
    assert File.file?(path), "definitions/#{D::SHARED_LOCK_REL} is not committed"
    assert_equal U::SHARED_LOCKED_RELS, shared_lock_keys(D::DEFINITIONS_ROOT),
                 "the shared lock pins exactly the shared files and each program's program.yaml"
  end

  def test_the_lock_command_pins_the_hrsa_uds_program_record
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      _stdout, stderr, status = D.run_cli("lock", "--root", root)
      assert status.success?, "lock must exit 0: #{stderr}"
      assert_includes shared_lock_keys(root), U::PROGRAM_REL, "lock pins #{U::PROGRAM_REL}"
    end
  end

  def test_a_hand_edit_to_the_hrsa_uds_program_record_fails_naming_it
    require_uds_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      _stdout, stderr, status = D.run_cli("lock", "--root", root)
      assert status.success?, "lock must exit 0: #{stderr}"
      assert_includes shared_lock_keys(root), U::PROGRAM_REL, "lock pins #{U::PROGRAM_REL}"
      path = File.join(root, U::PROGRAM_REL)
      assert File.file?(path), "definitions/#{U::PROGRAM_REL} is not committed"
      File.open(path, "a") { |file| file.write("\n") }
      offenses = Rook::Definitions::Lock.offenses(root)
      assert(offenses.any? { |o| o.include?(U::PROGRAM_REL) && o.include?("differs from the checksum") },
             "a hand edit to #{U::PROGRAM_REL} must be named:\n#{offenses.join("\n")}")
    end
  end

  def test_an_unlocked_pending_source_yaml_is_an_offense
    require_uds_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      path = File.join(root, U::SOURCE_YAML_REL)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "schema_version: \"1\"\nkind: \"source\"\ntitle: \"Synthetic UDS source\"\n")
      offenses = Rook::Definitions::Lock.offenses(root)
      assert(offenses.any? { |o| o.include?(U::SOURCE_YAML_REL) && o.include?("is not listed in any lock") },
             "an unlocked #{U::SOURCE_YAML_REL} must be named:\n#{offenses.join("\n")}")
    end
  end

  def test_committed_definitions_have_no_lock_offenses_with_hrsa_uds_registered
    require_uds_api!
    offenses = Rook::Definitions::Lock.offenses(D::DEFINITIONS_ROOT)
    assert_empty offenses, "lock offenses with #{U::PROGRAM} registered:\n#{offenses.join("\n")}"
  end

  # --- the first program is unaffected ---------------------------------------------------------

  def test_check_of_crs_26_still_passes_with_hrsa_uds_registered
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |out|
      _stdout, uds_stderr, = U.run_cli("extract", U::PROGRAM, U::RELEASE, "--out", out)
      refute_match U::UNKNOWN, uds_stderr, "bin/measure-definitions must know #{U::PROGRAM} #{U::RELEASE}"
    end
    stdout, stderr, status = U.run_cli("check", U::CRS_PROGRAM, U::CRS_RELEASE)
    assert status.success?, "check #{U::CRS_PROGRAM} #{U::CRS_RELEASE} must still exit 0:\n#{stdout}#{stderr}"
  end
end
