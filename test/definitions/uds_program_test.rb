# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"
require_relative "../support/definitions_uds_helpers"

# definitions/hrsa-uds/program.yaml (rook#241, first slice): HRSA UDS is the second program
# after IHS CRS, recorded in the same program-neutral schema (ADR 0004). Its 2025 release is
# pending (the PDF's sha256 and page count are not known in the repository), so nothing but
# the program record is committed under definitions/hrsa-uds/.
class DefinitionsUdsProgramTest < Minitest::Test
  include DefinitionsTestHelpers

  U = DefinitionsUdsSpec

  def require_program!
    problem = U.program_problem
    flunk problem if problem
  end

  def test_the_program_record_has_exactly_the_keys_in_order_and_values
    offenses = U.program_record_offenses
    assert_empty offenses, offenses.join("\n")
  end

  def test_the_program_record_is_restricted_yaml
    require_program!
    offenses = D.yaml_style_offenses(U.program_path, U::PROGRAM_REL)
    assert_empty offenses, "restricted YAML style offenses:\n#{offenses.join("\n")}"
  end

  def test_the_program_record_validates_against_the_schema
    require_program!
    require_json_schemer!
    offenses = D.schema_offenses(D::DEFINITIONS_ROOT, only: [ U::PROGRAM_REL ])
    assert_empty offenses, "schema offenses:\n#{offenses.join("\n")}"
  end

  def test_the_program_record_has_the_crs_schema_version
    require_program!
    assert_equal U.crs_program_record.fetch("schema_version"), U.program_record["schema_version"],
                 "hrsa-uds and ihs-crs share one schema version"
  end

  # Scenario: The schema stays program-neutral.
  def test_both_programs_validate_against_the_same_single_schema
    require_json_schemer!
    assert_equal [ D::SCHEMA_REL ], U.schema_dir_rels, "definitions/schema/ holds only #{D::SCHEMA_REL}"
    [ U::PROGRAM, U::CRS_PROGRAM ].each do |program|
      rels = U.program_data_rels(program)
      refute_empty rels, "definitions/#{program}/ holds no data files to validate"
      offenses = D.schema_offenses(D::DEFINITIONS_ROOT, only: rels)
      assert_empty offenses, "#{program} schema offenses:\n#{offenses.first(40).join("\n")}"
      versions = rels.map { |rel| D.load_data(definitions_path(rel))["schema_version"] }.uniq
      assert_equal [ "1" ], versions, "every #{program} data file is schema_version \"1\""
    end
  end

  def test_the_schema_names_no_uds_program
    text = U.schema_text
    [ "UDS", "HRSA", "hrsa-uds" ].each do |word|
      refute_includes text, word, "the schema must not assume a program (found #{word.inspect})"
    end
  end

  def test_hrsa_uds_holds_only_its_program_record_while_2025_is_pending
    assert File.directory?(U::PROGRAM_DIR), "definitions/#{U::PROGRAM}/ is not committed"
    assert_equal [ "program.yaml" ], D.files_under(U::PROGRAM_DIR),
                 "definitions/#{U::PROGRAM}/ holds only program.yaml while 2025 is pending"
    refute File.exist?(definitions_path(U::RELEASE_REL)), "definitions/#{U::RELEASE_REL}/ must not exist yet"
    refute File.exist?(definitions_path(U::LOCK_REL)), "definitions/#{U::LOCK_REL} must not exist yet"
  end
end
