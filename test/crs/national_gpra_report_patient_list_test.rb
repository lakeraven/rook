# frozen_string_literal: true

require "fileutils"
require "test_helper"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"

class NationalGpraReportPatientListTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  NO_A1C = "diabetic patients without a documented A1c"
  UNKNOWN_LIST = "patients with unicorns"

  def setup
    @population = POP.load
    @root = Dir.mktmpdir
    @feeds = RENDERER.new(@population).render("rpms", root: @root)
    @resources = Rook::Ingest.load(*@feeds)
    @period = @population.period
    @report = Rook::Crs::NationalGpraReport.new(resources: @resources, period: @period)
    @crs_population = Rook::Crs::Population.new(@resources)
  end

  def teardown
    FileUtils.rm_rf(@root) if @root
  end

  def test_patient_list_matches_on_patient_list_for_no_documented_a1c
    list = @report.patient_list(NO_A1C)
    assert_kind_of Array, list
    list.each do |record|
      assert_kind_of Rook::Crs::PatientRecord, record
      assert @report.on_patient_list?(record.id, NO_A1C),
        "patient_list included #{record.id} but on_patient_list? is false"
    end

    expected_ids = @crs_population.patients.filter_map do |patient|
      patient.id if @report.on_patient_list?(patient.id, NO_A1C)
    end.sort
    assert_equal expected_ids, list.map(&:id).sort
  end

  def test_unknown_patient_list_raises_argument_error
    flunk("missing NationalGpraReport#patient_list") unless @report.respond_to?(:patient_list)

    assert_raises(ArgumentError) { @report.patient_list(UNKNOWN_LIST) }
  end

  def test_patient_record_name_uses_fhir_text_when_present
    record = patient_record_for(
      "rpms-rp099",
      "name" => [ { "text" => "ZZTEST,INLINE DISPLAY" } ]
    )
    assert_equal "ZZTEST,INLINE DISPLAY", record.name
  end

  def test_patient_record_name_builds_rpms_style_from_family_and_given
    record = patient_record_for(
      "rpms-rp098",
      "name" => [ { "family" => "ZZTEST", "given" => [ "<script>", "O'Neil & \"Q\"" ] } ]
    )
    assert_equal "ZZTEST,<script> O'Neil & \"Q\"", record.name
  end

  def test_patient_record_name_is_nil_without_usable_name
    record = patient_record_for("rpms-rp097", "gender" => "male")
    assert_nil record.name
  end

  private

  def patient_record_for(id, **attrs)
    patient = { "resourceType" => "Patient", "id" => id, "birthDate" => "1970-01-15" }.merge(attrs)
    Rook::Crs::Population.new([ patient ]).record(id)
  end
end
