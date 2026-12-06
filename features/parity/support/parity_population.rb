# frozen_string_literal: true

require "date"
require "time"
require "yaml"

module ParityHarness
  # Synthetic parity population (rook#144). A missing fact stays missing:
  # nothing here fills one in, and a bad row names the patient.
  class ParityPopulation
    DEFAULT_PATH = File.expand_path("../population/population.yml", __dir__).freeze
    NAME_PREFIX = "ZZROOKPARITY,"
    COMMUNITY_PREFIX = "ZZROOKPARITY "
    REQUIRED_KEYS = %w[parity_id name sex dob beneficiary community visits].freeze
    SEXES = %w[F M].freeze
    SERVICE_CATEGORIES = %w[A H].freeze
    VITAL_TYPES = %w[BP PHQ9].freeze
    PROBLEM_STATUSES = %w[active inactive].freeze

    Patient = Data.define(
      :parity_id, :name, :sex, :dob, :beneficiary, :community, :cohorts,
      :visits, :povs, :problems, :labs, :vitals, :deceased
    )
    attr_reader :period, :patients, :communities, :gpra_communities

    def self.load(path = DEFAULT_PATH)
      data = YAML.safe_load_file(path, permitted_classes: [ Date ])
      raise ArgumentError, "population #{path} did not contain a document" unless data.is_a?(Hash)
      new(data)
    end

    def initialize(data)
      @period = period_from(data)
      @communities, @gpra_communities = communities_from(data)
      @patients = patients_from(data)
      freeze
    end

    def parity_ids = patients.map(&:parity_id)

    private

    def period_from(data)
      period = data["period"]
      raise ArgumentError, "population is missing period" unless period.is_a?(Hash)
      date_of(period["start"], "population", "period start")..date_of(period["end"], "population", "period end")
    end
    def communities_from(data)
      rows = data["communities"]
      raise ArgumentError, "population is missing communities" unless rows.is_a?(Array)
      names = []
      gpra = []
      rows.each do |raw|
        raise ArgumentError, "a community is not a record" unless raw.is_a?(Hash)
        name = raw["name"].to_s
        unless name.start_with?(COMMUNITY_PREFIX)
          raise ArgumentError, "community #{name.inspect} lacks the #{COMMUNITY_PREFIX.inspect} prefix"
        end
        names << name.freeze
        gpra << name if raw["gpra_taxonomy"] == true
      end
      [ names.freeze, gpra.freeze ]
    end
    def patients_from(data)
      rows = data["patients"]
      raise ArgumentError, "population is missing patients" unless rows.is_a?(Array)
      seen = {}
      rows.each_with_index.map { |raw, index|
        id = raw.is_a?(Hash) ? (raw["parity_id"] || raw["name"] || "patient #{index + 1}") : "patient #{index + 1}"
        REQUIRED_KEYS.each do |key|
          raise ArgumentError, "#{id} is missing required key #{key}" unless raw.is_a?(Hash) && !raw[key].nil?
        end
        patient = build_patient(raw, id)
        raise ArgumentError, "#{patient.parity_id} repeats a parity id" if seen[patient.parity_id]
        seen[patient.parity_id] = true
        patient
      }.freeze
    end
    def build_patient(raw, id)
      name = raw["name"].to_s.freeze
      sex = raw["sex"].to_s.freeze
      community = raw["community"].to_s.freeze
      raise ArgumentError, "#{id} name #{name.inspect} lacks the #{NAME_PREFIX.inspect} prefix" unless name.start_with?(NAME_PREFIX)
      raise ArgumentError, "#{id} sex #{sex.inspect} is not F or M" unless SEXES.include?(sex)
      raise ArgumentError, "#{id} community #{community.inspect} lacks the #{COMMUNITY_PREFIX.inspect} prefix" unless community.start_with?(COMMUNITY_PREFIX)
      raise ArgumentError, "#{id} community #{community.inspect} is not in communities" unless @communities.include?(community)
      visits = build_visits(raw["visits"], id)
      keys = visits.map { |visit| visit["key"] }
      Patient.new(
        parity_id: raw["parity_id"].to_s.freeze, name: name, sex: sex,
        dob: date_of(raw["dob"], id, "dob"), beneficiary: raw["beneficiary"].to_s.freeze,
        community: community, cohorts: string_list(raw["cohorts"], id, "cohorts"), visits: visits,
        povs: facts(raw, "povs", id, keys), problems: facts(raw, "problems", id, keys),
        labs: facts(raw, "labs", id, keys), vitals: facts(raw, "vitals", id, keys),
        deceased: (date_of(raw["deceased"], id, "deceased") if raw.key?("deceased") && !raw["deceased"].nil?)
      )
    end
    def build_visits(list, id)
      visits = copy_rows(list, id, "visits").map { |visit|
        key = visit["key"]
        raise ArgumentError, "#{id} visit is missing a key" if key.nil? || key.to_s.empty?
        raise ArgumentError, "#{id} visit #{key} service category #{visit["service_category"].inspect} is not A or H" unless SERVICE_CATEGORIES.include?(visit["service_category"])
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
    def facts(raw, key, id, visit_keys)
      return nil if !raw.key?(key) || raw[key].nil?
      copy_rows(raw[key], id, key).map { |row|
        check_fact(key, row, id, visit_keys)
        row.freeze
      }.freeze
    end
    def check_fact(key, row, id, visit_keys)
      case key
      when "povs"
        raise ArgumentError, "#{id} POV is missing a code" if row["code"].to_s.strip.empty?
        raise ArgumentError, "#{id} POV references missing visit #{row["visit"].inspect}" unless visit_keys.include?(row["visit"])
      when "problems"
        raise ArgumentError, "#{id} problem is missing a code" if row["code"].to_s.strip.empty?
        raise ArgumentError, "#{id} problem status #{row["status"].inspect} is not active or inactive" unless PROBLEM_STATUSES.include?(row["status"])
        row["entered"] = date_of(row["entered"], id, "problem entered")
        row["onset"] = date_of(row["onset"], id, "problem onset") if row.key?("onset")
      when "labs"
        raise ArgumentError, "#{id} lab is missing a LOINC" if row["loinc"].to_s.strip.empty?
        raise ArgumentError, "#{id} lab is missing resulted" if row["resulted"].nil? || row["resulted"].to_s.strip.empty?
        row["resulted"] = time_of(row["resulted"], id, "lab resulted")
      else
        type = row["type"].to_s
        raise ArgumentError, "#{id} has unknown vital type #{row["type"].inspect}" unless VITAL_TYPES.include?(type)
        if type == "BP"
          missing = %w[systolic diastolic].reject { |part| row[part].is_a?(Integer) }
          raise ArgumentError, "#{id} BP vital lacks integer #{missing.join(" and ")}" if missing.any?
        elsif !row["score"].is_a?(Numeric)
          raise ArgumentError, "#{id} PHQ9 vital score #{row["score"].inspect} is not numeric"
        end
        raise ArgumentError, "#{id} vital references missing visit #{row["visit"].inspect}" unless visit_keys.include?(row["visit"])
      end
    end
    def string_list(list, id, kind)
      return nil if list.nil?
      raise ArgumentError, "#{id} #{kind} is not a list" unless list.is_a?(Array)
      list.map { |item| item.to_s.freeze }.freeze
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

    # Result timestamps stay strings. safe_load permits Date and rejects Time.
    def time_of(value, id, what)
      text = value.is_a?(Date) || value.is_a?(Time) ? value.iso8601 : value.to_s
      Time.iso8601(text) unless value.is_a?(Date)
      text
    rescue ArgumentError
      raise ArgumentError, "#{id} has unparseable #{what}: #{value.inspect}"
    end
  end
end
