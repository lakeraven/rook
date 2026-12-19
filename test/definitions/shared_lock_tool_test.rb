# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# The tool side of definitions/definitions.lock.json (rook#232 amendment): `lock` writes it,
# `check` verifies it.
class DefinitionsSharedLockToolTest < Minitest::Test
  include DefinitionsTestHelpers

  def test_lock_command_rewrites_the_committed_shared_lock_unchanged
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      FileUtils.rm(File.join(root, D::SHARED_LOCK_REL))
      _stdout, stderr, status = D.run_cli("lock", "--root", root)
      assert status.success?, "lock must exit 0: #{stderr}"
      assert_equal File.binread(definitions_path(D::SHARED_LOCK_REL)), File.binread(File.join(root, D::SHARED_LOCK_REL))
    end
  end

  def test_check_fails_naming_a_hand_edited_shared_file
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.open(File.join(root, "README.md"), "a") { |file| file.write("\nEdited by hand.\n") }
      _stdout, stderr, status = D.run_cli("check", D::PROGRAM, D::RELEASE, "--root", root)
      refute status.success?, "check must fail on a hand edit to README.md"
      assert_includes stderr, "README.md"
    end
  end

  def test_check_fails_when_the_shared_lock_is_missing
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      FileUtils.rm(File.join(root, D::SHARED_LOCK_REL))
      _stdout, stderr, status = D.run_cli("check", D::PROGRAM, D::RELEASE, "--root", root)
      refute status.success?, "check must fail without the shared lock"
      assert_includes stderr, D::SHARED_LOCK_REL
    end
  end
end
