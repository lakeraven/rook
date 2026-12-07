# frozen_string_literal: true

require "test_helper"

# Offline guard (rook#200): harness scenarios that need site-file prep must carry
# @site_file, and the cucumber hook must delegate to the shared world method.
class SiteFileTagsTest < Minitest::Test
  HARNESS_FEATURES_DIR = File.expand_path("../../features/harness", __dir__)
  SITE_FILE_STEPS_RB = File.expand_path("../../features/harness/step_definitions/site_file_steps.rb", __dir__)

  SITE_FILE_STEP_TEXTS = [
    "a seeded diabetic patient with an A1c of 10 in the period",
    "a seeded diabetic patient with no A1c in the period",
    "a seeded hypertensive patient with a BP of 128/78 in the period",
    "a seeded adult patient with a PHQ-9 screening in the period",
    "harness setup runs",
    "harness setup runs twice"
  ].freeze

  STEP_PREFIX = /\A\s*(?:Given|When|Then|And|But)\s+/

  def test_site_file_hook_is_defined_and_before_tag_calls_it
    body = File.read(SITE_FILE_STEPS_RB)
    assert_match(/\bsite_file_hook!\s*\(/, body, "site_file_steps must define site_file_hook!(open_twin)")
    assert_match(/Before\("@site_file"\)/, body, "site_file_steps must register Before(@site_file)")
    hook_block = body[/Before\("@site_file"\)\s+do(.+?)end/m, 1]
    refute_nil hook_block, "could not parse Before(@site_file) block"
    assert_includes hook_block, "site_file_hook!",
                    "Before(@site_file) must call site_file_hook!, not inline twin prep"
  end

  def test_harness_scenarios_using_site_file_steps_carry_site_file_tag
    hits = SITE_FILE_STEP_TEXTS.to_h { |text| [ text, 0 ] }
    feature_paths = Dir[File.join(HARNESS_FEATURES_DIR, "*.feature")].sort
    refute_empty feature_paths

    feature_paths.each do |path|
      parse_feature(path).each do |scenario|
        next unless scenario[:steps].any? { |step| SITE_FILE_STEP_TEXTS.include?(step) }

        SITE_FILE_STEP_TEXTS.each do |text|
          hits[text] += 1 if scenario[:steps].include?(text)
        end
        tags = scenario[:tags] + scenario[:feature_tags]
        assert_includes tags, "@site_file",
                        "#{relative(path)} #{scenario[:name].inspect}: steps #{scenario[:steps].inspect} " \
                        "require @site_file on the scenario or feature"
      end
    end

    SITE_FILE_STEP_TEXTS.each do |text|
      assert_operator hits.fetch(text), :>=, 1,
                      "expected at least one harness scenario using step #{text.inspect}; " \
                      "check SITE_FILE_STEP_TEXTS or the feature parse"
    end
  end

  private

  def relative(path) = path.delete_prefix("#{HARNESS_FEATURES_DIR}/")

  def parse_feature(path)
    lines = File.read(path).lines.map { |l| l.sub(/#.*$/, "").rstrip }
    feature_tags = []
    pending_tags = []
    scenarios = []
    background_steps = []
    scenario_tags = []
    current_name = nil
    current_steps = []
    in_background = false
    past_feature = false

    flush_scenario = lambda do
      return if current_name.nil?

      scenarios << {
        name: current_name,
        tags: scenario_tags.dup,
        feature_tags: feature_tags.dup,
        steps: background_steps + current_steps
      }
      scenario_tags = []
      current_name = nil
      current_steps = []
    end

    lines.each do |line|
      next if line.empty?

      stripped = line.lstrip
      if stripped.start_with?("@")
        pending_tags.concat(stripped.split.map { |t| t.delete_suffix(":") })
        next
      end

      case stripped
      when /\AFeature:/
        feature_tags = pending_tags.dup
        pending_tags = []
        past_feature = true
      when /\ABackground:/
        flush_scenario.call
        in_background = true
        background_steps = []
        scenario_tags = pending_tags.dup
        pending_tags = []
      when /\AScenario(?: Outline)?:\s*(.*)/
        flush_scenario.call
        in_background = false
        scenario_tags = pending_tags.dup
        pending_tags = []
        current_name = Regexp.last_match(1)
        current_steps = []
      when /\AExamples:/
        flush_scenario.call
        in_background = false
        pending_tags = []
      when STEP_PREFIX
        unless past_feature
          next
        end

        text = stripped.sub(STEP_PREFIX, "")
        text = text.delete_prefix('"').delete_suffix('"')
        if in_background
          background_steps << text
        else
          current_steps << text
        end
      end
    end
    flush_scenario.call
    scenarios
  end
end
