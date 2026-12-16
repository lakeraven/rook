# frozen_string_literal: true

require "test_helper"
require "csv"
require "fileutils"
require "tmpdir"
require "rook/ingest"

# rook#157: a supplemental registration file read by TabularFeed through the
# +registration+ mapping kind. Synthetic data only.
class Rook::Ingest::SupplementalRegistrationFeedTest < Minitest::Test
  # The SupplementalJoin constants, spelled out so these tests fail on the
  # feed rules rather than on a missing constant.
  FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
  BENEFICIARY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
  ELIGIBILITY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-eligibility-status"
  OBS_CATEGORY_SYSTEM = "http://terminology.hl7.org/CodeSystem/observation-category"
  CHART_SYSTEM = "urn:example:rook:synthetic-chart"
  HEADER = %w[patient_identifier_system patient_identifier beneficiary_class eligibility_status].freeze
  SUPPLEMENTAL = Rook::SourceDescriptor.new(id: "synthetic-supplemental", platform: :epic, channel: :supplemental)
  REPORT = Rook::SourceDescriptor.new(id: "synthetic-reports", platform: :epic, channel: :report_extract)
  PRIMARY = Rook::SourceDescriptor.new(id: "synthetic-bulk", platform: :epic, channel: :primary_fhir)
  HEX_ID = /\A[0-9a-f]{64}\z/
  EXTRACT = "supp.csv"

  def setup
    @dir = Dir.mktmpdir("supplemental_registration")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && Dir.exist?(@dir)
  end

  # -- channel ---------------------------------------------------------------

  def test_registration_mapping_accepts_a_supplemental_source
    feed = Rook::Ingest::TabularFeed.new(path: write_extract([ row ]), mapping: mapping, source: SUPPLEMENTAL)
    assert_equal SUPPLEMENTAL, feed.source
  end

  def test_registration_mapping_rejects_a_report_extract_source
    path = write_extract([ row ])
    registration = mapping
    assert_raises(ArgumentError) do
      Rook::Ingest::TabularFeed.new(path: path, mapping: registration, source: REPORT)
    end
  end

  def test_registration_mapping_rejects_a_primary_source
    path = write_extract([ row ])
    registration = mapping
    assert_raises(ArgumentError) do
      Rook::Ingest::TabularFeed.new(path: path, mapping: registration, source: PRIMARY)
    end
  end

  def test_report_mapping_still_rejects_a_supplemental_source
    report_mapping = Rook::Ingest::ReportMapping.load(File.expand_path("../../etc/report_mappings/labs.yml", __dir__))
    assert_raises(ArgumentError) do
      Rook::Ingest::TabularFeed.new(path: write_extract([ row ]), mapping: report_mapping, source: SUPPLEMENTAL)
    end
  end

  # -- accepted rows ---------------------------------------------------------

  def test_one_row_yields_beneficiary_then_eligibility
    resources = load_rows([ row ])
    assert_equal 2, resources.size
    assert_equal(%w[beneficiary-class eligibility-status], resources.map { |r| r.dig("code", "coding", 0, "code") })
  end

  def test_beneficiary_observation_shape
    beneficiary = load_rows([ row(beneficiary: "01") ]).first
    assert_fact_shape(beneficiary, "beneficiary-class", BENEFICIARY_SYSTEM, "01")
  end

  def test_eligibility_observation_shape
    eligibility = load_rows([ row(eligibility: "D") ]).last
    assert_fact_shape(eligibility, "eligibility-status", ELIGIBILITY_SYSTEM, "D")
  end

  def test_facts_carry_no_subject_reference
    load_rows([ row ]).each do |resource|
      refute resource["subject"].key?("reference"), "a supplemental fact must not guess a Patient reference"
    end
  end

  def test_facts_record_source_extract_row_and_mapping
    resources = load_rows([ row(identifier: "P1"), row(identifier: "P2") ])
    assert_equal 4, resources.size
    resources.each { |resource| assert_equal SUPPLEMENTAL.uri, resource.dig("meta", "source") }
    lineages = resources.map { |resource| Rook::Ingest::TabularFeed.lineage(resource) }
    assert_equal [ 1, 1, 2, 2 ], lineages.map { |lineage| lineage[:row] }
    lineages.each do |lineage|
      assert_equal EXTRACT, lineage[:extract]
      assert_equal "ihs-registration", lineage[:mapping]
      assert_equal "1", lineage[:mapping_version]
    end
  end

  def test_rows_keep_file_order
    resources = load_rows([ row(identifier: "P2"), row(identifier: "P1") ])
    values = resources.map { |resource| resource.dig("subject", "identifier", "value") }
    assert_equal %w[P2 P2 P1 P1], values
  end

  def test_ids_are_hex_distinct_and_free_of_cell_text
    resources = load_rows([ row(identifier: "P1"), row(identifier: "P2") ])
    ids = resources.map { |resource| resource["id"] }
    ids.each { |id| assert_match HEX_ID, id }
    assert_equal ids.size, ids.uniq.size
    ids.each do |id|
      %w[P1 P2 01 synthetic-chart].each { |cell| refute_includes id, cell }
    end
  end

  def test_same_value_under_another_system_is_another_patient
    resources = load_rows([ row(identifier: "P1"), row(system: "urn:example:rook:synthetic-other", identifier: "P1") ])
    assert_equal 4, resources.size
    assert_equal 4, resources.map { |resource| resource["id"] }.uniq.size
  end

  def test_feed_loads_beside_a_primary_feed
    patient = { "resourceType" => "Patient", "id" => "P1",
                "identifier" => [ { "system" => CHART_SYSTEM, "value" => "P1" } ] }
    primary = Rook::Ingest::ResourceFeed.new(resources: [ patient ], source: PRIMARY)
    supplemental = Rook::Ingest::TabularFeed.new(path: write_extract([ row ]), mapping: mapping, source: SUPPLEMENTAL)
    loaded = Rook::Ingest.load(primary, supplemental)
    assert_equal(%w[Patient Observation Observation], loaded.map { |resource| resource["resourceType"] })
  end

  # -- whole-file rejections ------------------------------------------------

  HEADER.each do |missing|
    define_method(:"test_missing_#{missing}_column_rejects_the_whole_file") do
      header = HEADER - [ missing ]
      rows = [ row.values_at(*header.map { |name| HEADER.index(name) }) ]
      error, yielded = reject_with(write_extract(rows, header: header))
      assert_equal missing, error.column
      assert_equal EXTRACT, error.extract
      assert_equal 0, yielded
    end
  end

  def test_extra_column_rejects_the_whole_file
    error, yielded = reject_with(write_extract([ row + [ "x" ] ], header: HEADER + [ "clinic" ]))
    assert_equal "clinic", error.column
    assert_equal 0, yielded
  end

  def test_blank_cell_rejects_the_whole_file
    error, yielded = reject_with(write_extract([ row, row(identifier: "P2", beneficiary: "") ]))
    assert_equal "beneficiary_class", error.column
    assert_equal 2, error.row
    assert_equal 0, yielded
  end

  [
    "example:no-scheme",
    "http://",
    "https://",
    "urn:",
    "ftp://example.org/chart",
    "urn:example:café",
    "urn:example:has space",
    "urn:#{'a' * 253}"
  ].each_with_index do |bad, index|
    define_method(:"test_identifier_system_rejects_bad_value_#{index}") do
      assert_cell_rejected("patient_identifier_system", row(system: bad), bad)
    end
  end

  def test_identifier_system_accepts_256_characters
    system = "urn:#{'a' * 252}"
    assert_equal 256, system.length
    assert_equal 2, load_rows([ row(system: system) ]).size
  end

  def test_identifier_system_accepts_https_and_http
    rows = [ row(system: "https://example.org/chart", identifier: "P1"),
             row(system: "http://example.org/chart", identifier: "P2") ]
    assert_equal 4, load_rows(rows).size
  end

  [ "P 1", "Pé1", "P" * 65 ].each_with_index do |bad, index|
    define_method(:"test_identifier_rejects_bad_value_#{index}") do
      assert_cell_rejected("patient_identifier", row(identifier: bad), bad)
    end
  end

  def test_identifier_accepts_visible_ascii_up_to_64
    rows = [ row(identifier: "P" * 64), row(identifier: "P1/a:b#c") ]
    assert_equal 4, load_rows(rows).size
  end

  %w[1 001 AB 1A A1 -1].each do |bad|
    define_method(:"test_beneficiary_class_rejects_#{bad.tr('-', '_')}") do
      assert_cell_rejected("beneficiary_class", row(beneficiary: bad), bad)
    end
  end

  def test_beneficiary_class_rejects_non_ascii_digits
    bad = "٠١"
    assert_cell_rejected("beneficiary_class", row(beneficiary: bad), bad)
  end

  def test_eligibility_rejects_an_undeclared_code
    error, yielded = reject_with(write_extract([ row(eligibility: "X") ]))
    assert_equal "eligibility_status", error.column
    assert_equal 1, error.row
    assert_includes error.message, "is not a declared code"
    assert_equal 0, yielded
  end

  # -- repeated patients ----------------------------------------------------

  def test_two_rows_that_disagree_for_one_patient_reject_the_file
    rows = [ row(identifier: "P1", eligibility: "C"), row(identifier: "P1", eligibility: "I") ]
    error, yielded = reject_with(write_extract(rows))
    assert_equal 2, error.row
    assert_equal "patient_identifier", error.column
    assert_includes error.message, "P1"
    assert_includes error.message, "disagree"
    assert_includes error.message, EXTRACT
    assert_equal 0, yielded
  end

  def test_two_equal_rows_for_one_patient_reject_the_file
    error, yielded = reject_with(write_extract([ row(identifier: "P1"), row(identifier: "P1") ]))
    assert_equal 2, error.row
    assert_equal "patient_identifier", error.column
    assert_includes error.message, "P1"
    refute_includes error.message, "disagree"
    assert_equal 0, yielded
  end

  def test_repeat_names_both_row_numbers_and_the_later_row
    rows = [ row(identifier: "P1"), row(identifier: "P2"), row(identifier: "P1", beneficiary: "02") ]
    error, yielded = reject_with(write_extract(rows))
    assert_equal 3, error.row
    assert_match(/\b1\b/, error.message)
    assert_match(/\b3\b/, error.message)
    assert_equal 0, yielded
  end

  private

  def mapping
    Rook::Ingest::ReportMapping.new(
      "name" => "ihs-registration",
      "version" => "1",
      "columns" => [
        { "name" => "patient_identifier_system", "type" => "text" },
        { "name" => "patient_identifier", "type" => "text" },
        { "name" => "beneficiary_class", "type" => "text" },
        { "name" => "eligibility_status", "type" => "text",
          "codes" => %w[C D I P].to_h { |code| [ code, ELIGIBILITY_SYSTEM ] } }
      ],
      "resources" => [
        {
          "kind" => "registration",
          "identifier_system" => "patient_identifier_system",
          "identifier" => "patient_identifier",
          "beneficiary_class" => "beneficiary_class",
          "eligibility" => "eligibility_status"
        }
      ]
    )
  end

  def row(system: CHART_SYSTEM, identifier: "P1", beneficiary: "01", eligibility: "C")
    [ system, identifier, beneficiary, eligibility ]
  end

  def write_extract(rows, header: HEADER)
    path = File.join(@dir, EXTRACT)
    File.write(path, CSV.generate { |csv| ([ header ] + rows).each { |cells| csv << cells } })
    path
  end

  def load_rows(rows)
    feed = Rook::Ingest::TabularFeed.new(path: write_extract(rows), mapping: mapping, source: SUPPLEMENTAL)
    feed.each_resource.to_a
  end

  def reject_with(path)
    yielded = 0
    feed = Rook::Ingest::TabularFeed.new(path: path, mapping: mapping, source: SUPPLEMENTAL)
    error = assert_raises(Rook::Ingest::ExtractRejectedError) { feed.each_resource { |_| yielded += 1 } }
    [ error, yielded ]
  end

  def assert_cell_rejected(column, bad_row, bad_text)
    error, yielded = reject_with(write_extract([ row(identifier: "P0"), bad_row ]))
    assert_equal column, error.column
    assert_equal 2, error.row
    assert_equal EXTRACT, error.extract
    assert_includes error.message, "row 2"
    assert_includes error.message, column
    # Very short cells (such as "1") could appear in any message by chance.
    refute_includes error.message, bad_text if bad_text.length >= 3
    assert_equal 0, yielded
  end

  def assert_fact_shape(resource, fact_code, value_system, value_code)
    assert_equal "Observation", resource["resourceType"]
    assert_equal "final", resource["status"]
    assert_equal(
      [ { "coding" => [ { "system" => OBS_CATEGORY_SYSTEM, "code" => "social-history" } ] } ],
      resource["category"]
    )
    assert_equal [ { "system" => FACT_SYSTEM, "code" => fact_code } ], resource.dig("code", "coding")
    assert_equal [ { "system" => value_system, "code" => value_code } ], resource.dig("valueCodeableConcept", "coding")
    assert_equal({ "identifier" => { "system" => CHART_SYSTEM, "value" => "P1" } }, resource["subject"])
    assert_match HEX_ID, resource["id"]
  end
end
