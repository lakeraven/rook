# frozen_string_literal: true

require "test_helper"
require_relative "support/release_changelog"

# rook#290: v0.1.0 was cut from 3c78522 on 2026-12-18, but that commit's
# CHANGELOG left everything since the 7 Dec header under [Unreleased]. The
# fixture holds every bullet that was under [Unreleased] or [0.1.0] at
# 3c78522, copied exactly, one per line.
class ChangelogRelease010Test < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  CHANGELOG_PATH = File.join(ROOT, "CHANGELOG.md").freeze
  SHIPPED_BULLETS_PATH = File.join(__dir__, "fixtures/changelog/v0.1.0_shipped_bullets.txt").freeze

  RELEASE_HEADING = "## [0.1.0] - 2026-12-18"
  STALE_HEADING = "## [0.1.0] - 2026-12-07"
  LINK_DEFINITIONS = [
    "[Unreleased]: https://github.com/lakeraven/rook/compare/v0.1.0...HEAD",
    "[0.1.0]: https://github.com/lakeraven/rook/releases/tag/v0.1.0"
  ].freeze

  def changelog
    @changelog ||= File.read(CHANGELOG_PATH, encoding: "UTF-8")
  end

  def entries
    @entries ||= ReleaseChangelog.parse(changelog)
  end

  def entry_for(version)
    found = entries.select { |entry| entry[:version] == version }
    assert_equal 1, found.size, "CHANGELOG must have exactly one [#{version}] entry"
    found.first
  end

  def bullets(entry)
    entry.fetch(:lines).map(&:chomp).select { |line| line.start_with?("- ") }
  end

  def subsections(entry)
    entry.fetch(:lines).map(&:chomp).filter_map { |line| line[/\A### (.+)\z/, 1] }
  end

  def shipped_bullets
    @shipped_bullets ||= File.readlines(SHIPPED_BULLETS_PATH, chomp: true, encoding: "UTF-8")
                             .reject { |line| line.strip.empty? }
  end

  def test_fixture_holds_the_bullets_shipped_at_3c78522
    assert_equal 23, shipped_bullets.size
    assert_equal shipped_bullets.uniq, shipped_bullets
    assert(shipped_bullets.all? { |line| line.start_with?("- ") })
  end

  def test_0_1_0_is_dated_the_release_day
    lines = changelog.lines.map(&:chomp)
    assert_equal 1, lines.count(RELEASE_HEADING), "CHANGELOG must have exactly one #{RELEASE_HEADING.inspect}"
    refute_includes lines, STALE_HEADING
    assert_equal "2026-12-18", entry_for("0.1.0")[:date]
  end

  def test_every_shipped_entry_is_under_0_1_0
    listed = bullets(entry_for("0.1.0"))
    missing = shipped_bullets - listed
    assert_empty missing, "bullets shipped at 3c78522 missing from [0.1.0]"
  end

  def test_0_1_0_claims_nothing_that_did_not_ship
    listed = bullets(entry_for("0.1.0"))
    extra = listed - shipped_bullets
    assert_empty extra, "[0.1.0] lists bullets absent from the v0.1.0 tag"
    assert_equal shipped_bullets.sort, listed.sort, "[0.1.0] must list each shipped bullet exactly once"
  end

  def test_unreleased_holds_no_shipped_change
    assert_equal "Unreleased", entries.first[:version], "[Unreleased] must be the first entry"
    unreleased = entries.first
    assert_empty bullets(unreleased), "[Unreleased] must list no change: nothing has merged since 3c78522"
    assert_equal [ ReleaseChangelog::MATCHES_CRS_HEADING ], subsections(unreleased)
    body = unreleased.fetch(:lines).map(&:chomp).reject { |line| line.strip.empty? || line.start_with?("### ") }
    assert_equal [ ReleaseChangelog::NO_MATCH_STATEMENT ], body
  end

  def test_file_ends_with_the_release_link_definitions
    tail = changelog.lines.map(&:chomp).reject { |line| line.strip.empty? }.last(2)
    assert_equal LINK_DEFINITIONS, tail
    assert changelog.end_with?("#{LINK_DEFINITIONS.last}\n"), "CHANGELOG must end with one newline after the links"
  end
end
