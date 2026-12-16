# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# definitions/ihs-crs/26.0.lock.json (rook#232): every file of the release is
# pinned by sha256, so a hand edit, an unlisted file or a binary fails CI
# naming the file.
class DefinitionsLockTest < Minitest::Test
  include DefinitionsTestHelpers

  GLYCEMIC_REL = DefinitionsSpec.topic_rel("diabetes-glycemic-control")

  def lock
    committed_lock = definitions_path(D::LOCK_REL)
    assert File.file?(committed_lock), "definitions/#{D::LOCK_REL} is not committed"
    JSON.parse(File.read(committed_lock, encoding: "UTF-8"))
  end

  def test_lock_pins_every_release_file
    data = lock
    assert_equal %w[release files], data.keys
    assert_equal D::RELEASE, data["release"]
    # Keys are relative to definitions/ihs-crs/.
    expected = D.files_under(D::RELEASE_DIR).map { |rel| "#{D::RELEASE}/#{rel}" } + [ "#{D::RELEASE}.json" ]
    assert_equal expected.sort, data["files"].keys, "the lock lists every release file, keys sorted"
    data["files"].each do |rel, sha|
      assert_equal Digest::SHA256.file(File.join(D::PROGRAM_DIR, rel)).hexdigest, sha, "#{rel} checksum"
    end
  end

  def test_committed_definitions_have_no_lock_offenses
    require_definitions_api!
    assert File.directory?(D::DEFINITIONS_ROOT), "definitions/ is not committed"
    offenses = Rook::Definitions::Lock.offenses(D::DEFINITIONS_ROOT)
    assert_empty offenses, "lock offenses:\n#{offenses.join("\n")}"
  end

  def test_nothing_under_definitions_is_binary
    files = D.files_under(D::DEFINITIONS_ROOT)
    refute_empty files, "definitions/ is not committed"
    assert_empty D.binary_offenses(D::DEFINITIONS_ROOT)
  end

  def test_a_hand_edit_fails_naming_the_file
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      path = File.join(root, GLYCEMIC_REL)
      bytes = File.binread(path)
      index = bytes.index("Poor control")
      assert index, "#{GLYCEMIC_REL} does not hold the numerator text"
      bytes[index] = "p"
      File.binwrite(path, bytes)
      offenses = Rook::Definitions::Lock.offenses(root)
      assert offenses.any? { |o| o.include?("diabetes-glycemic-control.yaml") },
             "a hand edit must name the file:\n#{offenses.join("\n")}"
    end
  end

  def test_a_pdf_fails_naming_the_file
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.binwrite(File.join(root, D::RELEASE_REL, "GPRAMeasuresV260.pdf"), "%PDF-1.7\n")
      offenses = Rook::Definitions::Lock.offenses(root)
      assert offenses.any? { |o| o.include?("GPRAMeasuresV260.pdf") }, "a PDF must be named:\n#{offenses.join("\n")}"
    end
  end

  def test_a_nul_byte_fails_naming_the_file
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.binwrite(File.join(root, "notes.txt"), "text\x00more".b)
      offenses = Rook::Definitions::Lock.offenses(root)
      assert offenses.any? { |o| o.include?("notes.txt") }, "a NUL byte must be named:\n#{offenses.join("\n")}"
    end
  end

  def test_a_missing_release_file_fails_naming_it
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      FileUtils.rm(File.join(root, D::RELEASE_REL, "index.yaml"))
      offenses = Rook::Definitions::Lock.offenses(root)
      assert offenses.any? { |o| o.include?("index.yaml") }, "a missing file must be named:\n#{offenses.join("\n")}"
    end
  end
end
