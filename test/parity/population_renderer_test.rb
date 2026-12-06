# frozen_string_literal: true

require "test_helper"
require "json"
require "open3"
require "tmpdir"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/population_renderer"

class PopulationRendererTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::PopulationRenderer
  PLATFORMS = RENDERER::PLATFORMS
  PARITY_ID_SYSTEM = RENDERER::PARITY_ID_SYSTEM
  SUPPLEMENTAL_FACT_SYSTEM = RENDERER::SUPPLEMENTAL_FACT_SYSTEM
  LAKE_RAVEN_PREFIX = "https://terminology.lakeraven.com/"
  T = Rook::Crs::Terminology
  REPO_ROOT = File.expand_path("../..", __dir__)

  def setup
    @population = POP.load
    @renderer = RENDERER.new(@population)
  end

  def test_each_platform_renders_primary_fhir_with_stable_parity_ids_and_ingest_sources
    PLATFORMS.each do |platform|
      Dir.mktmpdir do |root|
        feeds = @renderer.render(platform, root: root)
        primary_dir = File.join(root, platform, "primary_fhir")
        assert_path_exists primary_dir
        assert Dir.glob(File.join(primary_dir, "*.ndjson")).any?, "expected ndjson under #{primary_dir}"

        parity_ids = parity_ids_from_primary(primary_dir)
        assert_equal @population.parity_ids.sort, parity_ids.sort
        assert_equal @population.parity_ids.size, parity_ids.uniq.size

        resources = Rook::Ingest.load(*feeds)
        refute_empty resources
        feeds.each do |feed|
          assert_equal platform.to_sym, feed.source.platform, "feed #{feed.source.id} platform"
        end
      end
    end
  end

  def test_unknown_platform_raises_argument_error
    Dir.mktmpdir do |root|
      assert_raises(ArgumentError) { @renderer.render("not-a-platform", root: root) }
    end
  end

  def test_rendering_twice_yields_the_same_resource_count
    Dir.mktmpdir do |root|
      first = Rook::Ingest.load(*@renderer.render("epic", root: root))
      second = Rook::Ingest.load(*@renderer.render("epic", root: root))
      assert_equal first.size, second.size
    end
  end

  def test_rpms_primary_carries_beneficiary_extension_and_no_supplemental_feed
    Dir.mktmpdir do |root|
      feeds = @renderer.render("rpms", root: root)
      assert_equal 1, feeds.size
      refute feeds.first.source.supplemental?
      assert feeds.first.source.primary?

      resources = Rook::Ingest.load(*feeds)
      patients = resources.select { |r| r["resourceType"] == "Patient" }
      assert patients.all? { |p| beneficiary_extension?(p) }
      crs = Rook::Crs::Population.new(resources)
      period = @population.period

      qualifying = @population.patients.find do |p|
        p.beneficiary == "01" && p.deceased.nil? &&
          @population.gpra_communities.include?(p.community) &&
          p.visits.any? { |v| period.cover?(Date.parse(v.fetch("date").to_s)) }
      end
      refute_nil qualifying, "population must include a user-population-shaped patient"
      patient_resource = resources.find { |r| r["resourceType"] == "Patient" && parity_id_on(r) == qualifying.parity_id }
      record = crs.record(patient_resource.fetch("id"))
      assert record.user_population?(period), "beneficiary 01 + GPRA community + in-period visit should qualify"

      non_qualifying = @population.patients.find { |p| p.beneficiary != "01" }
      refute_nil non_qualifying, "population must include a non-01 beneficiary patient"
      patient_resource = resources.find { |r| r["resourceType"] == "Patient" && parity_id_on(r) == non_qualifying.parity_id }
      refute_nil patient_resource
      refute crs.record(patient_resource.fetch("id")).user_population?(period)
    end
  end

  def test_commercial_platforms_split_lakeraven_facts_into_supplemental_feed
    commercial = PLATFORMS - %w[rpms]
    commercial.each do |platform|
      Dir.mktmpdir do |root|
        feeds = @renderer.render(platform, root: root)
        assert_equal 2, feeds.size
        primary_dir = File.join(root, platform, "primary_fhir")
        supplemental_dir = File.join(root, platform, "supplemental")
        assert_path_exists supplemental_dir

        primary_resources = load_ndjson_dir(primary_dir)
        refute primary_resources.any? { |r| patient_lakeraven_extension?(r) },
          "primary Patient resources must not carry lakeraven extensions"
        refute coding_with_system?(primary_resources, T::CLINIC_CODE_SYSTEM),
          "primary feed must not carry clinic-code codings"
        refute coding_with_system?(primary_resources, SUPPLEMENTAL_FACT_SYSTEM),
          "primary feed must not carry supplemental-fact codings"

        supplemental = Rook::Ingest.load(feeds.last)
        beneficiary_obs = supplemental.select do |r|
          r["resourceType"] == "Observation" && observation_code(r) == "beneficiary-class"
        end
        assert_equal @population.parity_ids.size, beneficiary_obs.size
        beneficiary_obs.each do |obs|
          assert_equal "urn:lakeraven:source:parity-#{platform}-supplemental", obs.dig("meta", "source")
          parity_id = parity_id_for_subject(obs, primary_resources)
          patient = @population.patients.find { |p| p.parity_id == parity_id }
          refute_nil patient
          expected_code = patient.beneficiary
          actual = obs.dig("valueCodeableConcept", "coding", 0, "code")
          assert_equal expected_code, actual
        end

        gpra_obs = supplemental.select { |r| observation_code(r) == "gpra-community" }
        assert_equal @population.parity_ids.size, gpra_obs.size
        gpra_obs.each do |obs|
          refute_nil obs["valueBoolean"]
          assert_includes [ true, false ], obs["valueBoolean"]
        end

        clinic_obs = supplemental.select { |r| observation_code(r) == "clinic-code" }
        expected_visit_keys = population_visit_keys
        assert_equal expected_visit_keys.size, clinic_obs.size,
          "expected one clinic-code Observation per population visit"

        encounters_by_id = primary_resources
          .select { |r| r["resourceType"] == "Encounter" }
          .to_h { |r| [ r.fetch("id"), r ] }
        patients_by_id = primary_resources
          .select { |r| r["resourceType"] == "Patient" }
          .to_h { |r| [ r.fetch("id"), r ] }

        actual_visit_keys = clinic_obs.map do |obs|
          enc_ref = obs.dig("encounter", "reference").to_s
          assert_match(%r{\AEncounter/}, enc_ref)
          enc = encounters_by_id[enc_ref.split("/").last]
          refute_nil enc, "clinic-code Observation must reference an Encounter in the primary feed"
          patient_ref = enc.dig("subject", "reference").to_s
          patient = patients_by_id[patient_ref.split("/").last]
          refute_nil patient, "Encounter subject must reference a primary Patient"
          parity_id = parity_id_on(patient)
          visit_date = enc.dig("period", "start").to_s
          pop_patient = @population.patients.find { |p| p.parity_id == parity_id }
          refute_nil pop_patient
          visit = pop_patient.visits.find { |v| v.fetch("date").to_s == visit_date }
          refute_nil visit,
            "no population visit for #{parity_id} on #{visit_date} (Encounter #{enc.fetch('id')})"
          actual_code = obs.dig("valueCodeableConcept", "coding", 0, "code")
          assert_equal visit.fetch("clinic").to_s, actual_code
          [ parity_id, visit_date ]
        end
        assert_equal expected_visit_keys.sort, actual_visit_keys.sort
      end
    end
  end

  def test_gitignore_ignores_rendered_output_but_not_population_yml
    rendered = "features/parity/population/epic/primary_fhir/Patient.ndjson"
    _out, ignore_rendered = Open3.capture2e("git", "-C", REPO_ROOT, "check-ignore", "-q", rendered)
    assert ignore_rendered.success?, "expected #{rendered} to be git-ignored once rendered"

    _out, ignore_yml = Open3.capture2e("git", "-C", REPO_ROOT, "check-ignore", "-q",
                                       "features/parity/population/population.yml")
    refute ignore_yml.success?, "population.yml must stay tracked (not ignored)"
  end

  private

  def parity_ids_from_primary(primary_dir)
    patients = load_ndjson_dir(primary_dir).select { |r| r["resourceType"] == "Patient" }
    patients.map { |p| parity_id_on(p) }
  end

  def parity_id_on(patient)
    ident = patient.fetch("identifier").find { |i| i["system"] == PARITY_ID_SYSTEM }
    refute_nil ident
    ident.fetch("value")
  end

  def load_ndjson_dir(dir)
    Dir[File.join(dir, "*.ndjson")].sort.flat_map do |path|
      File.readlines(path).filter_map do |line|
        line = line.strip
        next if line.empty?

        JSON.parse(line)
      end
    end
  end

  def beneficiary_extension?(patient)
    patient.fetch("extension", []).any? { |ext| ext["url"] == T::IHS_BENEFICIARY_EXT }
  end

  def patient_lakeraven_extension?(resource)
    return false unless resource["resourceType"] == "Patient"

    resource.fetch("extension", []).any? { |ext| ext["url"].to_s.start_with?(LAKE_RAVEN_PREFIX) }
  end

  def coding_with_system?(resources, system)
    resources.any? { |resource| resource_has_coding?(resource, system) }
  end

  def resource_has_coding?(value, system)
    case value
    when Hash
      if value["system"] == system
        true
      else
        value.values.any? { |v| resource_has_coding?(v, system) }
      end
    when Array
      value.any? { |v| resource_has_coding?(v, system) }
    else
      false
    end
  end

  def observation_code(obs)
    obs.dig("code", "coding")&.find { |c| c["system"] == SUPPLEMENTAL_FACT_SYSTEM }&.dig("code")
  end

  def parity_id_for_subject(obs, primary_resources)
    ref = obs.dig("subject", "reference").to_s
    patient_id = ref.split("/").last
    patient = primary_resources.find { |r| r["resourceType"] == "Patient" && r["id"] == patient_id }
    parity_id_on(patient)
  end

  def population_visit_keys
    @population.patients.flat_map do |patient|
      patient.visits.map { |visit| [ patient.parity_id, visit.fetch("date").to_s ] }
    end
  end
end
