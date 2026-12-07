# frozen_string_literal: true

require "test_helper"
require "date"
require "yaml"
require "minitest/mock"
require_relative "../../features/parity/support/fileman_seeder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/community_taxonomy_setup"
require_relative "../../features/parity/support/seed_renderer"

class SeedRendererTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  SEEDER = ParityHarness::FilemanSeeder
  RENDERER = ParityHarness::SeedRenderer
  TWIN_GPRA_COMMUNITIES = ParityHarness::CommunityTaxonomySetup::COMMUNITIES
  SEEDABLE_PATH = File.expand_path("fixtures/seedable_population.yml", __dir__).freeze
  SHIPPED_PATH = POP::DEFAULT_PATH
  CHARLIE_COMMUNITY = "ZZROOKPARITY CHARLIE"
  # Matches SeedRenderer::SEEDING iteration order for facts with a refusal reason.
  UNSEEDABLE_FACT_ORDER = %w[povs problems labs gpra_taxonomy].freeze
  FIELD_DISPOSITIONS = %i[rendered refused label].freeze
  EXPECTED_PATIENT_ARGS = {
    "name" => :id,
    "sex" => :sex,
    "dob" => :dob,
    "beneficiary" => :beneficiary,
    "community" => :community
  }.freeze
  EXPECTED_VISIT_ARGS = {
    "date" => :date,
    "service_category" => :service_category,
    "clinic" => :clinic
  }.freeze

  def setup
    @seedable = POP.load(SEEDABLE_PATH)
  end

  def test_renders_frozen_call_records_in_replay_order
    calls = render(@seedable)
    refs = calls.map { |call| call.fetch(:ref) }
    assert_equal refs.uniq, refs
    calls.each.with_index do |call, index|
      assert_equal %i[args method parity_id ref], call.keys.sort
      assert call.frozen?, "call #{index} must be frozen"
      assert call.fetch(:args).frozen?, "call #{index} args must be frozen"
    end
    assert_ref_args_point_to_earlier_refs(calls)
    assert_patients_before_their_visits(calls)
  end

  def test_seed_patient_id_round_trips_population_name
    calls = render(@seedable)
    @seedable.patients.each do |patient|
      call = calls.find { |row| row.fetch(:method) == :seed_patient && row.fetch(:parity_id) == patient.parity_id }
      refute_nil call, "missing seed_patient for #{patient.parity_id}"
      id = call.fetch(:args).fetch(:id)
      assert_equal patient.name, "#{SEEDER::PATIENT_PREFIX}#{id}"
      assert_match SEEDER::ID_FORMAT, id
      assert_equal patient.parity_id, call.fetch(:ref)
    end
  end

  def test_seed_patient_and_visit_args_match_population_values
    calls = render(@seedable)
    @seedable.patients.each do |patient|
      patient_call = calls.find { |row| row.fetch(:ref) == patient.parity_id }
      args = patient_call.fetch(:args)
      assert_equal patient.sex, args.fetch(:sex)
      assert_equal patient.dob, args.fetch(:dob)
      assert_equal patient.beneficiary, args.fetch(:beneficiary)
      assert_equal patient.community, args.fetch(:community)

      patient.visits.each do |visit|
        ref = "#{patient.parity_id}/#{visit.fetch("key")}"
        visit_call = calls.find { |row| row.fetch(:ref) == ref }
        refute_nil visit_call, "missing seed_visit #{ref}"
        vargs = visit_call.fetch(:args)
        assert_equal visit.fetch("date"), vargs.fetch(:date)
        assert_equal visit.fetch("service_category"), vargs.fetch(:service_category)
        assert_equal visit.fetch("clinic"), vargs.fetch(:clinic)
        assert_equal({ ref: patient.parity_id }, vargs.fetch(:dfn))
      end
    end
    refute_invented_snomed(calls)
  end

  def test_patient_and_visit_args_tables_are_pinned
    assert_equal EXPECTED_PATIENT_ARGS, RENDERER::PATIENT_ARGS
    assert_equal EXPECTED_VISIT_ARGS, RENDERER::VISIT_ARGS
  end

  def test_each_seed_call_args_keys_match_args_tables
    calls = render(@seedable)
    patient_keys = RENDERER::PATIENT_ARGS.values.sort
    visit_keys = (RENDERER::VISIT_ARGS.values + [ :dfn ]).sort
    measurement_keys = %i[dfn visit_ien type value].sort
    calls.each do |call|
      arg_keys = call.fetch(:args).keys.sort
      case call.fetch(:method)
      when :seed_patient
        assert_equal patient_keys, arg_keys
      when :seed_visit
        assert_equal visit_keys, arg_keys
      when :seed_measurement
        assert_equal measurement_keys, arg_keys
      when :seed_death
        assert_equal %i[date dfn].sort, arg_keys
      end
    end
  end

  def test_every_call_args_use_only_keyword_parameters_with_required_keys_present
    calls = render(@seedable)
    calls.each do |call|
      method = call.fetch(:method)
      allowed = keyword_names(SEEDER.instance_method(method).parameters)
      required = required_keyword_names(SEEDER.instance_method(method).parameters)
      arg_keys = call.fetch(:args).keys
      extra = arg_keys - allowed
      assert_empty extra, "call #{call.fetch(:ref)} passes unknown keywords #{extra.inspect} to ##{method}"
      missing = required - arg_keys
      assert_empty missing, "call #{call.fetch(:ref)} omits required keywords #{missing.inspect} for ##{method}"
    end
  end

  def test_every_call_names_a_public_seed_method_only
    calls = render(@seedable)
    allowed = seed_public_methods
    calls.each do |call|
      method = call.fetch(:method)
      assert_includes allowed, method,
        "call #{call.fetch(:ref)} method #{method.inspect} is not a public seed_* method on FilemanSeeder"
    end
    refute_includes allowed, :show
    refute_includes allowed, :fm_date
    refute_includes allowed, :fm_datetime
  end

  def test_one_seed_patient_per_parity_id_and_visit_count_per_patient
    calls = render(@seedable)
    patients = calls.select { |call| call.fetch(:method) == :seed_patient }
    assert_equal @seedable.parity_ids.sort, patients.map { |call| call.fetch(:parity_id) }.sort
    assert_equal @seedable.parity_ids.size, patients.map { |call| call.fetch(:parity_id) }.uniq.size

    @seedable.patients.each do |patient|
      visits = calls.select do |call|
        call.fetch(:method) == :seed_visit && call.fetch(:parity_id) == patient.parity_id
      end
      assert_equal patient.visits.size, visits.size,
        "visit count for #{patient.parity_id}"
    end
  end

  def test_unseedable_labs_names_parity_id_and_fact
    population = with_patient_fact("RP801", "labs", sample_lab)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP801", "labs" ]
    assert_match(/RP801/, error.message)
    assert_match(/labs/, error.message)
  end

  def test_seedable_vitals_render_as_seed_measurement_calls
    population = with_patient_fact("RP802", "vitals", sample_bp_vital)
    calls = render(population)
    vital_call = calls.find { |row| row.fetch(:method) == :seed_measurement }
    refute_nil vital_call, "expected a seed_measurement call for population vitals"
    assert_equal "RP802/vitals/1", vital_call.fetch(:ref)
    assert_equal({ ref: "RP802" }, vital_call.fetch(:args).fetch(:dfn))
    assert_equal({ ref: "RP802/v1" }, vital_call.fetch(:args).fetch(:visit_ien))
    assert_equal "BP", vital_call.fetch(:args).fetch(:type)
    assert_equal "128/78", vital_call.fetch(:args).fetch(:value)
  end

  def test_vitals_seeding_entry_pins_seed_measurement
    row = RENDERER::SEEDING.fetch("vitals")
    assert_equal :seed_measurement, row.fetch(:method)
    assert_nil row.fetch(:reason)
  end

  def test_deceased_date_renders_as_seed_death_call
    deceased = Date.new(2025, 6, 30)
    population = deceased_only_population("RP803", deceased)
    calls = render(population)
    death_call = calls.find { |row| row.fetch(:method) == :seed_death }
    refute_nil death_call, "expected a seed_death call for population deceased date"
    assert_equal "RP803/deceased", death_call.fetch(:ref)
    assert_equal({ ref: "RP803" }, death_call.fetch(:args).fetch(:dfn))
    assert_equal deceased, death_call.fetch(:args).fetch(:date)
  end

  def test_deceased_seeding_entry_pins_seed_death
    row = RENDERER::SEEDING.fetch("deceased")
    assert_equal :seed_death, row.fetch(:method)
    assert_nil row.fetch(:reason)
  end

  def test_patient_without_deceased_renders_no_seed_death_call
    population = deceased_only_population("RP803", nil)
    calls = render(population)
    assert_empty calls.select { |row| row.fetch(:method) == :seed_death }
  end

  def test_unseedable_povs_names_parity_id_and_fact
    population = with_patient_fact("RP801", "povs", { "code" => "E11.9", "visit" => "v1" })
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP801", "povs" ]
  end

  def test_unseedable_problems_names_parity_id_and_fact
    problem = { "code" => "E11.9", "status" => "active", "entered" => Date.new(2018, 6, 15) }
    population = with_patient_fact("RP804", "problems", problem)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP804", "problems" ]
  end

  def test_collects_every_unseedable_fact_not_only_the_first
    data = seedable_document
    lab_patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
    lab_patient["labs"] = [ sample_lab ]
    population = POP.new(data)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP801", "labs" ]
    refute error.facts.any? { |(_id, fact)| fact == "deceased" }
    assert_operator error.facts.size, :>=, 1
  end

  def test_omitted_fact_keys_render_without_unseedable_error
    data = seedable_document
    data.fetch("patients").each do |patient|
      %w[povs problems labs vitals deceased].each { |key| patient.delete(key) }
    end
    population = POP.new(data)
    calls = render(population)
    patient_calls = calls.select { |call| call.fetch(:method) == :seed_patient }
    assert_equal population.parity_ids.sort, patient_calls.map { |call| call.fetch(:parity_id) }.sort
  end

  def test_explicit_empty_fact_lists_render_without_unseedable_error
    population = POP.new(seedable_document)
    calls = render(population)
    patient_calls = calls.select { |call| call.fetch(:method) == :seed_patient }
    assert_equal population.parity_ids.sort, patient_calls.map { |call| call.fetch(:parity_id) }.sort
  end

  def test_shipped_population_raises_unseedable_fact_with_expected_pairs
    population = POP.load(SHIPPED_PATH)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    expected = unseedable_pairs_from_shipped_yaml(SHIPPED_PATH)
    assert_equal expected, error.facts
    refute error.facts.any? { |(_id, fact)| fact == "vitals" }, "vitals seed through seed_measurement and must not appear in facts"
  end

  def test_gpra_taxonomy_false_raises_unseedable_fact_per_bravo_patient
    data = Marshal.load(Marshal.dump(seedable_document))
    bravo = data.fetch("communities").find { |row| row["name"] == "ZZROOKPARITY BRAVO" }
    bravo["gpra_taxonomy"] = false
    population = POP.new(data)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    bravo_ids = population.patients.select { |p| p.community == "ZZROOKPARITY BRAVO" }.map(&:parity_id)
    alpha_ids = population.patients.select { |p| p.community == "ZZROOKPARITY ALPHA" }.map(&:parity_id)
    bravo_ids.each do |parity_id|
      assert_includes error.facts, [ parity_id, "gpra_taxonomy" ]
      assert_match(/#{parity_id}/, error.message)
      assert_match(/gpra_taxonomy/, error.message)
      assert_match(/ZZROOKPARITY BRAVO/, error.message)
    end
    alpha_ids.each do |parity_id|
      refute error.facts.include?([ parity_id, "gpra_taxonomy" ])
    end
  end

  def test_gpra_taxonomy_true_on_community_outside_twin_raises_unseedable_fact
    data = population_document_with_charlie(gpra_taxonomy: true, moved_parity_id: "RP802")
    population = POP.new(data)
    refute_includes TWIN_GPRA_COMMUNITIES, CHARLIE_COMMUNITY
    assert population.gpra_communities.include?(CHARLIE_COMMUNITY)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP802", "gpra_taxonomy" ]
    assert_match(/RP802/, error.message)
    assert_match(/gpra_taxonomy/, error.message)
    assert_match(/ZZROOKPARITY CHARLIE/, error.message)
    population.patients.select { |p| p.parity_id != "RP802" }.each do |patient|
      refute error.facts.include?([ patient.parity_id, "gpra_taxonomy" ])
    end
  end

  def test_gpra_taxonomy_false_on_community_outside_twin_renders_community
    data = population_document_with_charlie(gpra_taxonomy: false, moved_parity_id: "RP802")
    population = POP.new(data)
    refute population.gpra_communities.include?(CHARLIE_COMMUNITY)
    refute TWIN_GPRA_COMMUNITIES.include?(CHARLIE_COMMUNITY)
    calls = render(population)
    patient_call = calls.find { |row| row.fetch(:parity_id) == "RP802" && row.fetch(:method) == :seed_patient }
    refute_nil patient_call
    assert_equal CHARLIE_COMMUNITY, patient_call.fetch(:args).fetch(:community)
  end

  def test_render_raises_argument_error_when_seed_patient_id_breaks_id_format
    base = @seedable.patients.find { |p| p.parity_id == "RP801" }
    bad = POP::Patient.new(
      parity_id: base.parity_id, name: "ZZROOKPARITY,AB--C", sex: base.sex,
      dob: base.dob, beneficiary: base.beneficiary, community: base.community,
      cohorts: base.cohorts, visits: base.visits, povs: nil, problems: nil,
      labs: nil, vitals: nil, deceased: nil
    )
    population = population_stub([ bad ], @seedable.gpra_communities)
    error = assert_raises(ArgumentError) { render(population) }
    assert_match(/RP801/, error.message)
  end

  def test_check_fields_passes_for_real_patient_members_and_visit_keys
    assert_nil RENDERER.check_fields(
      patient_members: POP::Patient.members.map(&:to_s),
      visit_keys: POP::VISIT_KEYS
    )
  end

  def test_check_fields_raises_for_undeclared_patient_member
    members = POP::Patient.members.map(&:to_s) + [ "zz_extra_member" ]
    error = assert_raises(ArgumentError) { check_fields_with(patient_members: members) }
    assert_match(/zz_extra_member/, error.message)
  end

  def test_check_fields_raises_for_undeclared_visit_key
    keys = POP::VISIT_KEYS + [ "zz_extra_key" ]
    error = assert_raises(ArgumentError) { check_fields_with(visit_keys: keys) }
    assert_match(/zz_extra_key/, error.message)
  end

  def test_check_fields_raises_for_unknown_disposition
    fields = RENDERER::PATIENT_FIELDS.merge("name" => :dropped)
    error = assert_raises(ArgumentError) { check_fields_with(patient_fields: fields) }
    assert_match(/name/, error.message)
  end

  def test_check_fields_raises_for_refused_patient_field_without_seeding_reason
    fields = RENDERER::PATIENT_FIELDS.merge("zz_refused" => :refused)
    error = assert_raises(ArgumentError) { check_fields_with(patient_fields: fields) }
    assert_match(/zz_refused/, error.message)
  end

  def test_check_fields_raises_for_rendered_patient_field_without_args_entry
    fields = RENDERER::PATIENT_FIELDS.merge("zz_rendered" => :rendered)
    error = assert_raises(ArgumentError) { check_fields_with(patient_fields: fields) }
    assert_match(/zz_rendered/, error.message)
  end

  def test_check_fields_raises_for_args_entry_on_non_rendered_patient_field
    args = RENDERER::PATIENT_ARGS.merge("parity_id" => :parity_id)
    error = assert_raises(ArgumentError) { check_fields_with(patient_args: args) }
    assert_match(/parity_id/, error.message)
  end

  def test_render_invokes_check_fields_before_building_calls
    RENDERER.stub(:check_fields, ->(**) { raise ArgumentError, "check_fields invoked" }) do
      error = assert_raises(ArgumentError) { render(@seedable) }
      assert_match(/check_fields invoked/, error.message)
    end
  end

  def test_duplicate_visit_refs_raise_argument_error
    data = Marshal.load(Marshal.dump(seedable_document))
    patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
    patient.fetch("visits") << {
      "key" => 1,
      "date" => Date.new(2025, 5, 1),
      "service_category" => "A",
      "clinic" => "01"
    }
    patient.fetch("visits") << {
      "key" => "1",
      "date" => Date.new(2025, 5, 2),
      "service_category" => "A",
      "clinic" => "01"
    }
    population = POP.new(data)
    error = assert_raises(ArgumentError) { render(population) }
    assert_match(/RP801/, error.message)
    assert_match(/RP801\/1/, error.message)
  end

  def test_patient_and_visit_field_dispositions_are_pinned
    patient_members = POP::Patient.members.map(&:to_s)
    assert_equal patient_members.sort, RENDERER::PATIENT_FIELDS.keys.sort
    RENDERER::PATIENT_FIELDS.each_value do |disposition|
      assert_includes FIELD_DISPOSITIONS, disposition
    end
    assert_equal :label, RENDERER::PATIENT_FIELDS.fetch("parity_id")
    assert_equal :label, RENDERER::PATIENT_FIELDS.fetch("cohorts")
    %w[name sex dob beneficiary community visits].each do |field|
      assert_equal :rendered, RENDERER::PATIENT_FIELDS.fetch(field)
    end
    %w[povs problems labs].each do |field|
      assert_equal :refused, RENDERER::PATIENT_FIELDS.fetch(field)
    end
    assert_equal :rendered, RENDERER::PATIENT_FIELDS.fetch("vitals")
    assert_equal :rendered, RENDERER::PATIENT_FIELDS.fetch("deceased")

    assert_equal POP::VISIT_KEYS.sort, RENDERER::VISIT_FIELDS.keys.sort
    RENDERER::VISIT_FIELDS.each_value do |disposition|
      assert_includes FIELD_DISPOSITIONS, disposition
    end
    assert_equal :label, RENDERER::VISIT_FIELDS.fetch("key")
    %w[date service_category clinic].each do |field|
      assert_equal :rendered, RENDERER::VISIT_FIELDS.fetch(field)
    end
  end

  def test_phq9_vital_renders_integer_score_and_type
    population = with_patient_fact("RP802", "vitals", { "type" => "PHQ9", "score" => 4, "visit" => "v1" })
    calls = render(population)
    vital_call = calls.find { |row| row.fetch(:method) == :seed_measurement }
    assert_equal "PHQ9", vital_call.fetch(:args).fetch(:type)
    assert_equal 4, vital_call.fetch(:args).fetch(:value)
  end

  def test_render_raises_argument_error_when_phq9_score_exceeds_seeder_range
    population = vitals_only_population("RP802", { "type" => "PHQ9", "score" => 28, "visit" => "v1" })
    error = assert_raises(ArgumentError) { render(population) }
    assert_match(/RP802/, error.message)
    assert_match(/PHQ9/, error.message)
    assert_includes error.message, 28.inspect
  end

  def test_render_raises_argument_error_when_phq9_score_is_not_an_integer
    population = vitals_only_population("RP802", { "type" => "PHQ9", "score" => 4.0, "visit" => "v1" })
    error = assert_raises(ArgumentError) { render(population) }
    assert_match(/RP802/, error.message)
    assert_match(/PHQ9/, error.message)
    assert_includes error.message, 4.0.inspect
  end

  def test_render_raises_argument_error_when_bp_systolic_is_not_greater_than_diastolic
    vital = { "type" => "BP", "systolic" => 78, "diastolic" => 128, "visit" => "v1" }
    population = vitals_only_population("RP802", vital)
    error = assert_raises(ArgumentError) { render(population) }
    assert_match(/RP802/, error.message)
    assert_match(/BP/, error.message)
    assert_includes error.message, "78/128".inspect
  end

  def test_renderer_and_measurement_refusal_agree_on_rendered_vital_values
    cases = [
      [ { "type" => "BP", "systolic" => 128, "diastolic" => 78, "visit" => "v1" }, false ],
      [ { "type" => "PHQ9", "score" => 4, "visit" => "v1" }, false ],
      [ { "type" => "PHQ9", "score" => 28, "visit" => "v1" }, true ],
      [ { "type" => "PHQ9", "score" => 4.0, "visit" => "v1" }, true ],
      [ { "type" => "BP", "systolic" => 78, "diastolic" => 128, "visit" => "v1" }, true ]
    ]
    cases.each do |vital, must_refuse|
      type = vital.fetch("type")
      value = rendered_vital_value(vital)
      refusal = SEEDER.measurement_refusal(type, value)
      population = vitals_only_population("RP802", vital)
      if must_refuse
        refute_nil refusal, "measurement_refusal must refuse #{type} #{value.inspect}"
        error = assert_raises(ArgumentError) { render(population) }
        assert_match(/RP802/, error.message)
        assert_match(/#{type}/, error.message)
        assert_includes error.message, value.inspect
      else
        assert_nil refusal, "measurement_refusal must accept #{type} #{value.inspect}"
        calls = render(population)
        refute_empty calls.select { |call| call.fetch(:method) == :seed_measurement }
      end
    end
  end

  def test_each_vital_renders_after_that_patients_visits_in_population_order
    data = Marshal.load(Marshal.dump(seedable_document))
    patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
    patient["vitals"] = [
      { "type" => "BP", "systolic" => 128, "diastolic" => 78, "visit" => "v1" },
      { "type" => "PHQ9", "score" => 3, "visit" => "v2" }
    ]
    population = POP.new(data)
    calls = render(population)
    refs = calls.map { |call| call.fetch(:ref) }
    v1_index = refs.index("RP801/v1")
    v2_index = refs.index("RP801/v2")
    vitals1_index = refs.index("RP801/vitals/1")
    vitals2_index = refs.index("RP801/vitals/2")
    refute_nil v1_index
    refute_nil v2_index
    refute_nil vitals1_index
    refute_nil vitals2_index
    assert_operator vitals1_index, :>, v1_index
    assert_operator vitals1_index, :>, v2_index, "vitals follow all visit calls for the patient"
    assert_operator vitals2_index, :>, vitals1_index
    assert_equal "RP801/v1", calls[vitals1_index].fetch(:args).fetch(:visit_ien).fetch(:ref)
    assert_equal "RP801/v2", calls[vitals2_index].fetch(:args).fetch(:visit_ien).fetch(:ref)
  end

  def test_deceased_renders_last_among_that_patients_calls_after_visits_and_vitals
    deceased = Date.new(2025, 9, 15)
    data = Marshal.load(Marshal.dump(seedable_document))
    patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
    patient["deceased"] = deceased
    patient["vitals"] = [
      { "type" => "BP", "systolic" => 128, "diastolic" => 78, "visit" => "v1" }
    ]
    %w[povs problems labs].each { |key| patient[key] = [] }
    population = POP.new(data)
    calls = render(population)
    parity_calls = calls.select { |call| call.fetch(:parity_id) == "RP801" }
    refs = parity_calls.map { |call| call.fetch(:ref) }
    death_index = refs.index("RP801/deceased")
    refute_nil death_index
    assert_operator death_index, :>, refs.index("RP801")
    assert_operator death_index, :>, refs.index("RP801/v1")
    assert_operator death_index, :>, refs.index("RP801/v2")
    assert_operator death_index, :>, refs.index("RP801/vitals/1")
    death_call = parity_calls[death_index]
    assert_equal deceased, death_call.fetch(:args).fetch(:date)
    assert_equal({ ref: "RP801" }, death_call.fetch(:args).fetch(:dfn))
  end

  def test_patient_with_vitals_and_labs_raises_unseedable_for_labs_only
    data = Marshal.load(Marshal.dump(seedable_document))
    patient = data.fetch("patients").find { |row| row["parity_id"] == "RP801" }
    patient["vitals"] = [ sample_bp_vital ]
    patient["labs"] = [ sample_lab ]
    population = POP.new(data)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP801", "labs" ]
    refute error.facts.include?([ "RP801", "vitals" ])
  end

  def test_every_string_in_call_args_and_ref_links_is_frozen
    calls = render(@seedable)
    calls.each do |call|
      assert_frozen_strings(call.fetch(:ref), "ref")
      assert_frozen_strings(call.fetch(:parity_id), "parity_id")
      assert_frozen_strings_in_value(call.fetch(:args), "args for #{call.fetch(:ref)}")
    end
  end

  private

  def render(population) = RENDERER.new(population).render

  def seed_public_methods
    SEEDER.public_instance_methods(false).select { |name| name.to_s.start_with?("seed_") }
  end

  def unseedable_pairs_from_shipped_yaml(path)
    data = YAML.safe_load_file(path, permitted_classes: [ Date ], aliases: false)
    gpra_communities = data.fetch("communities").select { |row| row["gpra_taxonomy"] == true }.map { |row| row.fetch("name") }
    data.fetch("patients").flat_map { |raw|
      parity_id = raw.fetch("parity_id")
      UNSEEDABLE_FACT_ORDER.filter_map { |fact|
        next unless unseedable_fact_carried_in_yaml?(raw, fact, gpra_communities)

        [ parity_id, fact ]
      }
    }
  end

  def unseedable_fact_carried_in_yaml?(raw, fact, gpra_communities)
    case fact
    when "povs", "problems", "labs"
      list = raw[fact]
      !list.nil? && list.is_a?(Array) && !list.empty?
    when "vitals", "deceased"
      false
    when "gpra_taxonomy"
      community = raw.fetch("community")
      population_gpra = gpra_communities.include?(community)
      twin_gpra = TWIN_GPRA_COMMUNITIES.include?(community)
      population_gpra != twin_gpra
    else
      raise ArgumentError, "unknown unseedable fact #{fact.inspect}"
    end
  end

  def population_document_with_charlie(gpra_taxonomy:, moved_parity_id:)
    data = Marshal.load(Marshal.dump(seedable_document))
    data.fetch("communities") << { "name" => CHARLIE_COMMUNITY, "gpra_taxonomy" => gpra_taxonomy }
    patient = data.fetch("patients").find { |row| row["parity_id"] == moved_parity_id }
    refute_nil patient
    patient["community"] = CHARLIE_COMMUNITY
    data
  end

  def population_stub(patients, gpra_communities)
    stub = Object.new
    stub.define_singleton_method(:patients) { patients }
    stub.define_singleton_method(:gpra_communities) { gpra_communities }
    stub
  end

  def check_fields_with(overrides = {})
    RENDERER.check_fields(
      patient_members: overrides.fetch(:patient_members, POP::Patient.members.map(&:to_s)),
      visit_keys: overrides.fetch(:visit_keys, POP::VISIT_KEYS),
      patient_fields: overrides.fetch(:patient_fields, RENDERER::PATIENT_FIELDS),
      visit_fields: overrides.fetch(:visit_fields, RENDERER::VISIT_FIELDS),
      patient_args: overrides.fetch(:patient_args, RENDERER::PATIENT_ARGS),
      visit_args: overrides.fetch(:visit_args, RENDERER::VISIT_ARGS)
    )
  end

  def seedable_document
    @seedable_document ||= YAML.safe_load_file(SEEDABLE_PATH, permitted_classes: [ Date ], aliases: false)
  end

  def with_patient_field(parity_id, field, value)
    data = Marshal.load(Marshal.dump(seedable_document))
    patient = data.fetch("patients").find { |row| row["parity_id"] == parity_id }
    refute_nil patient
    patient[field] = value
    POP.new(data)
  end

  def with_patient_fact(parity_id, fact, row)
    data = Marshal.load(Marshal.dump(seedable_document))
    patient = data.fetch("patients").find { |row| row["parity_id"] == parity_id }
    refute_nil patient
    patient[fact] = [ row ]
    POP.new(data)
  end

  def sample_lab
    { "loinc" => "4548-4", "value" => 9.5, "unit" => "%", "resulted" => "2025-05-01T09:00:00Z" }
  end

  def sample_bp_vital
    { "type" => "BP", "systolic" => 128, "diastolic" => 78, "visit" => "v1" }
  end

  def deceased_only_population(parity_id, deceased_date)
    data = Marshal.load(Marshal.dump(seedable_document))
    data.fetch("patients").each do |patient|
      %w[povs problems labs deceased vitals].each { |key| patient.delete(key) }
      patient["povs"] = []
      patient["problems"] = []
      patient["labs"] = []
      patient["vitals"] = []
      next unless patient["parity_id"] == parity_id

      patient["deceased"] = deceased_date unless deceased_date.nil?
    end
    POP.new(data)
  end

  def vitals_only_population(parity_id, vital)
    data = Marshal.load(Marshal.dump(seedable_document))
    data.fetch("patients").each do |patient|
      %w[povs problems labs deceased].each { |key| patient.delete(key) }
      patient["povs"] = []
      patient["problems"] = []
      patient["labs"] = []
      patient["vitals"] = patient["parity_id"] == parity_id ? [ vital ] : []
    end
    POP.new(data)
  end

  def rendered_vital_value(vital)
    case vital.fetch("type")
    when "BP"
      "#{vital.fetch("systolic")}/#{vital.fetch("diastolic")}"
    when "PHQ9", "PHQ2"
      vital.fetch("score")
    else
      raise ArgumentError, "vital type #{vital.fetch("type").inspect} has no rendered value"
    end
  end

  def keyword_names(parameters)
    parameters.select { |kind, _| %i[key keyreq].include?(kind) }.map(&:last)
  end

  def required_keyword_names(parameters)
    parameters.select { |kind, _| kind == :keyreq }.map(&:last)
  end

  def assert_ref_args_point_to_earlier_refs(calls)
    seen = []
    calls.each do |call|
      refs_in_args = ref_links(call.fetch(:args))
      refs_in_args.each do |ref|
        assert_includes seen, ref, "ref #{ref.inspect} in #{call.fetch(:ref)} must point to an earlier call"
      end
      seen << call.fetch(:ref)
    end
  end

  def ref_links(value)
    case value
    when Hash
      if value.keys == [ :ref ] || value.keys.sort == [ :ref ]
        [ value.fetch(:ref) ]
      else
        value.values.flat_map { |v| ref_links(v) }
      end
    when Array
      value.flat_map { |v| ref_links(v) }
    else
      []
    end
  end

  def assert_patients_before_their_visits(calls)
    positions = calls.each_with_index.to_h { |call, index| [ call.fetch(:ref), index ] }
    @seedable.patients.each do |patient|
      patient_index = positions.fetch(patient.parity_id)
      patient.visits.each do |visit|
        ref = "#{patient.parity_id}/#{visit.fetch("key")}"
        assert_operator positions.fetch(ref), :>, patient_index
      end
    end
  end

  def refute_invented_snomed(calls)
    calls.each do |call|
      refute args_contain_key?(call.fetch(:args), :snomed_ct),
        "call #{call.fetch(:ref)} must not invent snomed_ct"
    end
  end

  def args_contain_key?(value, key)
    case value
    when Hash
      return true if value.key?(key)

      value.values.any? { |v| args_contain_key?(v, key) }
    when Array
      value.any? { |v| args_contain_key?(v, key) }
    else
      false
    end
  end

  def assert_frozen_strings_in_value(value, label)
    case value
    when String
      assert_frozen_strings(value, label)
    when Hash
      value.each { |key, child| assert_frozen_strings_in_value(child, "#{label}.#{key}") }
    when Array
      value.each_with_index { |child, index| assert_frozen_strings_in_value(child, "#{label}[#{index}]") }
    end
  end

  def assert_frozen_strings(string, label)
    assert string.frozen?, "#{label} string #{string.inspect} must be frozen"
  end
end
