# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# Coverage of the CRS v26.0 rendering (rook#232 amendment), checked without the
# extractor's code: every non-blank body line printed under a section-2 topic
# (page chrome, numbered headings and the owner omission marker removed; footnotes
# kept) has its words, in order, inside some clause of that topic. Item numbers,
# GPRA/GPRAMA markers and bullets are ignored. Only the chapter introduction under
# 2.0 sits outside every topic.
class DefinitionsCoverageTest < Minitest::Test
  include DefinitionsTestHelpers

  def test_every_printed_line_of_a_topic_is_in_one_of_its_clauses
    offenses = committed_topics.flat_map { |topic| D.coverage_offenses(topic) }
    assert_empty offenses, "text printed under a topic but in no clause:\n#{offenses.first(40).join("\n")}"
  end

  def test_only_the_chapter_introduction_precedes_the_first_topic
    sequence = D.body_line_sequence
    chapter = sequence.index { |_, line| line.match?(/\A2\.0\s+Performance Measure Topics and Definitions\s*\z/) }
    first_topic = sequence.index { |_, line| line.match?(/\A2\.1\.1\s+\S/) }
    assert chapter && first_topic, "the rendering has a 2.0 heading and a 2.1.1 heading"
    outside = sequence[(chapter + 1)...first_topic].map { |_, line| line.strip }
                                                  .reject { |line| line.empty? || line.match?(D::NUMBERED_HEADING) }
    assert_equal [ "The following sections define the performance measure topics and their definitions",
                   "that are included in the CRS 2026 version 26.0 National GPRA/GPRAMA Report." ], outside
  end

  def test_the_coverage_check_catches_a_dropped_line
    topic = Marshal.load(Marshal.dump(glycemic))
    topic["numerators"].pop
    offenses = D.coverage_offenses(topic)
    assert offenses.any? { |o| o.include?("Good control: A1c less than (<) 8.") },
           "dropping numerator 4 must leave its line uncovered:\n#{offenses.join("\n")}"
  end

  def test_the_footnote_blocks_are_part_of_the_topic_body
    lines = D.topic_body_lines("2.1.6").map { |_, line| line.strip }
    assert_includes lines, "Ibid."
    assert_includes lines, "1"
  end
end
