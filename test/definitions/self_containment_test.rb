# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# definitions/ stands alone (rook#232): a README, the CC0 LICENSE, and no
# reference to any path outside definitions/. URLs are fine.
class DefinitionsSelfContainmentTest < Minitest::Test
  include DefinitionsTestHelpers

  OUTSIDE_PATH = %r{file:/|\.\./|\.\.\\|~/|\b[A-Za-z]:\\|(?<![\w.:/-])/(?:home|usr|tmp|etc|var|opt|root)/|
                   (?<![\w./-])(?:docs|lib|test|bin|features|\.github|etc|spec|config|script|vendor)/}x

  def test_readme_and_cc0_license_exist
    readme = definitions_path("README.md")
    license = definitions_path("LICENSE")
    assert File.file?(readme), "definitions/README.md is missing"
    assert File.file?(license), "definitions/LICENSE is missing"
    assert_equal [ "Creative Commons Legal Code", "", "CC0 1.0 Universal" ],
                 File.read(license, encoding: "UTF-8").lines.first(3).map(&:strip)
  end

  def test_readme_covers_the_schema_clause_ids_and_citing
    path = definitions_path("README.md")
    assert File.file?(path), "definitions/README.md is missing"
    text = File.read(path, encoding: "UTF-8")
    assert_includes text, "schema/definition-1.json"
    assert_includes text, "#numerator-"
    assert_match(/\bcit(e|ing|ation)\b/i, text)
  end

  def test_committed_definitions_are_self_contained
    require_definitions_api!
    assert File.directory?(D::DEFINITIONS_ROOT), "definitions/ is not committed"
    offenses = Rook::Definitions::SelfContainment.offenses(D::DEFINITIONS_ROOT)
    assert_empty offenses, "self-containment offenses:\n#{offenses.join("\n")}"
  end

  def test_no_committed_file_names_an_outside_path
    files = D.files_under(D::DEFINITIONS_ROOT)
    refute_empty files, "definitions/ is not committed"
    files.each do |rel|
      text = File.read(definitions_path(rel), encoding: "UTF-8")
      refute_match OUTSIDE_PATH, text, "definitions/#{rel} refers to a path outside definitions/"
    end
  end

  def test_a_relative_escape_fails_naming_file_and_reference
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.write(File.join(root, "notes.md"), "See ../docs/x for more.\n")
      offenses = Rook::Definitions::SelfContainment.offenses(root)
      assert offenses.any? { |o| o.include?("notes.md") && o.include?("../docs/x") },
             "an escape must name the file and reference:\n#{offenses.join("\n")}"
    end
  end

  def test_an_absolute_or_repository_path_fails
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.write(File.join(root, "abs.md"), "Built from /home/someone/rook.\n")
      File.write(File.join(root, "repo.md"), "Read docs/measures/README.md first.\n")
      File.write(File.join(root, "url.md"), "Source: https://example.org/docs/a.pdf\n")
      offenses = Rook::Definitions::SelfContainment.offenses(root)
      assert offenses.any? { |o| o.include?("abs.md") }, "an absolute path must fail:\n#{offenses.join("\n")}"
      assert offenses.any? { |o| o.include?("repo.md") }, "a repository path must fail:\n#{offenses.join("\n")}"
      refute offenses.any? { |o| o.include?("url.md") }, "a URL is allowed:\n#{offenses.join("\n")}"
    end
  end

  # Amendment: file URLs and repository paths behind a prefix are not self-contained.
  def test_a_file_url_or_a_nested_docs_path_fails
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      File.write(File.join(root, "file_url.md"), "Rendered from file:///srv/build/GPRAMeasuresV260.txt today.\n")
      File.write(File.join(root, "nested.md"), "Background in rook/docs/measures/x.md.\n")
      File.write(File.join(root, "web_link.md"), "Source: https://example.org/docs/a.pdf\n")
      offenses = Rook::Definitions::SelfContainment.offenses(root)
      assert offenses.any? { |o| o.include?("file_url.md") && o.include?("file://") },
             "a file:// URL must fail naming file and reference:\n#{offenses.join("\n")}"
      assert offenses.any? { |o| o.include?("nested.md") && o.include?("docs/") },
             "a path containing /docs/ must fail:\n#{offenses.join("\n")}"
      refute offenses.any? { |o| o.include?("web_link.md") }, "an https URL is allowed:\n#{offenses.join("\n")}"
    end
  end

  # Amendment, round 2: other spellings of a path outside definitions/, and more repository directories.
  OUTSIDE_REFERENCES = {
    "file_colon.md" => "file:/etc/passwd",
    "home.md" => "~/notes.txt",
    "windows.md" => "C:\\Users\\x",
    "backslash.md" => "..\\x",
    "etc.md" => "etc/seats.conf",
    "spec.md" => "spec/x",
    "config.md" => "config/x",
    "script.md" => "script/x",
    "vendor.md" => "vendor/x"
  }.freeze

  def test_other_spellings_of_an_outside_path_fail_naming_file_and_reference
    require_definitions_api!
    with_tmpdir do |tmp|
      root = D.copy_definitions(tmp)
      OUTSIDE_REFERENCES.each { |name, reference| File.write(File.join(root, name), "Kept in #{reference} for now.\n") }
      File.write(File.join(root, "web_link.md"), "Source: https://example.org/spec/config/a.pdf\n")
      offenses = Rook::Definitions::SelfContainment.offenses(root)
      OUTSIDE_REFERENCES.each do |name, reference|
        assert offenses.any? { |o| o.include?(name) && o.include?(reference) },
               "#{reference} must fail naming #{name} and the reference:\n#{offenses.join("\n")}"
      end
      refute offenses.any? { |o| o.include?("web_link.md") }, "an https URL is allowed:\n#{offenses.join("\n")}"
    end
  end
end
