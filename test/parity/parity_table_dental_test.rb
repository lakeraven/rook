# frozen_string_literal: true

require "test_helper"
require "date"
require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/crs_report"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

# Dental rows in the CRS golden master and the cross-EHR parity table
# (rook#150). Rook's side comes from NationalGpraReport#in_denominator? /
# #in_numerator? with the DENTAL_MEASURES labels.
class ParityTableDentalTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  TABLE = ParityHarness::ParityTable
  RECORDER = ParityHarness::GoldenMasterRecorder
  REPORT = ParityHarness::CrsReport
  GPRA = Rook::Crs::NationalGpraReport

  DENTAL_LABELS = [ "Dental Access", "Dental Sealants", "Topical Fluoride" ].freeze
  TRIO_LABELS = [
    "Poor Glycemic Control",
    "Good Glycemic Control",
    "Controlling High Blood Pressure",
    "Depression Screening 12-17",
    "Depression Screening 18+"
  ].freeze
  DENTAL_PAIRS = {
    [ "Access to Dental Service", "Documented Dental Visit (GPRA)" ] => "Dental Access",
    [ "Dental Sealants", "With intact dental sealants (GPRA)" ] => "Dental Sealants",
    [ "Topical Fluoride", "With topical fluoride application (GPRA)" ] => "Topical Fluoride"
  }.freeze
  CRS_FIXTURE = File.expand_path("../fixtures/parity/crs-v26-2025-01-01_2025-12-31.json", __dir__).freeze
  REPO_FIXTURE = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__).freeze
  REPORT_JSON = File.expand_path("../../features/parity/report/parity_table.json", __dir__).freeze
  REPORT_MD = File.expand_path("../../features/parity/report/parity_table.md", __dir__).freeze

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
  end

  # -- measure tables ------------------------------------------------------------

  def test_parity_table_measures_append_the_three_dental_rows_after_the_five
    influenza = [ "Influenza 6 months-17", "Influenza 18+" ]
    assert_equal TRIO_LABELS + DENTAL_LABELS + influenza, TABLE::MEASURES
  end

  def test_dental_labels_are_national_gpra_report_dental_measure_keys
    assert_equal GPRA::DENTAL_MEASURES.keys, DENTAL_LABELS
  end

  def test_recorder_maps_each_dental_crs_numerator_list_to_its_label
    DENTAL_PAIRS.each do |pair, label|
      assert_equal label, RECORDER::MEASURE_LABELS[pair], "MEASURE_LABELS #{pair.inspect}"
    end
    assert_equal TABLE::MEASURES.sort, RECORDER::MEASURE_LABELS.values.sort
  end

  def test_each_recorder_dental_pair_names_a_crs_measure_and_its_numerator_list
    DENTAL_PAIRS.each_key do |crs_name, list_name|
      measure = REPORT::MEASURES.find { |item| item.name == crs_name }
      refute_nil measure, "no CrsReport measure named #{crs_name.inspect}"
      assert_includes measure.lists.fetch(:numerator).values, list_name
    end
  end

  # -- generation ----------------------------------------------------------------

  def test_rpms_rendering_answers_the_dental_rows_from_rook
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      table = generate(root, write_fixture(root, fixture_golden_master))
      DENTAL_LABELS.each do |label|
        cell = table.cell(label, "rpms")
        assert_equal "determined", cell.fetch("status"), label
        assert_equal 0, cell.fetch("mismatch_count"), label
      end
      # 21 + the six influenza patients RP026..RP031 (rook#257), all user population
      assert_equal 27, table.cell("Dental Access", "rpms").fetch("denominator")
      assert_equal 2, table.cell("Dental Access", "rpms").fetch("numerator")
    end
  end

  def test_every_platform_has_a_cell_on_each_dental_row
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      table = generate(root, write_fixture(root, fixture_golden_master))
      labels = table.to_h.fetch("measures").map { |row| row.fetch("measure") }
      assert_equal TABLE::MEASURES, labels
      DENTAL_LABELS.each do |label|
        TABLE::PLATFORMS.each { |platform| refute_nil table.cell(label, platform), "#{label} #{platform}" }
      end
    end
  end

  # Issue scenario: a dental mismatch without a cause fails the table.
  def test_crs_sealant_numerator_rook_lacks_without_a_cause_raises_naming_parity_id_and_measure
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      golden = JSON.parse(File.read(CRS_FIXTURE, encoding: "UTF-8"))
      sealants = golden.fetch("measures").fetch("Dental Sealants")
      assert_includes sealants.fetch("denominator"), "RP022"
      sealants["numerator"] = (sealants.fetch("numerator") + [ "RP022" ]).sort
      golden_dir = File.join(root, "golden")
      FileUtils.mkdir_p(golden_dir)
      golden_path = File.join(golden_dir, File.basename(CRS_FIXTURE))
      File.write(golden_path, "#{JSON.pretty_generate(golden)}\n")

      error = assert_raises(TABLE::UnexplainedMismatch) { generate(root, golden_path) }
      assert_includes error.message, "RP022"
      assert_includes error.message, "Dental Sealants"
      assert_match(/Dental Sealants rpms RP022 numerator/, error.message)
    end
  end

  def test_fixture_sealant_numerator_rook_lacks_without_a_cause_raises_naming_parity_id_and_measure
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      golden = fixture_golden_master
      sealants = golden.fetch("measures").fetch("Dental Sealants")
      sealants["numerator"] = (Array(sealants["numerator"]) + [ "RP024" ]).uniq
      error = assert_raises(TABLE::UnexplainedMismatch) { generate(root, write_fixture(root, golden)) }
      assert_includes error.message, "RP024"
      assert_includes error.message, "Dental Sealants"
    end
  end

  def test_crs_golden_fixture_records_the_dental_rows_for_the_shipped_population
    golden = TABLE.load_golden_master(CRS_FIXTURE, population: @population)
    DENTAL_LABELS.each { |label| assert golden.measures.key?(label), "fixture lacks #{label}" }
  end

  # -- committed report ----------------------------------------------------------

  def test_committed_report_json_has_the_dental_rows_for_every_platform
    json = JSON.parse(File.read(REPORT_JSON, encoding: "UTF-8"))
    DENTAL_LABELS.each do |label|
      row = json.fetch("measures").find { |entry| entry.fetch("measure") == label }
      refute_nil row, "committed parity_table.json lacks the #{label} row"
      assert_equal TABLE::PLATFORMS.sort, row.fetch("cells").keys.sort, "#{label} cells"
    end
  end

  def test_committed_report_markdown_has_the_dental_rows
    markdown = File.read(REPORT_MD, encoding: "UTF-8")
    DENTAL_LABELS.each do |label|
      line = markdown.lines.find { |text| text.start_with?("| #{label} |") }
      refute_nil line, "committed parity_table.md lacks the #{label} row"
      assert_equal TABLE::PLATFORMS.size + 3, line.count("|"), "#{label} row must carry every platform"
    end
  end

  private

  def fixture_golden_master
    YAML.safe_load_file(REPO_FIXTURE, permitted_classes: [ Date ], aliases: false)
  end

  def write_fixture(root, data)
    path = File.join(root, "golden.yml")
    File.write(path, YAML.dump(data))
    path
  end

  def generate(root, golden_path)
    causes = File.join(root, "causes.yml")
    File.write(causes, YAML.dump({ "causes" => [] }))
    TABLE.generate(population: @population, renderings_root: root, golden_master_path: golden_path,
      causes_path: causes)
  end
end
