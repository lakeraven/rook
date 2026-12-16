# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# definitions/ihs-crs/program.yaml and 26.0/source.yaml (rook#232): the program
# and the source recorded as text. PROVENANCE.md stays the single record of the
# rendering's sha256; source.yaml repeats only the PDF's, and the two must agree.
class DefinitionsProgramAndSourceTest < Minitest::Test
  include DefinitionsTestHelpers

  SOURCE_REL = "#{DefinitionsSpec::RELEASE_REL}/source.yaml".freeze

  def test_program_records_issuer_jurisdiction_cadence_and_terms
    program = committed("ihs-crs/program.yaml")
    assert_equal [ "1", "program" ], program.values_at("schema_version", "kind")
    assert_equal "Indian Health Service", program["issuer"]
    assert_match(/\AUS federal\b/i, program["jurisdiction"].to_s)
    assert_equal "annual", program["release_cadence"]
    assert_match(/public domain/i, program["source_terms"].to_s)
    assert_match(/US federal work/i, program["source_terms"].to_s)
  end

  def test_source_records_the_pdf_as_text
    source = committed(SOURCE_REL)
    assert_equal [ "1", "source", D::PROGRAM, D::RELEASE ], source.values_at("schema_version", "kind", "program", "release")
    assert_equal D.provenance_row(D::PDF_HEADING, "Title"), source["title"]
    assert_match(/Indian Health Service/, source["publisher"].to_s)
    assert_equal D.provenance_row(D::PDF_HEADING, "URL"), source["url"]
    assert_equal 100, source["page_count"]
    assert_match(/\A[0-9a-f]{64}\z/, source["pdf_sha256"].to_s)
    assert_includes File.read(definitions_path(SOURCE_REL), encoding: "UTF-8"), D::RENDERING_NAME,
                    "source.yaml names the committed text rendering"
  end

  def test_source_and_provenance_agree_on_the_pdf_sha256
    assert_equal "3f30ad4409e88c352be53e79082e77cc225f5462a09eaf5aa4441ca84586a4a4", D.pdf_sha256
    assert_equal D.pdf_sha256, committed(SOURCE_REL)["pdf_sha256"],
                 "source.yaml and PROVENANCE.md disagree on the PDF sha256"
  end

  def test_source_does_not_repeat_the_rendering_sha256
    path = definitions_path(SOURCE_REL)
    assert File.file?(path), "definitions/#{SOURCE_REL} is not committed"
    refute_includes File.read(path, encoding: "UTF-8"), D.rendering_sha256,
                    "PROVENANCE.md is the single record of the rendering's sha256"
  end

  def test_the_rendering_is_the_one_provenance_records
    assert_equal D.rendering_sha256, Digest::SHA256.file(D::RENDERING).hexdigest
    assert_equal 100, D.pages.size
  end
end
