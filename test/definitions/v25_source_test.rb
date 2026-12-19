# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"
require_relative "../support/definitions_v25_helpers"

# The CRS v25.0 source recorded as text (rook#233, first slice). The PDF is pinned by
# the sha256 docs/measures/evidence/crs-v25/evidence.lock.json already records; its URL
# and page count are not known in the repo yet and are recorded as "pending", never
# invented. No PDF is committed, and no v25 rendering or definitions exist yet.
class DefinitionsV25SourceTest < Minitest::Test
  include DefinitionsTestHelpers

  V = DefinitionsV25Spec

  def require_provenance!
    problem = V.provenance_problem
    flunk problem if problem
  end

  def pdf_row(field)
    require_provenance!
    V.provenance_row(V::PDF_HEADING, field)
  end

  def test_the_evidence_lock_pins_the_v25_pdf
    source = V.evidence_spec_source
    assert_equal V::PDF_NAME, source["file"]
    assert_equal V::PDF_SHA256, source["sha256"]
  end

  def test_provenance_title_is_the_evidence_lock_title
    assert_equal V.evidence_spec_source.fetch("title"), pdf_row("Title")
  end

  def test_provenance_publisher_is_the_indian_health_service
    assert_includes pdf_row("Publisher"), "Indian Health Service"
  end

  def test_provenance_names_the_pdf_file
    assert_includes pdf_row("File"), V::PDF_NAME
  end

  def test_provenance_url_is_pending
    assert_equal V::PENDING, pdf_row("URL"), "the v25 URL is not known in the repo; record it as pending"
  end

  def test_provenance_page_count_is_pending
    assert_equal V::PENDING, pdf_row("Pages"), "the v25 page count is not known in the repo; record it as pending"
  end

  def test_provenance_pdf_sha256_is_the_evidence_lock_sha256
    cell = pdf_row("sha256")
    match = cell.match(/\A`([0-9a-f]{64})`\z/)
    assert match, "the PDF sha256 row is not a backticked 64-hex value: #{cell.inspect}"
    assert_equal V.evidence_spec_source.fetch("sha256"), match[1]
    assert_equal V::PDF_SHA256, match[1]
  end

  def test_provenance_has_one_pdf_sha256_row
    require_provenance!
    rows = V.table_rows(V::PDF_HEADING).select { |field, _| field == "sha256" }
    assert_equal 1, rows.size, "the PDF table has exactly one sha256 row"
  end

  def test_rendering_section_names_the_rendering_and_records_no_sha256
    require_provenance!
    section = V.section_lines(V::TEXT_HEADING).join
    assert_includes section, V::RENDERING_NAME, "the rendering section names #{V::RENDERING_NAME}"
    refute_match V::SHA256_ROW, section, "the v25 rendering is pending; its section records no sha256"
    refute(V.table_rows(V::TEXT_HEADING).any? { |field, _| field == "sha256" },
           "the v25 rendering is pending; its section has no sha256 row")
  end

  def test_no_pdf_is_committed
    assert_empty V.committed_pdfs, "no PDF is committed anywhere in the repository"
  end

  def test_the_v25_source_directory_holds_only_the_provenance_note
    require_provenance!
    assert_equal [ "PROVENANCE.md" ], V.entries_under(V::SOURCE_DIR).sort,
                 "docs/measures/evidence/crs-v25/source/ holds only PROVENANCE.md until the rendering is committed"
    tracked = V.tracked_files.select { |rel| rel.start_with?("docs/measures/evidence/crs-v25/source/") }
    assert_empty tracked - [ "docs/measures/evidence/crs-v25/source/PROVENANCE.md" ],
                 "git tracks nothing but PROVENANCE.md under docs/measures/evidence/crs-v25/source/"
  end

  def test_no_v25_definitions_exist_without_the_rendering
    refute File.exist?(definitions_path(V::RELEASE_REL)), "definitions/#{V::RELEASE_REL} must not exist without the rendering"
    refute File.exist?(definitions_path(V::LOCK_REL)), "definitions/#{V::LOCK_REL} must not exist without the rendering"
    refute File.exist?(definitions_path("#{V::RELEASE_REL}.json")), "definitions/#{V::RELEASE_REL}.json must not exist"
  end
end
