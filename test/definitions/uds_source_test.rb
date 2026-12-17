# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"
require_relative "../support/definitions_uds_helpers"

# The 2025 UDS Manual recorded as text (rook#241, first slice). The factory cannot fetch the
# PDF, so its page count and sha256 are recorded as "pending", never invented; the text
# rendering is not committed, and its section of the provenance note records no sha256.
class DefinitionsUdsSourceTest < Minitest::Test
  include DefinitionsTestHelpers

  U = DefinitionsUdsSpec

  def require_provenance!
    problem = U.provenance_problem
    flunk problem if problem
  end

  def pdf_row(field)
    require_provenance!
    U.provenance_row(U::PDF_HEADING, field)
  end

  def test_provenance_title_names_the_2025_uniform_data_system_manual
    title = pdf_row("Title")
    assert_includes title, "Uniform Data System"
    assert_includes title, "2025"
  end

  def test_provenance_publisher_is_hrsa
    assert_includes pdf_row("Publisher"), "Health Resources and Services Administration"
  end

  def test_provenance_names_the_pdf_file
    assert_equal "`#{U::PDF_NAME}`", pdf_row("File")
  end

  def test_provenance_url_is_the_hrsa_manual_url
    assert_equal U::URL, U.bare(pdf_row("URL"))
  end

  def test_provenance_page_count_is_pending
    assert_equal U::PENDING, pdf_row("Pages"), "the page count is not known in the repo; record it as pending"
  end

  def test_provenance_pdf_sha256_is_pending
    assert_equal U::PENDING, pdf_row("sha256"), "the PDF sha256 is not known in the repo; record it as pending"
  end

  def test_provenance_has_one_pdf_sha256_row
    require_provenance!
    rows = U.table_rows(U::PDF_HEADING).select { |field, _| field == "sha256" }
    assert_equal 1, rows.size, "the PDF table has exactly one sha256 row"
  end

  def test_rendering_section_names_the_rendering_and_records_no_sha256
    require_provenance!
    section = U.section_lines(U::TEXT_HEADING).join
    file = U.table_rows(U::TEXT_HEADING).find { |field, _| field == "File" }
    assert file, "the rendering section has a File row"
    assert_includes file.last, U::RENDERING_NAME, "the File row names #{U::RENDERING_NAME}"
    refute_match U::SHA256_ROW, section, "the rendering is pending; its section records no sha256"
    refute(U.table_rows(U::TEXT_HEADING).any? { |field, _| field == "sha256" },
           "the rendering is pending; its section has no sha256 row")
  end

  def test_the_source_directory_holds_only_the_provenance_note
    require_provenance!
    assert_equal [ "PROVENANCE.md" ], U.entries_under(U::SOURCE_DIR).sort,
                 "#{U::SOURCE_DIR_REL}/ holds only PROVENANCE.md until the rendering is committed"
    tracked = U.tracked_files.select { |rel| rel.start_with?("#{U::SOURCE_DIR_REL}/") }
    refute_includes tracked, "#{U::SOURCE_DIR_REL}/#{U::RENDERING_NAME}", "the rendering is not committed"
    assert_empty U.committed_pdfs, "no PDF is committed anywhere in the repository"
  end
end
