# frozen_string_literal: true

require "date"
require_relative "parity_population"
require_relative "fileman_seeder"
require_relative "community_taxonomy_setup"

module ParityHarness
  # Renders one parity population as an ordered list of FilemanSeeder calls
  # (rook#170). Each call names a public seeder method and passes only values
  # the population already carries. A fact the seeder cannot write raises
  # UnseedableFact, naming every such fact, before any call is returned.
  # povs are refused, for the existing reason, when any POV lacks snomed_ct.
  # problems are refused when any problem lacks snomed_ct. labs are refused
  # when any lab's LOINC is not a key of LabTaxonomySetup::TESTS. A row
  # without a value renders value: nil. seed_lab files each of those LOINCs,
  # including a blank result. Each POV, problem, and lab that can be written
  # is its own call. Per patient the order is
  # seed_patient, visits, vitals, labs, dentals, exams, problems, POVs, then a
  # deceased date. A dentals row is one seed_dental call and an exams row one
  # seed_exam call (rook#150), each with the visit's ref, the patient's ref and
  # the population's own code. Influenza (rook#257) adds immunizations
  # (seed_immunization, with the visit's ref), contraindications and refusals
  # (seed_contraindication and seed_refusal, each with the patient's ref, the
  # CVX, the reason and the date), one call per row after the exams and before
  # the problems.
  # Problems precede POVs because
  # BEHOENPC SAVE reuses the patient's undeleted problem for the concept,
  # while BGOPROB SET never dedupes; seeding the problem first leaves one
  # entry. A POV whose concept has no seeded problem
  # makes RPMS file a problem-list entry of its own (RPMS EHR behaviour, see
  # FilemanSeeder's header). An unmapped SNOMED CT concept,
  # a concept mapped to another ICD-10 code, or a problem status outside
  # PROBLEM_STATUS raises ArgumentError before any call list is returned.
  # A nil status is named with inspect, so the message says nil.
  # Vitals are seed_measurement calls, one per vital after that patient's
  # visits: BP as "systolic/diastolic", a PHQ score unchanged. A deceased
  # date is one seed_death call, that patient's last.
  # gpra_taxonomy is refused when the population and
  # CommunityTaxonomySetup::COMMUNITIES disagree about the patient's
  # community; the message names that community. A seed_patient id outside
  # FilemanSeeder::ID_FORMAT raises ArgumentError naming the parity id.
  # A rendered vital that FilemanSeeder.measurement_refusal refuses raises
  # ArgumentError naming the parity id, the type, the value, and that reason.
  # Replaying the calls on the twin is #148's job. Rendering calls no RPC.
  # Loading the seeder and the taxonomy setup loads the RPC client; render
  # does not call it.
  # An arg `{ ref: "<ref>" }` is the result of the earlier call with that ref.
  # The driver resolves it, e.g. the DFN seed_patient returned.
  class SeedRenderer
    class UnseedableFact < StandardError
      attr_reader :facts

      def initialize(facts, communities: {})
        @facts = facts.map(&:freeze).freeze
        super(@facts.map { |parity_id, fact|
          "#{parity_id} #{fact}: #{reason_for(fact, communities[parity_id])}"
        }.join("; "))
      end

      private

      # gpra_taxonomy's reason is a format string with %{community}. Other
      # reasons have no placeholder; format leaves them unchanged.
      def reason_for(fact, community)
        format(SeedRenderer::SEEDING.fetch(fact).fetch(:reason), community: community)
      end
    end

    # Population fact => the FilemanSeeder method that writes it, and the
    # reason this renderer refuses the fact. method nil: FilemanSeeder has
    # no writer for it. reason nil: the fact is rendered from the population's
    # own values. povs and problems keep a reason and are refused only when a
    # row lacks snomed_ct; otherwise each row is its own call. labs keep a
    # reason and are refused only when a row's LOINC is not in
    # LabTaxonomySetup::TESTS; a row without a value renders value: nil.
    # Otherwise each lab is its own seed_lab call. visits, vitals and deceased are calls of their
    # own (seed_visit, seed_measurement, seed_death), not patient keywords.
    # "patient" is the demographic record.
    # Cohorts are harness labels and stay out of this table. gpra_taxonomy is
    # site setup, refused when the population and the twin's taxonomy setup
    # disagree about the patient's community. That reason is formatted with
    # the community name.
    SEEDING = {
      "patient" => { method: :seed_patient, reason: nil }.freeze,
      "visits" => { method: :seed_visit, reason: nil }.freeze,
      "povs" => {
        method: :seed_pov,
        reason: "seed_pov needs a SNOMED CT concept the population does not carry"
      }.freeze,
      "problems" => {
        method: :seed_problem,
        reason: "seed_problem needs a SNOMED CT concept the population does not carry"
      }.freeze,
      "labs" => {
        method: :seed_lab,
        reason: "seed_lab files only LOINC #{LabTaxonomySetup::TESTS.keys.join(', ')}".freeze
      }.freeze,
      "vitals" => { method: :seed_measurement, reason: nil }.freeze,
      "dentals" => { method: :seed_dental, reason: nil }.freeze,
      "exams" => { method: :seed_exam, reason: nil }.freeze,
      "immunizations" => { method: :seed_immunization, reason: nil }.freeze,
      "contraindications" => { method: :seed_contraindication, reason: nil }.freeze,
      "refusals" => { method: :seed_refusal, reason: nil }.freeze,
      "deceased" => { method: :seed_death, reason: nil }.freeze,
      "gpra_taxonomy" => {
        method: nil,
        reason: "population and the twin's GPRA taxonomy setup disagree about %{community}"
      }.freeze
    }.freeze

    # SNOMED CT concept => ICD-10 code, read back from BEHOENPC SAVE on
    # openrpms bcer-9.0-20261203-78e84d9-ydb. RPMS spells I10 as `I10.`; the
    # map uses the population's spelling.
    TWIN_SNOMED_ICD10 = {
      "44054006" => "E11.9",
      "38341003" => "I10",
      "105401000119101" => "E08.9",
      "8801005" => "E13.9"
    }.freeze

    # Population problem status => the status name seed_problem files.
    PROBLEM_STATUS = { "active" => "Chronic", "inactive" => "Inactive" }.freeze

    # How each patient member and visit key is treated. :rendered values go
    # into a call, :refused facts carry a SEEDING reason, :label fields are
    # harness identity. povs and problems stay :refused: a row without
    # snomed_ct refuses the fact, which is why the reason stays on SEEDING
    # and the fields stay out of PATIENT_ARGS. labs stay :refused for the
    # same shape: a row whose LOINC is not in LabTaxonomySetup::TESTS refuses
    # the fact; when every lab's LOINC is in that table, each is a seed_lab
    # call, and a missing value is passed as nil. When every POV and
    # problem row carries snomed_ct they are emitted as seed_problem calls,
    # then seed_pov calls.
    # check_fields rejects a member this table omits, an unknown disposition,
    # a refused field with no reason, and an args table that does not match
    # the rendered keywords. A rendered field with its own SEEDING method
    # (visits) is a call, not an args keyword.
    PATIENT_FIELDS = {
      "parity_id" => :label,
      "name" => :rendered,
      "sex" => :rendered,
      "dob" => :rendered,
      "beneficiary" => :rendered,
      "community" => :rendered,
      "cohorts" => :label,
      "visits" => :rendered,
      "povs" => :refused,
      "problems" => :refused,
      "labs" => :refused,
      "vitals" => :rendered,
      "deceased" => :rendered,
      "dentals" => :rendered,
      "exams" => :rendered,
      "immunizations" => :rendered,
      "contraindications" => :rendered,
      "refusals" => :rendered
    }.freeze

    VISIT_FIELDS = {
      "key" => :label,
      "date" => :rendered,
      "service_category" => :rendered,
      "clinic" => :rendered
    }.freeze

    # Population field => FilemanSeeder keyword. Rendering builds call args
    # from these tables. name becomes the chart id with NAME_PREFIX removed;
    # every other value is the population's own. visits are seed_visit calls,
    # vitals are seed_measurement calls, and a deceased date is a seed_death
    # call, so none of them is a patient keyword.
    # A visit's dfn is the patient's ref, added beside VISIT_ARGS.
    PATIENT_ARGS = {
      "name" => :id,
      "sex" => :sex,
      "dob" => :dob,
      "beneficiary" => :beneficiary,
      "community" => :community
    }.freeze

    VISIT_ARGS = {
      "date" => :date,
      "service_category" => :service_category,
      "clinic" => :clinic
    }.freeze

    def initialize(population) = @population = population

    def render
      self.class.check_fields(
        patient_members: ParityPopulation::Patient.members.map(&:to_s),
        visit_keys: ParityPopulation::VISIT_KEYS
      )
      check_clinical_rows
      refused = unseedable_facts
      raise UnseedableFact.new(refused, communities: communities_by_parity_id) if refused.any?

      reject_refused_vitals
      calls = @population.patients.flat_map { |patient| calls_for(patient) }
      reject_duplicate_refs(calls)
      calls.freeze
    end

    # Returns nil when the field tables, the args tables, and the population's
    # members agree. A rendered field with a SEEDING method is its own call
    # (visits, vitals, deceased); every other rendered field is a keyword in
    # the args table.
    def self.check_fields(patient_members:, visit_keys:,
      patient_fields: PATIENT_FIELDS, visit_fields: VISIT_FIELDS,
      patient_args: PATIENT_ARGS, visit_args: VISIT_ARGS)
      check_declared(patient_members, patient_fields, "patient", "PATIENT_FIELDS")
      check_declared(visit_keys, visit_fields, "visit", "VISIT_FIELDS")
      check_dispositions(patient_fields, "patient")
      check_dispositions(visit_fields, "visit")
      check_refused_reasons(patient_fields, "patient")
      check_refused_reasons(visit_fields, "visit")
      check_args(patient_fields, patient_args, "patient")
      check_args(visit_fields, visit_args, "visit")
      nil
    end

    class << self
      private

      def check_declared(names, fields, kind, table_name)
        missing = names - fields.keys
        return if missing.empty?

        raise ArgumentError, "#{kind} fields #{missing.inspect} are not declared in #{table_name}"
      end

      def check_dispositions(fields, kind)
        fields.each do |field, disposition|
          next if %i[rendered refused label].include?(disposition)

          raise ArgumentError, "#{kind} field #{field.inspect} has unknown disposition #{disposition.inspect}"
        end
      end

      def check_refused_reasons(fields, kind)
        fields.each do |field, disposition|
          next unless disposition == :refused
          next unless SEEDING.dig(field, :reason).nil?

          raise ArgumentError, "refused #{kind} field #{field.inspect} has no SEEDING reason"
        end
      end

      # argument fields: rendered, and not a SEEDING call of their own.
      def check_args(fields, args, kind)
        expected = argument_fields(fields)
        missing = expected - args.keys
        unless missing.empty?
          raise ArgumentError, "rendered #{kind} field #{missing.first.inspect} has no args entry"
        end

        extra = args.keys - expected
        return if extra.empty?

        raise ArgumentError, "#{kind} args entry #{extra.first.inspect} is not a rendered field"
      end

      def argument_fields(fields)
        fields.filter_map { |field, disposition|
          next unless disposition == :rendered
          next unless SEEDING.dig(field, :method).nil?

          field
        }
      end
    end

    private

    def communities_by_parity_id
      @population.patients.to_h { |patient| [ patient.parity_id, patient.community ] }
    end

    # Patient order, and within a patient the order of SEEDING. A fact with a
    # nil reason is rendered, not refused (patient, visits, vitals, deceased).
    # nil and empty lists are absent. povs and problems are present when any
    # row lacks a String snomed_ct. labs are present when any row's LOINC is
    # not a key of LabTaxonomySetup::TESTS. gpra_taxonomy is
    # present when gpra_communities and CommunityTaxonomySetup::COMMUNITIES
    # disagree about the patient's community.
    def unseedable_facts
      @population.patients.flat_map { |patient|
        SEEDING.filter_map { |fact, row|
          next if row[:reason].nil?
          next unless carried?(patient, fact)

          [ patient.parity_id, fact ]
        }
      }
    end

    # Presence of a refused fact. Vitals and a deceased date are rendered, so
    # they are not a refusal here; a list check would claim a vital list is
    # unseedable. A lab list is refused only when a row cannot be written.
    def carried?(patient, fact)
      case fact
      when "povs" then missing_snomed?(patient.povs)
      when "problems" then missing_snomed?(patient.problems)
      when "labs" then unseedable_labs?(patient.labs)
      when "gpra_taxonomy" then gpra_membership_disagrees?(patient.community)
      else
        raise ArgumentError, "no presence rule for population fact #{fact.inspect}"
      end
    end

    def gpra_membership_disagrees?(community)
      listed = @population.gpra_communities.include?(community)
      twin_listed = CommunityTaxonomySetup::COMMUNITIES.include?(community)
      listed != twin_listed
    end

    def list_carried?(list) = !list.nil? && !list.empty?

    # seed_lab files a LOINC in LabTaxonomySetup::TESTS, with or without a
    # value. Any other LOINC refuses the whole labs fact. An empty or absent
    # list is not refused and renders no calls.
    def unseedable_labs?(list)
      list_carried?(list) && list.any? { |row| unseedable_lab_row?(row) }
    end

    def unseedable_lab_row?(row)
      return false unless row.is_a?(Hash)

      !LabTaxonomySetup::TESTS.key?(row.fetch("loinc", nil).to_s)
    end

    # A refused pov or problem list: any row without a String concept. An
    # empty or absent list is not refused and renders no calls.
    def missing_snomed?(list)
      list_carried?(list) && list.any? { |row| row.is_a?(Hash) && !row.fetch("snomed_ct", nil).is_a?(String) }
    end

    # Concept and status checks run before any call list is returned, including
    # when a later fact will be refused.
    def check_clinical_rows
      @population.patients.each do |patient|
        Array(patient.povs).each { |row| check_snomed_code(patient.parity_id, row) }
        Array(patient.problems).each do |row|
          check_problem_status(patient.parity_id, row)
          check_snomed_code(patient.parity_id, row)
        end
      end
    end

    def check_snomed_code(parity_id, row)
      concept = row["snomed_ct"]
      return unless concept.is_a?(String)

      code = row["code"].to_s
      return if TWIN_SNOMED_ICD10[concept] == code

      raise ArgumentError, "#{parity_id} code #{code} concept #{concept} is not the twin SNOMED CT map for that code"
    end

    def check_problem_status(parity_id, problem)
      status = problem["status"]
      return if PROBLEM_STATUS.key?(status)

      # nil.inspect is "nil". Interpolating nil would leave the status blank.
      raise ArgumentError, "#{parity_id} problem status #{status.inspect} is outside the problem status table"
    end

    # Per patient: seed_patient, visits, vitals, labs, dentals, exams,
    # immunizations, contraindications, refusals, problems, then POVs.
    # BEHOENPC SAVE reuses the patient's undeleted problem for the concept,
    # while BGOPROB SET never dedupes; seeding the problem first leaves one
    # entry. Labs follow vitals and precede problems.
    def calls_for(patient)
      parity_id = patient.parity_id
      [ call(parity_id, parity_id, "patient", patient_args(patient)) ] +
        visit_calls(patient) +
        vital_calls(patient) +
        lab_calls(patient) +
        coded_calls(patient, "dentals") +
        coded_calls(patient, "exams") +
        immunization_calls(patient) +
        dated_calls(patient, "contraindications") +
        dated_calls(patient, "refusals") +
        problem_calls(patient) +
        pov_calls(patient) +
        death_calls(patient)
    end

    def visit_calls(patient)
      parity_id = patient.parity_id
      patient.visits.map { |visit|
        ref = "#{parity_id}/#{visit.fetch("key")}"
        call(parity_id, ref, "visits", visit_args(parity_id, visit))
      }
    end

    # Population order, 1-based. A refused list renders no calls; render has
    # already raised UnseedableFact for it.
    def pov_calls(patient)
      return [] if missing_snomed?(patient.povs)

      parity_id = patient.parity_id
      Array(patient.povs).each_with_index.map { |pov, index|
        call(parity_id, "#{parity_id}/pov/#{index + 1}", "povs", pov_args(parity_id, pov))
      }
    end

    def problem_calls(patient)
      return [] if missing_snomed?(patient.problems)

      parity_id = patient.parity_id
      Array(patient.problems).each_with_index.map { |problem, index|
        call(parity_id, "#{parity_id}/problem/#{index + 1}", "problems", problem_args(parity_id, problem))
      }
    end

    # Population order, 1-based. A refused list renders no calls; render has
    # already raised UnseedableFact for it. value is the population's own
    # number, or nil when the row carries no value. resulted is
    # DateTime.iso8601 of the stored string.
    def lab_calls(patient)
      return [] if unseedable_labs?(patient.labs)

      parity_id = patient.parity_id
      Array(patient.labs).each_with_index.map { |lab, index|
        call(parity_id, "#{parity_id}/labs/#{index + 1}", "labs", lab_args(parity_id, lab))
      }
    end

    # Population order, 1-based. Each row is one call; the code is the
    # population's own string.
    def coded_calls(patient, fact)
      parity_id = patient.parity_id
      patient.public_send(fact).each_with_index.map { |row, index|
        ref = "#{parity_id}/#{fact}/#{index + 1}"
        args = { visit_ien: { ref: "#{parity_id}/#{row.fetch("visit")}" }, dfn: { ref: parity_id },
                 code: row.fetch("code") }
        call(parity_id, ref, fact, args)
      }
    end

    def immunization_calls(patient)
      parity_id = patient.parity_id
      patient.immunizations.each_with_index.map { |row, index|
        args = { visit_ien: { ref: "#{parity_id}/#{row.fetch("visit")}" }, dfn: { ref: parity_id },
                 cvx: row.fetch("cvx") }
        call(parity_id, "#{parity_id}/immunizations/#{index + 1}", "immunizations", args)
      }
    end

    # contraindications and refusals: population order, 1-based, one call per
    # row with the population's own cvx, reason and date.
    def dated_calls(patient, fact)
      parity_id = patient.parity_id
      patient.public_send(fact).each_with_index.map { |row, index|
        args = { dfn: { ref: parity_id }, cvx: row.fetch("cvx"), reason: row.fetch("reason"),
                 date: row.fetch("date") }
        call(parity_id, "#{parity_id}/#{fact}/#{index + 1}", fact, args)
      }
    end

    def lab_args(parity_id, lab)
      {
        visit_ien: { ref: "#{parity_id}/#{lab.fetch("visit")}" },
        dfn: { ref: parity_id },
        loinc: lab.fetch("loinc"),
        value: lab.fetch("value", nil),
        resulted: DateTime.iso8601(lab.fetch("resulted"))
      }
    end

    def pov_args(parity_id, pov)
      {
        visit_ien: { ref: "#{parity_id}/#{pov.fetch("visit")}" },
        dfn: { ref: parity_id },
        icd_code: pov.fetch("code"),
        snomed_ct: pov.fetch("snomed_ct")
      }
    end

    def problem_args(parity_id, problem)
      args = {
        dfn: { ref: parity_id },
        icd_code: problem.fetch("code"),
        snomed_ct: problem.fetch("snomed_ct"),
        entered: problem.fetch("entered"),
        status: PROBLEM_STATUS.fetch(problem.fetch("status"))
      }
      args[:onset] = problem.fetch("onset") if problem.key?("onset")
      args
    end

    # Before any call is returned: the value seed_measurement would file must
    # be one FilemanSeeder.measurement_refusal accepts. Same shape as the
    # ID_FORMAT check — parity id, then the refused value.
    def reject_refused_vitals
      @population.patients.each do |patient|
        vitals = patient.vitals
        next if vitals.nil? || vitals.empty?

        vitals.each do |vital|
          type = vital.fetch("type")
          value = vital_value(vital)
          reason = FilemanSeeder.measurement_refusal(type, value)
          next if reason.nil?

          raise ArgumentError, "#{patient.parity_id} vital #{type} #{value.inspect}: #{reason}"
        end
      end
    end

    def vital_calls(patient)
      vitals = patient.vitals
      return [] if vitals.nil? || vitals.empty?

      parity_id = patient.parity_id
      vitals.each_with_index.map { |vital, index|
        ref = "#{parity_id}/vitals/#{index + 1}"
        call(parity_id, ref, "vitals", vital_args(parity_id, vital))
      }
    end

    # One seed_death, that patient's last call, when deceased is set.
    def death_calls(patient)
      return [] if patient.deceased.nil?

      parity_id = patient.parity_id
      args = { dfn: { ref: parity_id }, date: patient.deceased }
      [ call(parity_id, "#{parity_id}/deceased", "deceased", args) ]
    end

    def vital_args(parity_id, vital)
      {
        dfn: { ref: parity_id },
        visit_ien: { ref: "#{parity_id}/#{vital.fetch("visit")}" },
        type: vital.fetch("type"),
        value: vital_value(vital)
      }
    end

    # BP files as systolic/diastolic text. PHQ9, and PHQ2 if the population
    # gains it, files the score the population already carries.
    def vital_value(vital)
      case vital.fetch("type")
      when "BP"
        "#{vital.fetch("systolic")}/#{vital.fetch("diastolic")}"
      when "PHQ9", "PHQ2"
        vital.fetch("score")
      else
        raise ArgumentError, "vital type #{vital.fetch("type").inspect} has no seed value"
      end
    end

    # Every call ref, not only visits. Two calls with one ref are an error
    # before render returns the list.
    def reject_duplicate_refs(calls)
      seen = {}
      calls.each do |call|
        ref = call.fetch(:ref)
        if seen.key?(ref)
          raise ArgumentError, "#{call.fetch(:parity_id)} duplicate call ref #{ref}"
        end

        seen[ref] = true
      end
    end

    def call(parity_id, ref, fact, args)
      {
        parity_id: frozen_copy(parity_id),
        ref: frozen_copy(ref),
        method: SEEDING.fetch(fact).fetch(:method),
        args: frozen_copy(args)
      }.freeze
    end

    # Frozen copies of strings placed in a call. The population's own
    # objects stay untouched.
    def frozen_copy(value)
      case value
      when String
        value.dup.freeze
      when Hash
        value.to_h { |key, child| [ frozen_copy(key), frozen_copy(child) ] }.freeze
      when Array
        value.map { |child| frozen_copy(child) }.freeze
      else
        value
      end
    end

    def patient_args(patient)
      args = PATIENT_ARGS.to_h { |field, keyword| [ keyword, argument_value(patient, field) ] }
      id = args.fetch(PATIENT_ARGS.fetch("name"))
      return args if id.match?(FilemanSeeder::ID_FORMAT)

      raise ArgumentError, "#{patient.parity_id} seed_patient id #{id.inspect} does not match FilemanSeeder::ID_FORMAT"
    end

    # name is the chart id; the population prefix is not part of that id.
    # Every other field passes the population value through unchanged.
    def argument_value(patient, field)
      value = patient.public_send(field)
      return value unless field == "name"

      value.delete_prefix(ParityPopulation::NAME_PREFIX)
    end

    def visit_args(parity_id, visit)
      { dfn: { ref: parity_id } }.merge(
        VISIT_ARGS.to_h { |field, keyword| [ keyword, visit.fetch(field) ] }
      )
    end
  end
end
