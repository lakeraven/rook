# frozen_string_literal: true

require "test_helper"
require "date"
require "fileutils"
require "json"
require "tmpdir"
require "yaml"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"
require_relative "../../features/parity/support/parity_table"

class ParityTableTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  TABLE = ParityHarness::ParityTable
  REPO_FIXTURE = File.expand_path("../../features/parity/golden_master/fixture.yml", __dir__)
  COMMITTED_CAUSES = File.expand_path("../../features/parity/mismatch_causes.yml", __dir__).freeze

  RPMS_COUNTS = {
    "Poor Glycemic Control" => { denominator: 5, numerator: 2 },
    "Good Glycemic Control" => { denominator: 5, numerator: 1 },
    "Controlling High Blood Pressure" => { denominator: 4, numerator: 3 },
    "Depression Screening 12-17" => { denominator: 4, numerator: 3 },
    "Depression Screening 18+" => { denominator: 15, numerator: 1 },
    "Dental Access" => { denominator: 21, numerator: 2 },
    "Dental Sealants" => { denominator: 3, numerator: 0 },
    "Topical Fluoride" => { denominator: 4, numerator: 0 }
  }.freeze

  COMMERCIAL = (RENDERER::PLATFORMS - %w[rpms]).freeze

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
  end

  # Dental labels (rook#150) are NationalGpraReport::DENTAL_MEASURES keys.
  def test_measures_match_each_distinct_national_gpra_report_measure_id_once
    gpra = Rook::Crs::NationalGpraReport
    report = gpra::MEASURES.merge(gpra::DENTAL_MEASURES)
    expected_ids = report.values.map { |factory| factory.call.id }.uniq.sort
    table_ids = TABLE::MEASURES.map { |label| report.fetch(label).call.id }
    assert_equal TABLE::MEASURES.size, table_ids.uniq.size
    assert_equal expected_ids, table_ids.sort.uniq
  end

  def test_platforms_equal_population_renderer_platforms
    assert_equal RENDERER::PLATFORMS, TABLE::PLATFORMS
  end

  def test_causes_constant_lists_the_four_allowed_causes
    assert_equal %w[supplemental-fact rook-bug crs-bug intentional-modernization], TABLE::CAUSES
  end

  def test_committed_fixture_golden_master_loads_with_fixture_source_and_every_measure
    golden = TABLE.load_golden_master(REPO_FIXTURE, population: @population)
    assert_equal "fixture", golden.source
    TABLE::MEASURES.each do |label|
      assert_includes golden.measures.keys, label, "fixture golden master missing #{label.inspect}"
    end
  end

  # -- golden master loader: ArgumentError -------------------------------------

  def test_golden_master_unknown_top_level_key_raises_argument_error
    data = fixture_golden_master
    data["extra"] = "x"
    assert_golden_master_loader_error(data, /unknown/i)
  end

  def test_golden_master_unknown_measure_field_raises_argument_error
    data = fixture_golden_master
    data["measures"]["Poor Glycemic Control"]["extra"] = []
    assert_golden_master_loader_error(data, /unknown/i)
  end

  def test_golden_master_invalid_source_raises_argument_error
    data = fixture_golden_master.merge("source" => "live-crs")
    assert_golden_master_loader_error(data, /source/i)
  end

  def test_golden_master_crs_recording_source_raises_argument_error
    data = fixture_golden_master.merge("source" => "crs-recording")
    Dir.mktmpdir do |dir|
      path = write_yaml(dir, "golden.yml", data)
      error = assert_raises(ArgumentError) {
        TABLE.load_golden_master(path, population: @population)
      }
      assert_match(/fixture|recording pipeline/i, error.message)
      assert_includes error.message, "golden.yml"
    end
  end

  def test_golden_master_description_must_contain_not_crs_output_phrase
    data = fixture_golden_master.merge(
      "description" => "Hand-written golden master for parity table generator tests."
    )
    assert_golden_master_loader_error(data, /not CRS output/i)
  end

  def test_golden_master_period_mismatch_raises_argument_error
    data = fixture_golden_master
    data["period"] = { "start" => "2024-01-01", "end" => "2024-12-31" }
    assert_golden_master_loader_error(data, /period/i)
  end

  def test_golden_master_unknown_parity_id_raises_argument_error
    data = fixture_golden_master
    data["measures"]["Poor Glycemic Control"]["denominator"] << "RP999"
    assert_golden_master_loader_error(data, /parity|RP999/i)
  end

  def test_golden_master_repeated_parity_id_in_list_raises_argument_error
    data = fixture_golden_master
    data["measures"]["Poor Glycemic Control"]["denominator"] = %w[RP001 RP001]
    assert_golden_master_loader_error(data, /repeat/i)
  end

  def test_golden_master_numerator_not_in_denominator_raises_argument_error
    data = fixture_golden_master
    data["measures"]["Poor Glycemic Control"]["numerator"] = %w[RP002]
    assert_golden_master_loader_error(data, /numerator|denominator/i)
  end

  def test_golden_master_exclusion_on_measure_without_exclusion_raises_argument_error
    data = fixture_golden_master
    data["measures"]["Poor Glycemic Control"]["exclusion"] = []
    assert_golden_master_loader_error(data, /exclusion/i)
  end

  def test_golden_master_unknown_measure_label_raises_argument_error
    data = fixture_golden_master
    data["measures"]["Not A Measure"] = { "denominator" => [], "numerator" => [] }
    assert_golden_master_loader_error(data, /measure/i)
  end

  def test_golden_master_omitted_implemented_measure_is_not_an_error
    data = fixture_golden_master
    data["measures"].delete("Poor Glycemic Control")
    golden = load_golden_from_hash(data)
    refute_includes golden.measures.keys, "Poor Glycemic Control"
  end

  def test_golden_master_empty_denominator_raises_argument_error_naming_measure
    data = fixture_golden_master
    data["measures"]["Poor Glycemic Control"]["denominator"] = []
    assert_golden_master_loader_error(data, /Poor Glycemic Control|verifies nothing|denominator/i)
  end

  def test_golden_master_empty_numerator_list_is_allowed
    data = fixture_golden_master
    data["measures"]["Poor Glycemic Control"]["numerator"] = []
    golden = load_golden_from_hash(data)
    membership = golden.measures.fetch("Poor Glycemic Control")
    assert_empty membership.numerator
    refute_empty membership.denominator
  end

  def test_golden_master_recording_key_on_fixture_source_raises_argument_error
    data = fixture_golden_master.merge(
      "recording" => {
        "openrpms_release" => "synthetic-openrpms",
        "recorded_on" => "2025-06-01",
        "report_file" => "synthetic_report.txt",
        "report_sha256" => "a" * 64
      }
    )
    assert_golden_master_loader_error(data, /unknown.*recording|recording/i)
  end

  def test_golden_master_more_than_one_yaml_document_raises_argument_error
    Dir.mktmpdir do |dir|
      period = fixture_golden_master.fetch("period")
      path = File.join(dir, "golden.yml")
      File.write(path, <<~YAML)
        ---
        source: fixture
        description: Hand-written fixture for building the parity table generator. Not CRS output.
        period:
          start: #{period.fetch("start")}
          end: #{period.fetch("end")}
        measures: {}
        ---
        junk: true
      YAML
      error = assert_raises(ArgumentError) {
        TABLE.load_golden_master(path, population: @population)
      }
      assert_match(/more than one YAML document/i, error.message)
      assert_includes error.message, "golden.yml"
    end
  end

  def test_causes_file_more_than_one_yaml_document_raises_argument_error
    Dir.mktmpdir do |dir|
      path = File.join(dir, "causes.yml")
      File.write(path, <<~YAML)
        causes: []
        ---
        junk: true
      YAML
      error = assert_raises(ArgumentError) {
        TABLE.load_causes(path, population: @population)
      }
      assert_match(/more than one YAML document/i, error.message)
      assert_includes error.message, "causes.yml"
    end
  end

  def test_golden_master_duplicate_yaml_mapping_key_raises_argument_error
    Dir.mktmpdir do |dir|
      path = File.join(dir, "golden.yml")
      period = fixture_golden_master.fetch("period")
      File.write(path, <<~YAML)
        source: fixture
        source: live-crs
        description: Hand-written fixture for building the parity table generator. Not CRS output.
        period:
          start: #{period.fetch("start")}
          end: #{period.fetch("end")}
        measures: {}
      YAML
      error = assert_raises(ArgumentError) { TABLE.load_golden_master(path, population: @population) }
      assert_match(/source|duplicate|twice/i, error.message)
      assert_includes error.message, "golden.yml"
    end
  end

  def test_causes_file_duplicate_yaml_mapping_key_raises_argument_error
    Dir.mktmpdir do |dir|
      path = File.join(dir, "causes.yml")
      File.write(path, <<~YAML)
        causes: []
        causes:
          - measure: Poor Glycemic Control
      YAML
      error = assert_raises(ArgumentError) { TABLE.load_causes(path, population: @population) }
      assert_match(/causes|duplicate|twice/i, error.message)
      assert_includes error.message, "causes.yml"
    end
  end

  # -- causes loader: ArgumentError / StaleCause -------------------------------

  def test_causes_unknown_entry_key_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("extra" => "x") ] }
    assert_causes_loader_error(yaml, /unknown/i)
  end

  def test_causes_unknown_measure_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("measure" => "Not A Measure") ] }
    assert_causes_loader_error(yaml, /measure/i)
  end

  def test_causes_unknown_platform_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("platform" => "not-a-platform") ] }
    assert_causes_loader_error(yaml, /platform/i)
  end

  def test_causes_unknown_cause_token_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("cause" => "unknown-cause") ] }
    assert_causes_loader_error(yaml, /cause/i)
  end

  def test_causes_empty_note_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("note" => "") ] }
    assert_causes_loader_error(yaml, /note/i)
  end

  def test_causes_missing_note_raises_argument_error
    entry = valid_cause_entry
    entry.delete("note")
    yaml = { "causes" => [ entry ] }
    assert_causes_loader_error(yaml, /note/i)
  end

  def test_causes_empty_parity_ids_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("parity_ids" => []) ] }
    assert_causes_loader_error(yaml, /parity/i)
  end

  def test_causes_unknown_parity_id_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("parity_ids" => [ "RP999" ]) ] }
    assert_causes_loader_error(yaml, /parity|RP999/i)
  end

  def test_causes_duplicate_measure_platform_parity_id_and_population_raises_argument_error
    entry = valid_cause_entry
    yaml = { "causes" => [ entry, entry.merge("note" => "second copy") ] }
    assert_causes_loader_error(yaml, /twice|duplicate|repeat/i)
  end

  def test_causes_missing_population_raises_argument_error
    entry = valid_cause_entry
    entry.delete("population")
    yaml = { "causes" => [ entry ] }
    assert_causes_loader_error(yaml, /population/i)
  end

  def test_causes_unknown_population_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("population" => "not-a-population") ] }
    assert_causes_loader_error(yaml, /population/i)
  end

  def test_causes_missing_rook_raises_argument_error
    entry = valid_cause_entry
    entry.delete("rook")
    yaml = { "causes" => [ entry ] }
    assert_causes_loader_error(yaml, /rook/i)
  end

  def test_causes_unknown_rook_value_raises_argument_error
    yaml = { "causes" => [ valid_cause_entry.merge("rook" => "maybe") ] }
    assert_causes_loader_error(yaml, /rook/i)
  end

  def test_causes_note_with_newline_raises_argument_error_naming_file
    yaml = { "causes" => [ valid_cause_entry.merge("note" => "line one\nline two") ] }
    assert_causes_loader_error(yaml, /note|newline/i)
  end

  def test_causes_note_with_carriage_return_raises_argument_error_naming_file
    yaml = { "causes" => [ valid_cause_entry.merge("note" => "carriage\return") ] }
    assert_causes_loader_error(yaml, /note|\r/i)
  end

  def test_causes_note_with_pipe_raises_argument_error_naming_file
    yaml = { "causes" => [ valid_cause_entry.merge("note" => "a|b") ] }
    assert_causes_loader_error(yaml, /note|\|/i)
  end

  def test_causes_note_with_angle_brackets_raises_argument_error_naming_file
    yaml = { "causes" => [ valid_cause_entry.merge("note" => "<!-- hidden") ] }
    assert_causes_loader_error(yaml, /note|<|>/i)
  end

  # -- whole rendering ---------------------------------------------------------

  def test_empty_epic_patient_ndjson_raises_argument_error
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      File.write(File.join(root, "epic", "primary_fhir", "Patient.ndjson"), "")
      causes_path = write_causes(root, commercial_causes_yaml)

      error = assert_raises(ArgumentError) {
        generate_table(renderings_root: root, causes_path: causes_path)
      }
      assert_includes error.message, "epic"
    end
  end

  def test_rpms_rendering_missing_patients_raises_argument_error_naming_ids
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      missing_ids = %w[RP007 RP010 RP012]
      path = File.join(root, "rpms", "primary_fhir", "Patient.ndjson")
      kept = File.readlines(path).select { |line|
        patient = JSON.parse(line)
        !missing_ids.include?(parity_id_on_patient(patient))
      }
      File.write(path, kept.join)
      causes_path = write_causes(root, commercial_causes_yaml)

      error = assert_raises(ArgumentError) {
        generate_table(renderings_root: root, causes_path: causes_path)
      }
      assert_includes error.message, "rpms"
      missing_ids.each { |id| assert_includes error.message, id }
    end
  end

  def test_missing_epic_supplemental_directory_raises_argument_error
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      FileUtils.rm_rf(File.join(root, "epic", "supplemental"))
      causes_path = write_causes(root, commercial_causes_yaml)

      error = assert_raises(ArgumentError) {
        generate_table(renderings_root: root, causes_path: causes_path)
      }
      assert_includes error.message, "epic"
      assert_match(/supplemental/i, error.message)
    end
  end

  # -- generation --------------------------------------------------------------

  def test_rpms_only_renderings_yield_determined_rpms_cells_and_not_determined_elsewhere
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      table = generate_table(renderings_root: root, causes_path: empty_causes_path(root))

      TABLE::MEASURES.each do |measure|
        rpms = table.cell(measure, "rpms")
        assert_equal "determined", rpms.fetch("status"), measure
        counts = RPMS_COUNTS.fetch(measure)
        assert_equal counts.fetch(:denominator), rpms.fetch("denominator")
        assert_equal counts.fetch(:numerator), rpms.fetch("numerator")
        assert_nil rpms.fetch("exclusion")
        assert_equal 0, rpms.fetch("mismatch_count")
        assert_empty rpms.fetch("mismatches")

        COMMERCIAL.each do |platform|
          cell = table.cell(measure, platform)
          assert_equal "not determined", cell.fetch("status"), "#{measure} #{platform}"
          assert_match(/rendering|missing/i, cell.fetch("reason"))
        end
      end

      refute table.complete?
      assert table.incomplete_reasons.any? { |r| r.match?(/fixture|CRS/i) }
    end
  end

  # rook#255: commercial platforms read beneficiary class, GPRA community and
  # clinic code from the supplemental feed, so every platform column carries
  # the rpms numbers and no mismatch.
  def test_full_renderings_match_the_golden_master_on_every_platform
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      table = generate_table(renderings_root: root, causes_path: empty_causes_path(root))

      TABLE::MEASURES.each do |measure|
        counts = RPMS_COUNTS.fetch(measure)
        TABLE::PLATFORMS.each do |platform|
          cell = table.cell(measure, platform)
          assert_equal "determined", cell.fetch("status"), "#{measure} #{platform}"
          assert_equal counts.fetch(:denominator), cell.fetch("denominator"), "#{measure} #{platform}"
          assert_equal counts.fetch(:numerator), cell.fetch("numerator"), "#{measure} #{platform}"
          assert_nil cell.fetch("exclusion")
          assert_equal 0, cell.fetch("mismatch_count"), "#{measure} #{platform}"
          assert_empty cell.fetch("mismatches"), "#{measure} #{platform}"
        end
      end

      assert_equal TABLE::MEASURES.size, table.to_h.fetch("measures").size
      assert_equal TABLE::PLATFORMS, table.to_h.fetch("platforms")
    end
  end

  def test_unexplained_mismatch_raises_naming_measure_platform_and_parity_id
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      golden = fixture_golden_master
      dep = golden["measures"]["Depression Screening 18+"]
      dep["numerator"] = (dep["numerator"] + [ "RP009" ]).uniq
      golden_path = write_yaml(root, "golden.yml", golden)
      causes_path = empty_causes_path(root)

      error = assert_raises(TABLE::UnexplainedMismatch) {
        TABLE.generate(
          population: @population, renderings_root: root,
          golden_master_path: golden_path, causes_path: causes_path
        )
      }
      message = error.message
      assert_includes message, "Depression Screening 18+"
      assert_includes message, "rpms"
      assert_includes message, "RP009"
      assert_match(/numerator/i, message)
    end
  end

  def test_causes_on_not_rendered_platform_are_ignored_and_generation_succeeds
    Dir.mktmpdir do |root|
      RENDERER::PLATFORMS.each do |platform|
        next if platform == "cerner"

        @renderer.render(platform, root: root)
      end
      causes_path = write_causes(root, platform_causes_yaml("cerner"))

      table = generate_table(renderings_root: root, causes_path: causes_path)

      TABLE::MEASURES.each do |measure|
        cell = table.cell(measure, "cerner")
        assert_equal "not determined", cell.fetch("status"), "#{measure} cerner"
        assert_match(/rendering|missing/i, cell.fetch("reason"))
      end
    end
  end

  def test_stale_cause_raises_naming_measure_platform_parity_id_and_population
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      yaml = commercial_causes_yaml
      yaml["causes"] << {
        "measure" => "Poor Glycemic Control",
        "platform" => "rpms",
        "population" => "denominator",
        "rook" => "out",
        "parity_ids" => [ "RP001" ],
        "cause" => "rook-bug",
        "note" => "Recorded against a matching rpms cell with no mismatch."
      }
      causes_path = write_causes(root, yaml)

      error = assert_raises(TABLE::StaleCause) {
        generate_table(renderings_root: root, causes_path: causes_path)
      }
      assert_includes error.message, "Poor Glycemic Control"
      assert_includes error.message, "rpms"
      assert_includes error.message, "RP001"
      assert_match(/denominator/i, error.message)
    end
  end

  def test_cause_with_wrong_rook_direction_raises_unexplained_mismatch
    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      golden = fixture_golden_master
      ggc = golden["measures"]["Good Glycemic Control"]
      ggc["numerator"] = ggc["numerator"].reject { |id| id == "RP008" }
      golden_path = write_yaml(root, "golden.yml", golden)
      yaml = {
        "causes" => [ {
          "measure" => "Good Glycemic Control",
          "platform" => "rpms",
          "population" => "numerator",
          "rook" => "out",
          "parity_ids" => [ "RP008" ],
          "cause" => "intentional-modernization",
          "note" => "Wrong direction: rook is in the numerator for RP008."
        } ]
      }
      causes_path = write_causes(root, yaml)

      error = assert_raises(TABLE::UnexplainedMismatch) {
        TABLE.generate(
          population: @population, renderings_root: root,
          golden_master_path: golden_path, causes_path: causes_path
        )
      }
      message = error.message
      assert_includes message, "Good Glycemic Control"
      assert_includes message, "rpms"
      assert_includes message, "RP008"
      assert_match(/numerator/i, message)
    end
  end

  def test_cause_for_numerator_only_when_denominator_mismatches_raises_stale_cause
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      golden = fixture_golden_master
      golden["measures"]["Poor Glycemic Control"]["denominator"] = %w[RP001 RP008 RP015 RP018]
      golden_path = write_yaml(root, "golden.yml", golden)
      # rook#255: every platform now finds RP014, so each needs the cause.
      yaml = { "causes" => TABLE::PLATFORMS.map { |platform|
        {
          "measure" => "Poor Glycemic Control",
          "platform" => platform,
          "population" => "denominator",
          "rook" => "in",
          "parity_ids" => [ "RP014" ],
          "cause" => "intentional-modernization",
          "note" => "Golden fixture omits RP014 from the denominator for this scenario."
        }
      } }
      yaml["causes"] << {
        "measure" => "Poor Glycemic Control",
        "platform" => "rpms",
        "population" => "numerator",
        "rook" => "in",
        "parity_ids" => [ "RP014" ],
        "cause" => "rook-bug",
        "note" => "RP014 only mismatches in the denominator on rpms."
      }
      causes_path = write_causes(root, yaml)

      error = assert_raises(TABLE::StaleCause) {
        TABLE.generate(
          population: @population, renderings_root: root,
          golden_master_path: golden_path, causes_path: causes_path
        )
      }
      assert_includes error.message, "Poor Glycemic Control"
      assert_includes error.message, "rpms"
      assert_includes error.message, "RP014"
      assert_match(/numerator/i, error.message)
    end
  end

  def test_missing_golden_master_path_marks_every_cell_not_determined
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      missing = File.join(root, "no-golden-master.yml")
      table = generate_table(
        renderings_root: root, golden_master_path: missing, causes_path: empty_causes_path(root)
      )

      TABLE::MEASURES.each do |measure|
        TABLE::PLATFORMS.each do |platform|
          cell = table.cell(measure, platform)
          assert_equal "not determined", cell.fetch("status")
          assert_match(/golden master/i, cell.fetch("reason"))
        end
        row = table.to_h.fetch("measures").find { |entry| entry.fetch("measure") == measure }
        assert_nil row.fetch("golden")
      end
      refute table.complete?
    end
  end

  def test_fixture_source_marks_table_incomplete_even_when_all_cells_determined
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      table = generate_table(renderings_root: root, causes_path: write_causes(root, commercial_causes_yaml))

      TABLE::MEASURES.each do |measure|
        TABLE::PLATFORMS.each do |platform|
          assert_equal "determined", table.cell(measure, platform).fetch("status")
        end
      end
      refute table.complete?
      assert table.incomplete_reasons.any? { |r| r.match?(/hand-written fixture|not CRS output/i) }
    end
  end

  def test_determined_cells_and_golden_exclusion_are_nil_never_zero
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      table = generate_table(renderings_root: root, causes_path: write_causes(root, commercial_causes_yaml))

      table.to_h.fetch("measures").each do |row|
        refute_nil row.fetch("golden"), "expected golden for #{row.fetch('measure')} with fixture golden master"
        assert_nil row.fetch("golden").fetch("exclusion")
        row.fetch("cells").each_value do |cell|
          next unless cell.fetch("status") == "determined"

          assert_nil cell.fetch("exclusion")
        end
      end
    end
  end

  def test_golden_master_omitting_one_measure_marks_that_row_not_determined
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      golden = fixture_golden_master
      golden["measures"].delete("Good Glycemic Control")
      golden_path = write_yaml(root, "golden.yml", golden)
      causes_path = write_causes(root, commercial_causes_yaml)

      table = generate_table(
        renderings_root: root, golden_master_path: golden_path, causes_path: causes_path
      )

      row = table.to_h.fetch("measures").find { |entry| entry.fetch("measure") == "Good Glycemic Control" }
      assert_nil row.fetch("golden")
      TABLE::PLATFORMS.each do |platform|
        cell = table.cell("Good Glycemic Control", platform)
        assert_equal "not determined", cell.fetch("status"), platform
        assert_match(/golden master/i, cell.fetch("reason"))
      end

      (TABLE::MEASURES - [ "Good Glycemic Control" ]).each do |measure|
        golden_counts = table.to_h.fetch("measures").find { |entry|
          entry.fetch("measure") == measure
        }.fetch("golden")
        refute_nil golden_counts, measure
        TABLE::PLATFORMS.each do |platform|
          assert_equal "determined", table.cell(measure, platform).fetch("status"), "#{measure}/#{platform}"
        end
      end
    end
  end

  def test_fixture_markdown_mismatch_lines_use_golden_not_crs_labels
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      golden_path, causes_path = explained_mismatch_inputs(root)
      table = generate_table(renderings_root: root, golden_master_path: golden_path, causes_path: causes_path)
      md = table.to_markdown
      refute_empty mismatch_bullets(md), "expected mismatch lines to check"
      mismatch_bullets(md).each do |line|
        refute_match(/\bCRS (in|out)\b/, line, "fixture mismatch line should not label CRS side: #{line}")
        assert_match(/\bgolden (in|out)\b/, line, "expected golden in/out on: #{line}")
      end
    end
  end

  def test_crs_bug_cause_raises_argument_error_naming_causes_file
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      yaml = platform_causes_yaml("epic")
      yaml["causes"].first["cause"] = "crs-bug"
      causes_path = write_causes(root, yaml)

      error = assert_raises(ArgumentError) {
        generate_table(renderings_root: root, causes_path: causes_path)
      }
      assert_match(/crs-bug|fixture/i, error.message)
      assert_includes error.message, "causes.yml"
    end
  end

  def test_generated_json_contains_no_crs_key_anywhere
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      table = generate_table(renderings_root: root, causes_path: write_causes(root, commercial_causes_yaml))
      text = JSON.pretty_generate(table.to_h) + "\n"
      refute_match(/"crs"/, text, "JSON text must not contain a crs key")
      refute_json_tree_contains_key(JSON.parse(text), "crs")
    end
  end

  def test_markdown_states_fixture_source_complete_flag_and_mismatch_lines
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      golden_path, causes_path = explained_mismatch_inputs(root)
      table = generate_table(renderings_root: root, golden_master_path: golden_path, causes_path: causes_path)
      md = table.to_markdown

      TABLE::PLATFORMS.each { |platform| assert_includes md, platform }
      assert_includes md, "hand-written fixture"
      assert_includes md, "not CRS output"
      refute_match(/\bCRS output\b/, md.gsub("not CRS output", ""))
      assert_includes md, "Complete: no"

      sample = table.cell("Depression Screening 18+", "epic").fetch("mismatches").first
      refute_nil sample, "expected an explained mismatch on epic"
      assert_includes md, "Depression Screening 18+"
      assert_includes md, "epic"
      assert_includes md, sample.fetch("parity_id")
      assert_includes md, "rook-bug"
    end

    Dir.mktmpdir do |root|
      @renderer.render("rpms", root: root)
      partial = generate_table(renderings_root: root, causes_path: empty_causes_path(root))
      assert_includes partial.to_markdown, "not determined"
    end
  end

  def test_to_h_round_trips_through_json_and_generation_is_byte_stable
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      causes_path = write_causes(root, commercial_causes_yaml)
      first = generate_table(renderings_root: root, causes_path: causes_path)
      second = generate_table(renderings_root: root, causes_path: causes_path)

      hash = first.to_h
      assert_equal hash, JSON.parse(JSON.generate(hash))
      assert_equal first.to_markdown, second.to_markdown
      assert_equal JSON.pretty_generate(hash) + "\n", JSON.pretty_generate(second.to_h) + "\n"
    end
  end

  def test_write_emits_markdown_and_json_under_dir
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      table = generate_table(renderings_root: root, causes_path: write_causes(root, commercial_causes_yaml))
      out = File.join(root, "report")
      table.write(out)

      json_path = File.join(out, "parity_table.json")
      md_path = File.join(out, "parity_table.md")
      assert_path_exists json_path
      assert_path_exists md_path
      assert_equal JSON.pretty_generate(table.to_h) + "\n", File.read(json_path, encoding: "UTF-8")
      assert_equal table.to_markdown, File.read(md_path, encoding: "UTF-8")
    end
  end

  def test_compare_names_measure_and_platform_for_one_changed_cell
    base = { "measure" => "Poor Glycemic Control", "platform" => "rpms", "status" => "determined",
             "denominator" => 4, "numerator" => 1 }
    left = { "measures" => [ { "measure" => "Poor Glycemic Control",
                               "cells" => { "rpms" => base.dup } } ] }
    changed = base.merge("numerator" => 2)
    right = { "measures" => [ { "measure" => "Poor Glycemic Control",
                                "cells" => { "rpms" => changed } } ] }
    diffs = TABLE.compare(left, right)
    refute_empty diffs
    assert diffs.any? { |line| line.include?("Poor Glycemic Control") && line.include?("rpms") }
  end

  def test_compare_reports_duplicate_measure_row_and_junk_row
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      causes_path = write_causes(root, commercial_causes_yaml)
      regenerated = generate_table(renderings_root: root, causes_path: causes_path).to_h
      committed = JSON.parse(JSON.generate(regenerated))
      poor = committed.fetch("measures").find { |row| row.fetch("measure") == "Poor Glycemic Control" }
      duplicate = JSON.parse(JSON.generate(poor))
      duplicate.fetch("cells").fetch("rpms")["numerator"] = 99
      committed.fetch("measures").unshift(duplicate)
      committed.fetch("measures") << { "junk" => true }

      diffs = TABLE.compare(committed, regenerated)
      refute_empty diffs

      gen_args = {
        population: @population, renderings_root: root,
        golden_master_path: REPO_FIXTURE, causes_path: causes_path
      }
      committed_dir = File.join(root, "committed")
      FileUtils.mkdir_p(committed_dir)
      File.write(File.join(committed_dir, "parity_table.json"), "#{JSON.pretty_generate(committed)}\n")
      File.write(File.join(committed_dir, "parity_table.md"), "stale markdown\n")

      assert_raises(TABLE::Drift) { TABLE.check!(committed_dir: committed_dir, **gen_args) }
    end
  end

  def test_check_raises_drift_when_committed_json_differs
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      causes_path = write_causes(root, commercial_causes_yaml)
      gen_args = {
        population: @population, renderings_root: root,
        golden_master_path: REPO_FIXTURE, causes_path: causes_path
      }
      table = TABLE.generate(**gen_args)
      committed = File.join(root, "committed")
      table.write(committed)

      json_path = File.join(committed, "parity_table.json")
      committed_hash = JSON.parse(File.read(json_path, encoding: "UTF-8"))
      committed_hash["measures"].first["cells"].values.first["numerator"] = 0
      File.write(json_path, "#{JSON.pretty_generate(committed_hash)}\n")

      assert_raises(TABLE::Drift) { TABLE.check!(committed_dir: committed, **gen_args) }
    end
  end

  def test_check_raises_drift_when_committed_markdown_file_is_missing
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      causes_path = write_causes(root, commercial_causes_yaml)
      gen_args = {
        population: @population, renderings_root: root,
        golden_master_path: REPO_FIXTURE, causes_path: causes_path
      }
      committed = File.join(root, "committed")
      TABLE.generate(**gen_args).write(committed)

      md_path = File.join(committed, "parity_table.md")
      File.delete(md_path)

      error = assert_raises(TABLE::Drift) { TABLE.check!(committed_dir: committed, **gen_args) }
      assert_includes error.message, "parity_table.md"
    end
  end

  def test_check_raises_drift_when_only_markdown_differs
    Dir.mktmpdir do |root|
      render_all_platforms(root)
      causes_path = write_causes(root, commercial_causes_yaml)
      gen_args = {
        population: @population, renderings_root: root,
        golden_master_path: REPO_FIXTURE, causes_path: causes_path
      }
      committed = File.join(root, "committed")
      TABLE.generate(**gen_args).write(committed)

      md_path = File.join(committed, "parity_table.md")
      File.open(md_path, "a", encoding: "UTF-8") { |io| io.puts "# drift marker" }

      error = assert_raises(TABLE::Drift) { TABLE.check!(committed_dir: committed, **gen_args) }
      assert_includes error.message, "parity_table.md"
    end
  end

  private

  def mismatch_bullets(md)
    md.each_line.select { |line| line.start_with?("- ") && line.include?("|") }
  end

  def refute_json_tree_contains_key(value, forbidden_key, path = "$")
    case value
    when Hash
      value.each do |key, child|
        refute_equal forbidden_key, key.to_s, "unexpected #{forbidden_key.inspect} key at #{path}.#{key}"
        refute_json_tree_contains_key(child, forbidden_key, "#{path}.#{key}")
      end
    when Array
      value.each_with_index { |child, index|
        refute_json_tree_contains_key(child, forbidden_key, "#{path}[#{index}]")
      }
    end
  end

  def fixture_golden_master
    YAML.safe_load_file(REPO_FIXTURE, permitted_classes: [ Date ], aliases: false)
  end

  def load_golden_from_hash(data)
    Dir.mktmpdir do |dir|
      path = write_yaml(dir, "golden.yml", data)
      return TABLE.load_golden_master(path, population: @population)
    end
  end

  def assert_golden_master_loader_error(data, message_pattern)
    Dir.mktmpdir do |dir|
      path = write_yaml(dir, "golden.yml", data)
      error = assert_raises(ArgumentError) {
        TABLE.load_golden_master(path, population: @population)
      }
      assert_match message_pattern, error.message
      assert_includes error.message, "golden.yml"
    end
  end

  def assert_causes_loader_error(yaml, message_pattern)
    Dir.mktmpdir do |dir|
      path = write_yaml(dir, "causes.yml", yaml)
      error = assert_raises(ArgumentError) {
        TABLE.load_causes(path, population: @population)
      }
      assert_match message_pattern, error.message
      assert_includes error.message, "causes.yml"
    end
  end

  def synthetic_note
    "Synthetic cause recorded for a harness test."
  end

  # rook#255: every commercial platform matches the golden master, so no
  # commercial cause is recorded any more.
  def commercial_causes_yaml
    { "causes" => [] }
  end

  def valid_cause_entry
    {
      "measure" => "Poor Glycemic Control",
      "platform" => "epic",
      "population" => "denominator",
      "rook" => "out",
      "parity_ids" => [ "RP001" ],
      "cause" => "supplemental-fact",
      "note" => synthetic_note
    }
  end

  # Rook-out causes on +platform+ for every golden id of every measure. They
  # are stale wherever +platform+ is rendered and matches.
  def platform_causes_yaml(platform)
    golden = fixture_golden_master
    entries = TABLE::MEASURES.flat_map do |measure|
      row = golden.fetch("measures").fetch(measure)
      %w[denominator numerator].filter_map do |population|
        ids = row.fetch(population).sort
        next if ids.empty?

        {
          "measure" => measure, "platform" => platform, "population" => population,
          "rook" => "out", "parity_ids" => ids, "cause" => "rook-bug", "note" => synthetic_note
        }
      end
    end
    { "causes" => entries }
  end

  # A fixture golden master with RP009 added to the Depression Screening 18+
  # numerator, and a rook-bug cause for it on every platform, so each platform
  # carries one explained mismatch.
  def explained_mismatch_inputs(root)
    golden = fixture_golden_master
    dep = golden.fetch("measures").fetch("Depression Screening 18+")
    dep["numerator"] = (dep.fetch("numerator") + [ "RP009" ]).uniq
    golden_path = write_yaml(root, "golden.yml", golden)
    causes = TABLE::PLATFORMS.map { |platform|
      {
        "measure" => "Depression Screening 18+", "platform" => platform, "population" => "numerator",
        "rook" => "out", "parity_ids" => [ "RP009" ], "cause" => "rook-bug", "note" => synthetic_note
      }
    }
    [ golden_path, write_causes(root, { "causes" => causes }) ]
  end

  def parity_id_on_patient(patient)
    Array(patient["identifier"]).filter_map { |ident|
      next unless ident.is_a?(Hash) && ident["system"] == RENDERER::PARITY_ID_SYSTEM

      ident["value"]
    }.first
  end

  def render_all_platforms(root)
    RENDERER::PLATFORMS.each { |platform| @renderer.render(platform, root: root) }
    root
  end

  def generate_table(renderings_root:, causes_path:, golden_master_path: REPO_FIXTURE)
    TABLE.generate(
      population: @population,
      renderings_root: renderings_root,
      golden_master_path: golden_master_path,
      causes_path: causes_path
    )
  end

  def empty_causes_path(root)
    write_yaml(root, "causes.yml", { "causes" => [] })
  end

  def write_causes(root, yaml)
    write_yaml(root, "causes.yml", yaml)
  end

  def write_yaml(dir, name, data)
    path = File.join(dir, name)
    File.write(path, YAML.dump(data))
    path
  end
end
