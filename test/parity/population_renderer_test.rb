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

  def test_each_platform_rendering_matches_population_facts
    PLATFORMS.each do |platform|
      Dir.mktmpdir do |root|
        feeds = @renderer.render(platform, root: root)
        resources = Rook::Ingest.load(*feeds)
        primary_dir = File.join(root, platform, "primary_fhir")
        primary = load_ndjson_dir(primary_dir)

        patients_by_id = primary.select { |r| r["resourceType"] == "Patient" }.to_h { |r| [ r.fetch("id"), r ] }
        encounters = primary.select { |r| r["resourceType"] == "Encounter" }
        conditions = primary.select { |r| r["resourceType"] == "Condition" }
        observations = primary.select { |r| r["resourceType"] == "Observation" }

        supplemental = platform == "rpms" ? [] : load_ndjson_dir(File.join(root, platform, "supplemental"))

        @population.patients.each do |pop_patient|
          patient = patients_by_id.values.find { |p| parity_id_on(p) == pop_patient.parity_id }
          refute_nil patient, "#{platform}: missing Patient for #{pop_patient.parity_id}"
          assert_patient_demographics(patient, pop_patient)

          pid = patient.fetch("id")
          patient_encounters = encounters.select { |e| e.dig("subject", "reference") == "Patient/#{pid}" }
          assert_encounters_match(platform, patient_encounters, pop_patient)

          patient_conditions = conditions.select { |c| c.dig("subject", "reference") == "Patient/#{pid}" }
          assert_povs_match(patient_encounters, patient_conditions, pop_patient)
          assert_problems_match(patient_conditions, pop_patient)

          patient_observations = observations.select { |o| o.dig("subject", "reference") == "Patient/#{pid}" }
          assert_labs_match(patient_observations, pop_patient)
          assert_vitals_match(patient_encounters, patient_observations, pop_patient)

          if platform == "rpms"
            assert_rpms_extensions(patient, patient_encounters, pop_patient)
          else
            assert_commercial_supplemental(platform, supplemental, primary, pop_patient)
          end
        end

        refute resources.any? { |r| r["resourceType"] == "Procedure" }, "#{platform}: unexpected Procedure"
      end
    end
  end

  def test_rerender_removes_stray_ndjson_and_procedure_resources
    stray_procedure = {
      "resourceType" => "Procedure",
      "id" => "parity-stray-procedure",
      "status" => "completed",
      "subject" => { "reference" => "Patient/epic-rp001" },
      "code" => { "coding" => [ { "system" => "http://snomed.info/sct", "code" => "103693007" } ] }
    }
    line = "#{JSON.generate(stray_procedure)}\n"

    Dir.mktmpdir do |root|
      @renderer.render("epic", root: root)
      primary = File.join(root, "epic", "primary_fhir", "Procedure.ndjson")
      supplemental = File.join(root, "epic", "supplemental", "Procedure.ndjson")
      File.write(primary, line)
      File.write(supplemental, line)

      feeds = @renderer.render("epic", root: root)
      refute_path_exists primary, "stale primary Procedure.ndjson should be removed"
      refute_path_exists supplemental, "stale supplemental Procedure.ndjson should be removed"

      resources = Rook::Ingest.load(*feeds)
      refute resources.any? { |r| r["resourceType"] == "Procedure" }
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

  ACT_CLASS = { "A" => "AMB", "H" => "IMP" }.freeze
  GENDER = { "F" => "female", "M" => "male" }.freeze

  def assert_patient_demographics(patient, pop_patient)
    assert_equal GENDER.fetch(pop_patient.sex), patient["gender"]
    assert_equal pop_patient.dob.iso8601, patient["birthDate"]
    if pop_patient.deceased
      assert_equal pop_patient.deceased.iso8601, patient["deceasedDateTime"]
    else
      refute patient.key?("deceasedDateTime"), "expected no deceasedDateTime for #{pop_patient.parity_id}"
    end
    nam = patient.fetch("name", []).fetch(0)
    assert_equal "ZZROOKPARITY", nam.fetch("family")
    assert_equal pop_patient.name.split(",", 2).last.to_s, nam.fetch("given").fetch(0)
  end

  def assert_encounters_match(_platform, encounters, pop_patient)
    expected = pop_patient.visits.map { |v| [ v.fetch("date").to_s, ACT_CLASS.fetch(v.fetch("service_category")) ] }
    actual = encounters.map { |e| [ e.dig("period", "start").to_s, e.dig("class", "code") ] }
    assert_equal expected.sort, actual.sort,
                 "encounters for #{pop_patient.parity_id}: expected #{expected.inspect}, got #{actual.inspect}"
    assert_equal pop_patient.visits.size, encounters.size
  end

  def assert_povs_match(encounters, conditions, pop_patient)
    enc_by_id = encounters.to_h { |e| [ e.fetch("id"), e ] }
    pov_conds = conditions.select { |c| condition_category(c) == "encounter-diagnosis" }
    expected = Array(pop_patient.povs).map do |pov|
      visit = pop_patient.visits.find { |v| v.fetch("key") == pov.fetch("visit") }
      visit_date = visit.fetch("date").to_s
      [ pov.fetch("code").to_s, visit_date ]
    end
    actual = pov_conds.map do |c|
      enc_ref = c.dig("encounter", "reference").to_s.split("/").last
      enc = enc_by_id[enc_ref]
      code = c.dig("code", "coding").find { |coding| coding["system"] == T::ICD10 }&.dig("code")
      visit_date = enc&.dig("period", "start").to_s
      assert_equal visit_date, c["recordedDate"].to_s, "POV recordedDate should match visit date"
      [ code, visit_date ]
    end
    assert_equal expected.sort, actual.sort, "POVs for #{pop_patient.parity_id}"
  end

  def assert_problems_match(conditions, pop_patient)
    pl_conds = conditions.select { |c| condition_category(c) == "problem-list-item" }
    expected = Array(pop_patient.problems).map do |problem|
      onset = problem["onset"] ? problem["onset"].to_s : nil
      [ problem.fetch("code").to_s, problem.fetch("status").to_s, problem.fetch("entered").to_s, onset ]
    end
    actual = pl_conds.map do |c|
      code = c.dig("code", "coding").find { |coding| coding["system"] == T::ICD10 }&.dig("code")
      status = c.dig("clinicalStatus", "coding", 0, "code")
      recorded = c["recordedDate"].to_s
      onset = c["onsetDateTime"]&.to_s
      [ code, status, recorded, onset ]
    end
    assert_equal expected.sort, actual.sort, "problem list for #{pop_patient.parity_id}"
  end

  def assert_labs_match(observations, pop_patient)
    lab_obs = observations.select { |o| observation_category(o) == "laboratory" }
    expected = Array(pop_patient.labs).map do |lab|
      if lab["value"].nil?
        [ lab.fetch("loinc").to_s, nil, nil, nil ]
      else
        [ lab.fetch("loinc").to_s, lab["value"], lab["unit"], lab.fetch("resulted").to_s ]
      end
    end
    actual = lab_obs.map do |o|
      loinc = o.dig("code", "coding").find { |c| c["system"] == T::LOINC }&.dig("code")
      if o["valueQuantity"]
        unit = o.dig("valueQuantity", "unit")
        issued = o["issued"]&.to_s
        [ loinc, o.dig("valueQuantity", "value"), unit, issued ]
      else
        refute_nil o["dataAbsentReason"], "valueless lab should carry dataAbsentReason"
        [ loinc, nil, nil, nil ]
      end
    end
    assert_equal expected.sort, actual.sort, "labs for #{pop_patient.parity_id}"
  end

  def assert_vitals_match(encounters, observations, pop_patient)
    enc_by_id = encounters.to_h { |e| [ e.fetch("id"), e ] }
    bp_obs = observations.select { |o| vital_loinc(o) == "85354-9" }
    expected_bp = Array(pop_patient.vitals).select { |v| v.fetch("type") == "BP" }.map do |vital|
      visit = pop_patient.visits.find { |vis| vis.fetch("key") == vital.fetch("visit") }
      [ visit.fetch("date").to_s, vital.fetch("systolic"), vital.fetch("diastolic") ]
    end
    actual_bp = bp_obs.map do |o|
      enc_ref = o.dig("encounter", "reference").to_s.split("/").last
      date = enc_by_id[enc_ref]&.dig("period", "start").to_s
      sys = component_quantity(o, "8480-6")
      dia = component_quantity(o, "8462-4")
      [ date, sys, dia ]
    end
    assert_equal expected_bp.sort, actual_bp.sort, "BP vitals for #{pop_patient.parity_id}"

    phq_obs = observations.select { |o| vital_loinc(o) == T::PHQ9_LOINC }
    expected_phq = Array(pop_patient.vitals).select { |v| v.fetch("type") == "PHQ9" }.map do |vital|
      visit = pop_patient.visits.find { |vis| vis.fetch("key") == vital.fetch("visit") }
      [ visit.fetch("date").to_s, vital.fetch("score") ]
    end
    actual_phq = phq_obs.map do |o|
      enc_ref = o.dig("encounter", "reference").to_s.split("/").last
      date = enc_by_id[enc_ref]&.dig("period", "start").to_s
      score = o.dig("valueQuantity", "value")
      [ date, score ]
    end
    assert_equal expected_phq.sort, actual_phq.sort, "PHQ9 for #{pop_patient.parity_id}"
  end

  def assert_rpms_extensions(patient, encounters, pop_patient)
    expected_gpra = @population.gpra_communities.include?(pop_patient.community)
    gpra_ext = patient.fetch("extension", []).find { |e| e["url"] == T::GPRA_COMMUNITY_EXT }
    refute_nil gpra_ext
    assert_equal expected_gpra, gpra_ext["valueBoolean"]

    encounters.each do |enc|
      visit_date = enc.dig("period", "start").to_s
      visit = pop_patient.visits.find { |v| v.fetch("date").to_s == visit_date }
      refute_nil visit
      clinic = enc.dig("type", 0, "coding", 0, "code")
      assert_equal visit.fetch("clinic").to_s, clinic.to_s
    end
  end

  def assert_commercial_supplemental(platform, supplemental, primary, pop_patient)
    patients_by_id = primary.select { |r| r["resourceType"] == "Patient" }.to_h { |r| [ r.fetch("id"), r ] }
    patient = patients_by_id.values.find { |p| parity_id_on(p) == pop_patient.parity_id }
    pid = patient.fetch("id")
    subject_ref = "Patient/#{pid}"

    beneficiary = supplemental.find do |o|
      o["resourceType"] == "Observation" && observation_code(o) == "beneficiary-class" &&
        o.dig("subject", "reference") == subject_ref
    end
    refute_nil beneficiary
    assert_equal pop_patient.beneficiary, beneficiary.dig("valueCodeableConcept", "coding", 0, "code")

    gpra = supplemental.find do |o|
      o["resourceType"] == "Observation" && observation_code(o) == "gpra-community" &&
        o.dig("subject", "reference") == subject_ref
    end
    refute_nil gpra
    expected_gpra = @population.gpra_communities.include?(pop_patient.community)
    assert_equal expected_gpra, gpra["valueBoolean"], "#{platform} gpra-community for #{pop_patient.parity_id}"
  end

  def condition_category(condition)
    condition.dig("category", 0, "coding", 0, "code")
  end

  def observation_category(observation)
    observation.dig("category", 0, "coding", 0, "code")
  end

  def vital_loinc(observation)
    observation.dig("code", "coding")&.find { |c| c["system"] == T::LOINC }&.dig("code")
  end

  def component_quantity(observation, loinc)
    Array(observation["component"]).each do |comp|
      code = comp.dig("code", "coding")&.find { |c| c["system"] == T::LOINC }&.dig("code")
      next unless code == loinc

      return comp.dig("valueQuantity", "value")
    end
    nil
  end
end
