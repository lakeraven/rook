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

  # Amendment: a second lock pins the shared files, and every file under
  # definitions/ is covered by some lock (the locks themselves excepted).
  def shared_lock
    path = definitions_path(D::SHARED_LOCK_REL)
    assert File.file?(path), "definitions/#{D::SHARED_LOCK_REL} is not committed"
    JSON.parse(File.read(path, encoding: "UTF-8"))
  end

  def test_shared_lock_pins_the_shared_files
    data = shared_lock
    assert_equal %w[files], data.keys
    assert_equal D::SHARED_LOCKED_RELS, data["files"].keys, "the shared lock lists exactly the shared files, keys sorted"
    data["files"].each do |rel, sha|
      assert_equal Digest::SHA256.file(definitions_path(rel)).hexdigest, sha, "#{rel} checksum"
    end
  end

  def test_every_committed_file_is_covered_by_a_lock
    release = lock["files"].keys.map { |rel| "#{D::PROGRAM}/#{rel}" }
    covered = release + shared_lock["files"].keys + [ D::SHARED_LOCK_REL, D::LOCK_REL ]
    uncovered = D.files_under(D::DEFINITIONS_ROOT) - covered
    assert_empty uncovered, "files under definitions/ that no lock covers"
  end

  D::SHARED_LOCKED_RELS.each do |rel|
    define_method("test_a_hand_edit_to_shared_#{rel.gsub(/[^a-z0-9]+/i, '_')}_fails_naming_it") do
      require_definitions_api!
      with_tmpdir do |tmp|
        root = D.copy_definitions(tmp)
        File.open(File.join(root, rel), "a") { |file| file.write(rel.end_with?(".json") ? " " : "\n") }
        offenses = Rook::Definitions::Lock.offenses(root)
        assert offenses.any? { |o| o.include?(rel) }, "a hand edit to #{rel} must be named:\n#{offenses.join("\n")}"
      end
    end
  end

  def test_an_unlocked_file_anywhere_fails_naming_it
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      FileUtils.mkdir_p(File.join(root, "ihs-crs/27.0"))
      File.write(File.join(root, "ihs-crs/27.0/stray.yaml"), "schema_version: \"1\"\n")
      File.write(File.join(root, "NOTICE.md"), "Unlocked.\n")
      offenses = Rook::Definitions::Lock.offenses(root)
      assert offenses.any? { |o| o.include?("ihs-crs/27.0/stray.yaml") }, "stray.yaml must be named:\n#{offenses.join("\n")}"
      assert offenses.any? { |o| o.include?("NOTICE.md") }, "NOTICE.md must be named:\n#{offenses.join("\n")}"
    end
  end

  def test_the_lock_files_themselves_are_exempt
    require_definitions_api!
    offenses = Rook::Definitions::Lock.offenses(D::DEFINITIONS_ROOT)
    [ D::SHARED_LOCK_REL, D::LOCK_REL ].each do |rel|
      assert File.file?(definitions_path(rel)), "definitions/#{rel} is not committed"
      refute offenses.any? { |o| o.include?(rel) }, "#{rel} is a lock, not a locked file:\n#{offenses.join("\n")}"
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

  # Amendment, round 2: the shared lock pins a fixed set, release locks exist only for
  # registered (program, release) pairs, and only the lock files so named are exempt.
  def test_the_lock_command_pins_only_the_fixed_shared_set
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.write(File.join(root, D::RELEASE_REL, "extra.yaml"), "schema_version: \"1\"\n")
      _stdout, stderr, status = D.run_cli("lock", "--root", root)
      assert status.success?, "lock must exit 0: #{stderr}"
      written = JSON.parse(File.read(File.join(root, D::SHARED_LOCK_REL), encoding: "UTF-8"))
      assert_equal D::SHARED_LOCKED_RELS, written["files"].keys, "lock pins exactly the shared files, never an extra file"
      require_definitions_api!
      offenses = Rook::Definitions::Lock.offenses(root)
      assert offenses.any? { |o| o.include?("extra.yaml") }, "extra.yaml must still be named after lock:\n#{offenses.join("\n")}"
    end
  end

  def test_check_refuses_an_extra_file_after_lock
    assert File.file?(D::CLI), "bin/measure-definitions is missing"
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.write(File.join(root, D::RELEASE_REL, "extra.yaml"), "schema_version: \"1\"\n")
      D.run_cli("lock", "--root", root)
      _stdout, stderr, status = D.run_cli("check", D::PROGRAM, D::RELEASE, "--root", root)
      refute status.success?, "check must refuse a file the extractor does not write"
      assert_includes stderr, "extra.yaml"
    end
  end

  def test_a_lock_for_an_unregistered_release_fails_naming_it_and_its_files
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      FileUtils.mkdir_p(File.join(root, "ihs-crs/27.0"))
      fake = File.join(root, "ihs-crs/27.0/fake.yaml")
      File.write(fake, "schema_version: \"1\"\n")
      lock_text = JSON.pretty_generate({ "release" => "27.0",
                                         "files" => { "27.0/fake.yaml" => Digest::SHA256.file(fake).hexdigest } })
      File.write(File.join(root, "ihs-crs/27.0.lock.json"), "#{lock_text}\n")
      offenses = Rook::Definitions::Lock.offenses(root)
      assert offenses.any? { |o| o.include?("ihs-crs/27.0/fake.yaml") }, "fake.yaml must be named:\n#{offenses.join("\n")}"
      assert offenses.any? { |o| o.include?("ihs-crs/27.0.lock.json") }, "27.0.lock.json must be named:\n#{offenses.join("\n")}"
    end
  end

  def test_a_file_named_like_a_lock_elsewhere_is_not_exempt
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      %w[schema/sneak.lock.json ihs-crs/definitions.lock.json].each do |rel|
        File.write(File.join(root, rel), "#{JSON.pretty_generate({ 'files' => {} })}\n")
      end
      offenses = Rook::Definitions::Lock.offenses(root)
      %w[schema/sneak.lock.json ihs-crs/definitions.lock.json].each do |rel|
        assert offenses.any? { |o| o.include?(rel) }, "#{rel} is not a lock of a registered release:\n#{offenses.join("\n")}"
      end
    end
  end
end
