# frozen_string_literal: true

require "date"
require "digest"
require "json"
require "yaml"

module ParityHarness
  # Synthetic parity population (rook#144). A missing fact stays missing:
  # nothing here fills one in, and a bad row names the patient. Unknown keys
  # are rejected. A value is never defaulted into place.
  # A lab names the visit it belongs to. That key must be one of the
  # patient's visits, and the YYYY-MM-DD written in resulted (the stored
  # string, offset kept) must equal that visit's date. The comparison uses
  # those written digits and does not convert the timestamp to UTC.
  # dentals and exams (rook#150) are optional lists of { code:, visit: }
  # rows. dentals carry the four-digit RPMS Dental/ADA code as the twin
  # stores it ("0180"); exams carry the PCC exam code ("30"). visit names one
  # of the patient's visits. Unlike the other lists, an absent key is an empty
  # list, so a reader never has to tell absent from empty.
  # Influenza (rook#257) adds three more optional lists, absent = empty:
  # immunizations { cvx:, visit: }, contraindications { cvx:, reason:, date: }
  # and refusals { cvx:, reason:, date: }. cvx is a CVX code string of one to
  # three digits with no leading zero. A contraindication reason is the BI
  # TABLE CONTRA REASON name, a refusal reason is one of the PCC REASON NOT
  # DONE codes R N F P U S, and a date is a Date that is not before dob.
  class ParityPopulation
    DEFAULT_PATH = File.expand_path("../population/population.yml", __dir__).freeze
    NAME_PREFIX = "ZZROOKPARITY,"
    COMMUNITY_PREFIX = "ZZROOKPARITY "
    PARITY_ID = /\ARP\d{3}\z/
    BENEFICIARY = /\A\d{2}\z/
    CLINIC = /\A[0-9A-Z]{2}\z/
    ICD_CODE = /\A[A-Z]\d{2}(\.[0-9A-Z]{1,4})?\z/
    SNOMED_CT = /\A[1-9]\d{5,17}\z/
    LOINC = /\A\d{1,7}-\d\z/
    RESULTED = /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})\z/
    GIVEN_NAME = /\A[A-Z]+\z/
    LAB_UNITS = [ "%", "mmol/mol" ].freeze
    COHORTS = %w[
      baseline age-boundary taxonomy-edge mid-period-change visit-window-boundary beneficiary-fence
      community-fence dental influenza
    ].freeze
    REQUIRED_KEYS = %w[parity_id name sex dob beneficiary community visits].freeze
    OPTIONAL_KEYS = %w[cohorts povs problems labs vitals deceased dentals exams immunizations contraindications refusals].freeze
    TOP_KEYS = %w[period communities patients].freeze
    PERIOD_KEYS = %w[start end].freeze
    COMMUNITY_KEYS = %w[name gpra_taxonomy].freeze
    PATIENT_KEYS = (REQUIRED_KEYS + OPTIONAL_KEYS).freeze
    VISIT_KEYS = %w[key date service_category clinic].freeze
    POV_KEYS = %w[code visit snomed_ct].freeze
    PROBLEM_KEYS = %w[code status entered onset snomed_ct].freeze
    LAB_KEYS = %w[loinc value unit resulted visit].freeze
    DENTAL_KEYS = %w[code visit].freeze
    EXAM_KEYS = %w[code visit].freeze
    DENTAL_CODE = /\A\d{4}\z/
    EXAM_CODE = /\A\d{2}\z/
    IMMUNIZATION_KEYS = %w[cvx visit].freeze
    CONTRAINDICATION_KEYS = %w[cvx reason date].freeze
    REFUSAL_KEYS = %w[cvx reason date].freeze
    CVX_CODE = /\A[1-9]\d{0,2}\z/
    REFUSAL_REASONS = %w[R N F P U S].freeze
    LIST_KEYS = %w[povs problems labs vitals cohorts dentals exams immunizations contraindications refusals].freeze
    SEXES = %w[F M].freeze
    SERVICE_CATEGORIES = %w[A H].freeze
    VITAL_TYPES = %w[BP PHQ9].freeze
    BP_VITAL_KEYS = %w[type visit systolic diastolic].freeze
    PHQ9_VITAL_KEYS = %w[type visit score].freeze
    PROBLEM_STATUSES = %w[active inactive].freeze

    Patient = Data.define(
      :parity_id, :name, :sex, :dob, :beneficiary, :community, :cohorts,
      :visits, :povs, :problems, :labs, :vitals, :deceased, :dentals, :exams,
      :immunizations, :contraindications, :refusals
    )
    attr_reader :period, :patients, :communities, :gpra_communities, :content_hash

    def self.load(path = DEFAULT_PATH)
      data = YAML.safe_load_file(path, permitted_classes: [ Date ], aliases: false)
      raise ArgumentError, "population #{path} did not contain a document" unless data.is_a?(Hash)

      new(data)
    rescue Psych::AliasesNotEnabled, Psych::BadAlias, Psych::DisallowedClass, Psych::SyntaxError => error
      raise ArgumentError, "population file #{path} YAML problem: #{error.message}"
    end

    def initialize(data)
      reject_unknown_keys(data, TOP_KEYS, "population")
      @period = period_from(data)
      @communities, @gpra_communities = communities_from(data)
      @patients = patients_from(data)
      @content_hash = content_hash_of(data)
      freeze
    end

    def parity_ids = patients.map(&:parity_id)

    private

    def period_from(data)
      period = data["period"]
      raise ArgumentError, "population is missing period" unless period.is_a?(Hash)

      reject_unknown_keys(period, PERIOD_KEYS, "population period")
      start_date = date_of(period["start"], "population", "period start")
      end_date = date_of(period["end"], "population", "period end")
      if start_date > end_date
        raise ArgumentError, "population period start #{start_date} is after period end #{end_date}"
      end

      start_date..end_date
    end

    def communities_from(data)
      rows = data["communities"]
      raise ArgumentError, "population is missing communities" unless rows.is_a?(Array)

      names = []
      gpra = []
      rows.each do |raw|
        raise ArgumentError, "a community is not a record" unless raw.is_a?(Hash)

        reject_unknown_keys(raw, COMMUNITY_KEYS, "community #{raw["name"].inspect}")
        name = raw["name"].to_s
        unless name.start_with?(COMMUNITY_PREFIX)
          raise ArgumentError, "community #{name.inspect} lacks the #{COMMUNITY_PREFIX.inspect} prefix"
        end
        raise ArgumentError, "community #{name.inspect} is missing gpra_taxonomy" unless raw.key?("gpra_taxonomy")

        taxonomy = raw["gpra_taxonomy"]
        unless taxonomy == true || taxonomy == false
          raise ArgumentError, "community #{name.inspect} gpra_taxonomy #{taxonomy.inspect} is not true or false"
        end
        raise ArgumentError, "community #{name.inspect} repeats a community name" if names.include?(name)

        names << name.freeze
        gpra << name if taxonomy == true
      end
      [ names.freeze, gpra.freeze ]
    end

    def patients_from(data)
      rows = data["patients"]
      raise ArgumentError, "population is missing patients" unless rows.is_a?(Array)

      seen = {}
      names = {}
      rows.each_with_index.map { |raw, index|
        id = raw.is_a?(Hash) ? (raw["parity_id"] || raw["name"] || "patient #{index + 1}") : "patient #{index + 1}"
        if raw.is_a?(Hash)
          reject_unknown_keys(raw, PATIENT_KEYS, id)
          require_lists(raw, id)
        end
        REQUIRED_KEYS.each do |key|
          raise ArgumentError, "#{id} is missing required key #{key}" unless raw.is_a?(Hash) && !raw[key].nil?
        end
        patient = build_patient(raw, id)
        raise ArgumentError, "#{patient.parity_id} repeats a parity id" if seen[patient.parity_id]
        raise ArgumentError, "#{patient.parity_id} repeats patient name #{patient.name}" if names[patient.name]

        seen[patient.parity_id] = true
        names[patient.name] = true
        patient
      }.freeze
    end

    def build_patient(raw, id)
      parity_id = string_matching(raw["parity_id"], PARITY_ID, id, "parity_id")
      name = raw["name"].to_s.freeze
      sex = raw["sex"].to_s.freeze
      community = raw["community"].to_s.freeze
      check_name(name, id)
      raise ArgumentError, "#{id} sex #{sex.inspect} is not F or M" unless SEXES.include?(sex)

      beneficiary = string_matching(raw["beneficiary"], BENEFICIARY, id, "beneficiary")
      unless community.start_with?(COMMUNITY_PREFIX)
        raise ArgumentError, "#{id} community #{community.inspect} lacks the #{COMMUNITY_PREFIX.inspect} prefix"
      end
      unless @communities.include?(community)
        raise ArgumentError, "#{id} community #{community.inspect} is not in communities"
      end
      visits = build_visits(raw["visits"], id)
      dob = date_of(raw["dob"], id, "dob")
      deceased = (date_of(raw["deceased"], id, "deceased") if raw.key?("deceased") && !raw["deceased"].nil?)
      check_dates(id, dob, deceased, visits)
      Patient.new(
        parity_id: parity_id, name: name, sex: sex,
        dob: dob, beneficiary: beneficiary,
        community: community, cohorts: string_list(raw["cohorts"], id), visits: visits,
        povs: facts(raw, "povs", id, visits), problems: facts(raw, "problems", id, visits),
        labs: facts(raw, "labs", id, visits), vitals: facts(raw, "vitals", id, visits),
        deceased: deceased,
        dentals: coded_rows(raw, "dentals", id, visits, DENTAL_KEYS, DENTAL_CODE, "dental"),
        exams: coded_rows(raw, "exams", id, visits, EXAM_KEYS, EXAM_CODE, "exam"),
        immunizations: immunization_rows(raw, id, visits),
        contraindications: dated_rows(raw, "contraindications", id, dob, CONTRAINDICATION_KEYS, "contraindication"),
        refusals: dated_rows(raw, "refusals", id, dob, REFUSAL_KEYS, "refusal")
      )
    end

    def check_name(name, id)
      unless name.start_with?(NAME_PREFIX)
        raise ArgumentError, "#{id} name #{name.inspect} lacks the #{NAME_PREFIX.inspect} prefix"
      end

      given = name[NAME_PREFIX.length..]
      if given.empty?
        raise ArgumentError, "#{id} name #{name.inspect} lacks a non-empty given name"
      end
      return if given.match?(GIVEN_NAME)

      raise ArgumentError, "#{id} given name #{given.inspect} has characters outside A-Z"
    end

    def check_dates(id, dob, deceased, visits)
      return if deceased.nil?
      raise ArgumentError, "#{id} deceased #{deceased} is before dob #{dob}" if deceased < dob

      late = visits.find { |visit| visit["date"] > deceased }
      return if late.nil?

      raise ArgumentError, "#{id} visit #{late["key"]} date is after deceased #{deceased}"
    end

    def build_visits(list, id)
      visits = copy_rows(list, id, "visits").map { |visit|
        reject_unknown_keys(visit, VISIT_KEYS, "#{id} visit")
        key = visit["key"]
        raise ArgumentError, "#{id} visit is missing a key" if key.nil? || key.to_s.empty?
        unless SERVICE_CATEGORIES.include?(visit["service_category"])
          raise ArgumentError, "#{id} visit #{key} service category #{visit["service_category"].inspect} is not A or H"
        end

        check_clinic(visit, id, key)
        visit["date"] = date_of(visit["date"], id, "visit #{key} date")
        visit.freeze
      }.freeze
      %w[key date].each do |field|
        shared = visits.map { |visit| visit[field] }.tally.find { |_value, count| count > 1 }
        raise ArgumentError, "#{id} visits share #{field} #{shared.first}" if shared
      end
      visits
    end

    # Absent key or nil stays absent. Present rows are copied, checked, and frozen.
    def facts(raw, key, id, visits)
      return nil if !raw.key?(key) || raw[key].nil?

      copy_rows(raw[key], id, key).map { |row|
        check_fact(key, row, id, visits)
        row.freeze
      }.freeze
    end

    # dentals and exams: absent or nil is an empty list. Present rows are
    # copied, checked, and frozen.
    def coded_rows(raw, key, id, visits, allowed, pattern, kind)
      return [].freeze if !raw.key?(key) || raw[key].nil?

      visit_keys = visits.map { |visit| visit["key"] }
      copy_rows(raw[key], id, key).map { |row|
        reject_unknown_keys(row, allowed, "#{id} #{kind}")
        code = row["code"]
        raise ArgumentError, "#{id} #{kind} is missing a code" if code.nil?
        unless code.is_a?(String) && code.match?(pattern)
          raise ArgumentError, "#{id} #{kind} code #{code.inspect} is not a #{kind} code"
        end
        unless visit_keys.include?(row["visit"])
          raise ArgumentError, "#{id} #{kind} references missing visit #{row["visit"].inspect}"
        end

        row.freeze
      }.freeze
    end

    # immunizations: absent or nil is an empty list. A row is a CVX code and
    # the visit it was given at.
    def immunization_rows(raw, id, visits)
      return [].freeze if !raw.key?("immunizations") || raw["immunizations"].nil?

      visit_keys = visits.map { |visit| visit["key"] }
      copy_rows(raw["immunizations"], id, "immunizations").map { |row|
        reject_unknown_keys(row, IMMUNIZATION_KEYS, "#{id} immunization")
        check_cvx(row, id, "immunization")
        unless visit_keys.include?(row["visit"])
          raise ArgumentError, "#{id} immunization references missing visit #{row["visit"].inspect}"
        end

        row.freeze
      }.freeze
    end

    # contraindications and refusals: absent or nil is an empty list. A row
    # is a CVX code, a reason and a date that is not before dob.
    def dated_rows(raw, key, id, dob, allowed, kind)
      return [].freeze if !raw.key?(key) || raw[key].nil?

      copy_rows(raw[key], id, key).map { |row|
        reject_unknown_keys(row, allowed, "#{id} #{kind}")
        check_cvx(row, id, kind)
        check_dated_reason(row, id, kind)
        unless row["date"].is_a?(Date)
          raise ArgumentError, "#{id} #{kind} date #{row["date"].inspect} is not a date"
        end
        if row["date"] < dob
          raise ArgumentError, "#{id} #{kind} date #{row["date"]} is before dob #{dob}"
        end

        row.freeze
      }.freeze
    end

    def check_cvx(row, id, kind)
      cvx = row["cvx"]
      raise ArgumentError, "#{id} #{kind} is missing a cvx" if cvx.nil?
      return if cvx.is_a?(String) && cvx.match?(CVX_CODE)

      raise ArgumentError, "#{id} #{kind} cvx #{cvx.inspect} is not a CVX code"
    end

    def check_dated_reason(row, id, kind)
      reason = row["reason"]
      raise ArgumentError, "#{id} #{kind} is missing a reason" if reason.nil?
      unless reason.is_a?(String) && !reason.strip.empty?
        raise ArgumentError, "#{id} #{kind} reason #{reason.inspect} is not a reason name"
      end
      return unless kind == "refusal" && !REFUSAL_REASONS.include?(reason)

      raise ArgumentError, "#{id} refusal reason #{reason.inspect} is not one of #{REFUSAL_REASONS.join(" ")}"
    end

    def check_fact(key, row, id, visits)
      visit_keys = visits.map { |visit| visit["key"] }
      case key
      when "povs"
        reject_unknown_keys(row, POV_KEYS, "#{id} POV")
        check_code(row, id, "POV")
        check_snomed(row, id)
        unless visit_keys.include?(row["visit"])
          raise ArgumentError, "#{id} POV references missing visit #{row["visit"].inspect}"
        end
      when "problems"
        reject_unknown_keys(row, PROBLEM_KEYS, "#{id} problem")
        check_code(row, id, "problem")
        check_snomed(row, id)
        unless PROBLEM_STATUSES.include?(row["status"])
          raise ArgumentError, "#{id} problem status #{row["status"].inspect} is not active or inactive"
        end
        row["entered"] = date_of(row["entered"], id, "problem entered")
        row["onset"] = date_of(row["onset"], id, "problem onset") if row.key?("onset")
      when "labs"
        reject_unknown_keys(row, LAB_KEYS, "#{id} lab")
        check_lab(row, id, visits)
      else
        check_vital(row, id, visit_keys)
      end
    end

    # Absent stays absent. A present value must be a SNOMED CT concept id.
    def check_snomed(row, id)
      return unless row.key?("snomed_ct")

      value = row["snomed_ct"]
      return if value.is_a?(String) && value.match?(SNOMED_CT)

      raise ArgumentError, "#{id} snomed_ct #{value.inspect} is not a SNOMED CT concept"
    end

    def check_code(row, id, kind)
      code = row["code"]
      raise ArgumentError, "#{id} #{kind} is missing a code" if code.nil? || code.to_s.strip.empty?
      return if code.is_a?(String) && code.match?(ICD_CODE)

      raise ArgumentError, "#{id} #{kind} code #{code.inspect} is not a diagnosis code"
    end

    # Resulted stays the written string. The visit check compares that
    # string's YYYY-MM-DD to the visit date and does not shift it to UTC.
    def check_lab(row, id, visits)
      loinc = row["loinc"]
      raise ArgumentError, "#{id} lab is missing a LOINC" if loinc.nil? || loinc.to_s.strip.empty?
      unless loinc.is_a?(String) && loinc.match?(LOINC)
        raise ArgumentError, "#{id} lab loinc #{loinc.inspect} is not a LOINC code"
      end
      if row.key?("value") && !row["value"].nil?
        unless row["value"].is_a?(Numeric)
          raise ArgumentError, "#{id} lab value #{row["value"].inspect} is not numeric"
        end

        check_finite_non_negative(row["value"], id, "lab value")
      end

      unit = row["unit"]
      raise ArgumentError, "#{id} lab is missing unit" if unit.nil?
      unless unit.is_a?(String) && LAB_UNITS.include?(unit)
        raise ArgumentError, "#{id} lab unit #{unit.inspect} is not % or mmol/mol"
      end
      if row["resulted"].nil? || row["resulted"].to_s.strip.empty?
        raise ArgumentError, "#{id} lab is missing resulted"
      end

      row["resulted"] = time_of(row["resulted"], id, "lab resulted")
      check_lab_visit(row, id, visits)
    end

    # Absent visit is "lab has no visit". A key that is not one of the
    # patient's visits is "references missing visit". The resulted calendar
    # day is the YYYY-MM-DD prefix of the stored string.
    def check_lab_visit(row, id, visits)
      visit_key = row["visit"]
      if !row.key?("visit") || visit_key.nil? || visit_key.to_s.empty?
        raise ArgumentError, "#{id} lab has no visit"
      end

      visit = visits.find { |item| item["key"] == visit_key }
      if visit.nil?
        raise ArgumentError, "#{id} lab references missing visit #{visit_key.inspect}"
      end

      written = row["resulted"].to_s[/\A\d{4}-\d{2}-\d{2}/]
      visit_date = visit["date"].iso8601
      return if written == visit_date

      raise ArgumentError, "#{id} lab visit #{visit_key} resulted #{written} is not visit date #{visit_date}"
    end

    def check_vital(row, id, visit_keys)
      type = row["type"].to_s
      raise ArgumentError, "#{id} has unknown vital type #{row["type"].inspect}" unless VITAL_TYPES.include?(type)

      allowed = type == "BP" ? BP_VITAL_KEYS : PHQ9_VITAL_KEYS
      reject_unknown_keys(row, allowed, "#{id} #{type} vital")
      if type == "BP"
        missing = %w[systolic diastolic].reject { |part| row[part].is_a?(Integer) }
        raise ArgumentError, "#{id} BP vital lacks integer #{missing.join(" and ")}" if missing.any?

        %w[systolic diastolic].each { |part| check_finite_non_negative(row[part], id, "BP vital #{part}") }
      else
        score = row["score"]
        unless score.is_a?(Numeric)
          raise ArgumentError, "#{id} PHQ9 vital score #{score.inspect} is not numeric"
        end

        check_finite_non_negative(score, id, "PHQ9 vital score")
      end
      unless visit_keys.include?(row["visit"])
        raise ArgumentError, "#{id} vital references missing visit #{row["visit"].inspect}"
      end
    end

    def check_finite_non_negative(value, id, field)
      return if value.finite? && !value.negative?

      why = value.finite? ? "negative" : "not finite"
      raise ArgumentError, "#{id} #{field} #{value.inspect} is #{why}"
    end

    def check_clinic(visit, id, key)
      clinic = visit["clinic"]
      raise ArgumentError, "#{id} visit #{key} is missing clinic" if clinic.nil?
      return if clinic.is_a?(String) && clinic.match?(CLINIC)

      raise ArgumentError, "#{id} visit #{key} clinic #{clinic.inspect} is not a clinic code"
    end

    def string_matching(value, pattern, id, field)
      return value.freeze if value.is_a?(String) && value.match?(pattern)

      raise ArgumentError, "#{id} #{field} #{value.inspect} is not a valid #{field}"
    end

    def string_list(list, id)
      return nil if list.nil?
      raise ArgumentError, "#{id} cohorts is not a list" unless list.is_a?(Array)

      list.map { |item|
        unless item.is_a?(String) && COHORTS.include?(item)
          raise ArgumentError, "#{id} cohort #{item.inspect} is not an allowed cohort"
        end

        item.freeze
      }.freeze
    end

    def require_lists(raw, id)
      LIST_KEYS.each do |key|
        value = raw[key]
        next if value.nil?

        raise ArgumentError, "#{id} #{key} is not a list" unless value.is_a?(Array)
      end
    end

    def reject_unknown_keys(record, allowed, owner)
      unknown = record.keys.map(&:to_s) - allowed
      raise ArgumentError, "#{owner} has unknown key #{unknown.first.inspect}" if unknown.any?
    end

    def copy_rows(list, id, kind)
      raise ArgumentError, "#{id} #{kind} is not a list" unless list.is_a?(Array)

      list.map { |item|
        raise ArgumentError, "#{id} #{kind} is not a record" unless item.is_a?(Hash)

        item.each_with_object({}) { |(field, value), copy| copy[field.to_s] = value }
      }
    end

    def date_of(value, id, what)
      return value if value.is_a?(Date)

      Date.iso8601(value.to_s)
    rescue ArgumentError
      raise ArgumentError, "#{id} has unparseable #{what}: #{value.inspect}"
    end

    # Result timestamps stay the string that was written, offset included.
    # safe_load permits Date and rejects Time, so a resulted value arrives as text.
    # DateTime rejects an impossible calendar day. The written digits must still
    # equal the parsed civil time, so 24:00 and second 60 are not normalised.
    def time_of(value, id, what)
      match = value.is_a?(String) ? RESULTED.match(value) : nil
      unless match
        raise ArgumentError, "#{id} #{what} #{value.inspect} lacks a UTC offset"
      end

      begin
        parsed = DateTime.iso8601(value)
      rescue ArgumentError
        raise ArgumentError, "#{id} has unparseable #{what}: #{value.inspect}"
      end
      written = match.captures.map(&:to_i)
      civil = [ parsed.year, parsed.month, parsed.day, parsed.hour, parsed.min, parsed.sec ]
      unless civil == written
        raise ArgumentError, "#{id} has unparseable #{what}: #{value.inspect}"
      end

      value
    end

    # sha256 of the parsed document, not of the objects built from it.
    # Keys are sorted so YAML key order does not change the digest.
    def content_hash_of(data)
      "sha256:#{Digest::SHA256.hexdigest(JSON.generate(canon_value(data)))}"
    end

    def canon_value(value)
      case value
      when Hash then canon_hash(value)
      when Array then value.map { |element| canon_value(element) }
      when Date then value.iso8601
      else value
      end
    end

    def canon_hash(value)
      value.to_h { |key, child| [ key.to_s, canon_value(child) ] }.sort.to_h
    end
  end
end
