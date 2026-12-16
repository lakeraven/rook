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

  def assert_nothing_written(out)
    assert_empty Dir.glob("**/*", File::FNM_DOTMATCH, base: out).reject { |p| [ ".", ".." ].include?(File.basename(p)) },
                 "a failed extraction must write nothing under out"
  end
end
