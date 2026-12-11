# frozen_string_literal: true

require "test_helper"
require "json"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/parity_table"
require_relative "../../features/parity/support/seed_renderer"

class CommittedCrsGoldenMasterTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  TABLE = ParityHarness::ParityTable
  RECORDER = ParityHarness::GoldenMasterRecorder
  SEED_RENDERER = ParityHarness::SeedRenderer
  CRS_TOP_KEYS = TABLE::CRS_TOP_KEYS
  PARITY_ID = POP::PARITY_ID
  FORBIDDEN_DOCUMENT_KEYS = %w[HRN DFN name].freeze

  def setup
    @population = POP.load
    @path = TABLE.crs_golden_path(@population)
    @parity_ids = @population.parity_ids
  end

  def test_committed_crs_golden_master_file
    assert_path_exists @path,
      "committed CRS golden master is missing: #{File.basename(@path)} " \
      "(run rake parity:record_golden on a configured twin and commit the file)"

    golden = TABLE.load_golden_master(@path, population: @population)
    document = JSON.parse(File.read(@path, encoding: "UTF-8"))

    assert_equal CRS_TOP_KEYS, document.keys,
      "top-level keys must be exactly #{CRS_TOP_KEYS.inspect} in order"

    assert_equal "crs", document.fetch("source")
    assert_equal golden.source, document.fetch("source")

    bgp_build = document.fetch("bgp_build")
    label, version = TABLE.crs_bgp_label(bgp_build)
    assert_equal TABLE::CRS_VERSION, version
    assert_equal label, bgp_build.strip

    twin_image = document.fetch("twin_image")
    refute_empty twin_image.strip, "twin_image must be non-blank"
    slash = twin_image.rindex("/")
    refute_nil slash, "twin_image must look like a repository image with a tag"
    tag_portion = twin_image[(slash + 1)..]
    assert_match(/:[^:]+/, tag_portion, "twin_image must contain ':' after the last '/'")
    refute_equal "latest", tag_portion.split(":", 2).last,
      "twin_image tag must not be 'latest'"

    assert_equal @population.content_hash, document.fetch("population_hash")
    assert_equal golden.population_hash, document.fetch("population_hash")

    period = document.fetch("period")
    assert_equal @population.period.begin.iso8601, period.fetch("start")
    assert_equal @population.period.end.iso8601, period.fetch("end")

    expected_measure_labels = RECORDER::MEASURE_LABELS.values.sort
    measure_keys = document.fetch("measures").keys.sort
    assert_equal expected_measure_labels, measure_keys,
      "every measure the recorder maps (MEASURE_LABELS) must appear in the golden master"

    (TABLE::MEASURES - RECORDER::MEASURE_LABELS.values).each do |unmapped_label|
      refute_includes document.fetch("measures"), unmapped_label,
        "#{unmapped_label} has no recorder mapping and must not appear in a CRS golden master"
    end

    document.fetch("measures").each do |label, row|
      denominator = row.fetch("denominator")
      numerator = row.fetch("numerator")
      exclusion = row.fetch("exclusion")

      refute_empty denominator, "#{label} denominator must not be empty"
      assert_sorted_unique_parity_ids(denominator, label, "denominator")
      assert_sorted_unique_parity_ids(numerator, label, "numerator")
      assert_sorted_unique_parity_ids(exclusion, label, "exclusion")

      numerator.each do |id|
        assert_includes denominator, id, "#{label} numerator id #{id} must be in the denominator"
      end
      exclusion.each do |id|
        assert_includes denominator, id, "#{label} exclusion id #{id} must be in the denominator"
      end
    end

    outside_taxonomy_patient_ids.each do |parity_id|
      document.fetch("measures").each do |label, row|
        %w[denominator numerator exclusion].each do |kind|
          refute_includes row.fetch(kind), parity_id,
            "#{parity_id} (outside GPRA taxonomy) must not appear in #{label} #{kind}"
        end
      end
    end

    refute_forbidden_keys_in_document(document)
  end

  private

  def outside_taxonomy_patient_ids
    outside_communities = @population.communities - @population.gpra_communities
    refute_empty outside_communities,
      "population must declare at least one community outside the GPRA taxonomy"

    patients = @population.patients.select { |patient| outside_communities.include?(patient.community) }
    ids = patients.map(&:parity_id)
    refute_empty ids, "population must include a patient outside the GPRA taxonomy"

    seed_calls = SEED_RENDERER.new(@population).render
    seeded = ids.select { |parity_id|
      seed_calls.any? { |call| call.fetch(:parity_id) == parity_id && call.fetch(:method) == :seed_patient }
    }
    refute_empty seeded,
      "at least one patient outside the GPRA taxonomy must be seeded (non-vacuous exclusion check)"
    ids
  end

  def assert_sorted_unique_parity_ids(ids, label, kind)
    assert_equal ids.sort, ids, "#{label} #{kind} must be sorted"
    assert_equal ids.uniq, ids, "#{label} #{kind} must be unique"
    ids.each do |parity_id|
      assert_match PARITY_ID, parity_id, "#{label} #{kind} id #{parity_id.inspect} is not a parity id"
      assert_includes @parity_ids, parity_id,
        "#{label} #{kind} id #{parity_id} is not in the committed population"
    end
  end

  def refute_forbidden_keys_in_document(value, path = "$")
    case value
    when Hash
      value.each do |key, child|
        refute_includes FORBIDDEN_DOCUMENT_KEYS, key.to_s,
          "forbidden key #{key.inspect} under #{path} (golden master uses parity ids only)"
        refute_forbidden_keys_in_document(child, "#{path}.#{key}")
      end
    when Array
      value.each_with_index { |child, index| refute_forbidden_keys_in_document(child, "#{path}[#{index}]") }
    end
  end
end
