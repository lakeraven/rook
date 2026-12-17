# frozen_string_literal: true

require "test_helper"
require_relative "definitions_helpers"

# Minitest glue for the CRS v26.0 definitions tests (rook#232). A missing
# Rook::Definitions, json_schemer gem or committed definitions/ file fails the
# test that needs it, naming what is missing. Nothing here skips: a skip is not a pass.
module DefinitionsTestHelpers
  D = DefinitionsSpec

  def require_definitions_api!
    problem = D.api_load_problem
    flunk problem if problem
  end

  def require_json_schemer!
    problem = D.json_schemer_load_problem
    flunk problem if problem
  end

  def definitions_path(rel) = File.join(D::DEFINITIONS_ROOT, rel)

  def committed(rel)
    path = definitions_path(rel)
    assert File.file?(path), "definitions/#{rel} is not committed"
    D.load_data(path)
  end

  def committed_topic(slug) = committed(D.topic_rel(slug))

  def committed_topics = D.topic_slugs.map { |slug| committed_topic(slug) }

  def committed_populations = committed("#{D::RELEASE_REL}/populations.yaml")

  def committed_index = committed("#{D::RELEASE_REL}/index.yaml")

  def glycemic = committed_topic("diabetes-glycemic-control")

  def clause(list, id)
    found = Array(list).find { |c| c["id"] == id }
    assert found, "no clause #{id} (have #{Array(list).map { |c| c['id'] }.inspect})"
    found
  end

  def with_tmpdir(prefix = "rook-definitions-")
    dir = Dir.mktmpdir(prefix)
    yield dir
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Extracts a tampered rendering (pinned by a re-hashed PROVENANCE.md copy, so the hash
  # check passes) and asserts the structure check raises naming each of `naming` and
  # writes nothing. Returns the error.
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
      error
    end
  end

  def assert_nothing_written(out)
    assert_empty Dir.glob("**/*", File::FNM_DOTMATCH, base: out).reject { |p| [ ".", ".." ].include?(File.basename(p)) },
                 "a failed extraction must write nothing under out"
  end
end
