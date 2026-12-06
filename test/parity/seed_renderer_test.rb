# frozen_string_literal: true

require "test_helper"
require "date"
require "yaml"
require_relative "../../features/parity/support/fileman_seeder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/seed_renderer"

class SeedRendererTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  SEEDER = ParityHarness::FilemanSeeder
  RENDERER = ParityHarness::SeedRenderer
  SEEDABLE_PATH = File.expand_path("fixtures/seedable_population.yml", __dir__).freeze
  SHIPPED_PATH = POP::DEFAULT_PATH
  # Matches SeedRenderer::SEEDING iteration order for facts with a refusal reason.
  UNSEEDABLE_FACT_ORDER = %w[povs problems labs vitals deceased].freeze
  FIELD_DISPOSITIONS = %i[rendered refused label].freeze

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

  def test_unseedable_vitals_names_parity_id_and_fact
    population = with_patient_fact("RP802", "vitals", sample_bp_vital)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP802", "vitals" ]
  end

  def test_unseedable_deceased_names_parity_id_and_fact
    population = with_patient_field("RP803", "deceased", Date.new(2025, 6, 30))
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP803", "deceased" ]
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
    vital_patient = data.fetch("patients").find { |row| row["parity_id"] == "RP802" }
    vital_patient["vitals"] = [ sample_bp_vital ]
    population = POP.new(data)
    error = assert_raises(RENDERER::UnseedableFact) { render(population) }
    assert_includes error.facts, [ "RP801", "labs" ]
    assert_includes error.facts, [ "RP802", "vitals" ]
    assert_operator error.facts.size, :>=, 2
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
    end
    alpha_ids.each do |parity_id|
      refute error.facts.include?([ parity_id, "gpra_taxonomy" ])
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
    %w[povs problems labs vitals deceased].each do |field|
      assert_equal :refused, RENDERER::PATIENT_FIELDS.fetch(field)
    end

    assert_equal POP::VISIT_KEYS.sort, RENDERER::VISIT_FIELDS.keys.sort
    RENDERER::VISIT_FIELDS.each_value do |disposition|
      assert_includes FIELD_DISPOSITIONS, disposition
    end
    assert_equal :label, RENDERER::VISIT_FIELDS.fetch("key")
    %w[date service_category clinic].each do |field|
      assert_equal :rendered, RENDERER::VISIT_FIELDS.fetch(field)
    end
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
    data.fetch("patients").flat_map { |raw|
      parity_id = raw.fetch("parity_id")
      UNSEEDABLE_FACT_ORDER.filter_map { |fact|
        next unless unseedable_fact_carried_in_yaml?(raw, fact)

        [ parity_id, fact ]
      }
    }
  end

  def unseedable_fact_carried_in_yaml?(raw, fact)
    case fact
    when "povs", "problems", "labs", "vitals"
      list = raw[fact]
      !list.nil? && list.is_a?(Array) && !list.empty?
    when "deceased"
      raw.key?("deceased") && !raw["deceased"].nil?
    else
      raise ArgumentError, "unknown unseedable fact #{fact.inspect}"
    end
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
