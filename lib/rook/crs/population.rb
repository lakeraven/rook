# frozen_string_literal: true

require "date"

require "rook/crs/terminology"

module Rook
  module Crs
    # Builds CRS-faithful patient records from ingest-seam FHIR resources
    # (hashes, per docs/measures/fhir-mapping.md) and answers the population
    # questions the measures ask. Targets CRS 26.0; encoded from the v25
    # evidence. The 26.0 text delta changes no encoded rule (see the dossiers'
    # CRS 26.0 delta). M evidence is still v25.1 (superseded). Semantics carry dossier citations
    # (docs/measures/); anything spec-silent is flagged there, not decided
    # silently here.
    class Population
      def initialize(resources)
        @records = build_records(resources)
      end

      def patients
        @records.values
      end

      def record(patient_id)
        @records.fetch(patient_id.to_s)
      end

      private

      def build_records(resources)
        by_type = resources.group_by { |r| r["resourceType"] }
        records = (by_type["Patient"] || []).to_h do |p|
          [ p.fetch("id").to_s, PatientRecord.new(p) ]
        end
        {
          "Encounter" => :add_encounter, "Condition" => :add_condition,
          "Observation" => :add_observation, "Procedure" => :add_procedure
        }.each do |type, adder|
          (by_type[type] || []).each do |resource|
            id = subject_id(resource)
            records[id]&.public_send(adder, resource)
          end
        end
        records
      end

      def subject_id(resource)
        (resource.dig("subject", "reference") || resource.dig("beneficiary", "reference"))
          .to_s.split("/").last.to_s
      end
    end

    # One patient's CRS-relevant facts plus the derived population/measure
    # predicates. Date handling: FHIR date/dateTime strings compared as Date.
    class PatientRecord
      attr_reader :id, :encounters, :conditions, :observations, :procedures

      def initialize(patient)
        @patient = patient
        @id = patient.fetch("id").to_s
        @encounters = []
        @conditions = []
        @observations = []
        @procedures = []
      end

      # Cancelled / entered-in-error visits never count (CRS does not count
      # cancelled visits; mapping requires real visits only).
      def add_encounter(r)
        @encounters << r unless %w[cancelled entered-in-error].include?(r["status"])
      end
      def add_condition(r) = @conditions << r
      def add_observation(r) = @observations << r
      def add_procedure(r) = @procedures << r

      # -- Registration facts -------------------------------------------------

      # name must be an Array, or this is nil. Only Hash entries count. Prefer
      # the first with use "official", otherwise the first Hash entry. Use
      # text, stripped, when it is non-empty; otherwise stripped family and
      # given parts as "FAMILY,GIVEN1 GIVEN2", or whichever side is present.
      # Nil when nothing usable. Never raises.
      def name
        entry = chosen_name_entry
        return nil unless entry

        text = present_string(entry["text"])
        return text if text

        join_name(present_string(entry["family"]), given_names(entry))
      end

      # A FHIR date or dateTime with at least a full day: YYYY-MM-DD, optionally
      # followed by Thh:mm:ss[.fff](Z|+hh:mm|-hh:mm). Nothing looser is a date.
      FHIR_DATE = /\A(\d{4}-\d{2}-\d{2})
        (?:T(?:[01]\d|2[0-3]):[0-5]\d:(?:[0-5]\d|60)(?:\.\d+)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d))?\z/x

      # The Date of a FHIR date/dateTime string, or nil when +value+ is not
      # one (not a String, partial, or not a real calendar day).
      def self.parse_fhir_date(value)
        match = FHIR_DATE.match(value) if value.is_a?(String)
        return nil unless match

        Date.iso8601(match[1])
      rescue Date::Error
        nil
      end

      def birth_date
        strict_date(@patient["birthDate"])
      end

      # Calendar age as of +date+. Controlling High Blood Pressure uses this
      # as of the end of the Report Period (§2.6.2.5 "Age"). Depression
      # Screening ages at the period start via #crs_age_on.
      def age_on(date)
        years = date.year - birth_date.year
        years -= 1 if date < birth_date.next_year(years)
        years
      end

      # CRS age as of +date+: whole days from the date of birth to +date+,
      # integer-divided by 365.25 ($$AGE^AUPNPAT3). M `\` truncates toward
      # zero; Ruby integer `/` floors, so a negative span divides the
      # absolute value. Exact integer form is that truncation of
      # days * 4 / 1461, days = (date - birth_date).to_i.
      def crs_age_on(date)
        days = (date - birth_date).to_i
        scaled = days * 4
        sign = scaled.negative? ? -1 : 1
        sign * (scaled.abs / 1461)
      end

      # Alive on the last day of the Report Period (populations.md).
      def alive_on?(date)
        deceased = @patient["deceasedDateTime"]
        return false if @patient["deceasedBoolean"] == true
        deceased.nil? || strict_date(deceased) > date
      end

      def beneficiary_class
        ext(Terminology::IHS_BENEFICIARY_EXT)&.dig("valueCode")
      end

      def gpra_community?
        ext(Terminology::GPRA_COMMUNITY_EXT)&.dig("valueBoolean") == true
      end

      # Name CRS 26.0 §1.2.1 excludes from every denominator, compared in
      # #strict_name form.
      DEMO_PATIENT_NAME = "DEMO,PATIENT"

      # DEMO status for the §1.2.1 exclusion (populations.md), read as of
      # +as_of+, the end of the report period (a required Date; Date.today is
      # never consulted, so a run gives the same answer on any day):
      # - :demo when the names read DEMO from one clear name
      #   (#name_demo_status; wins over the flag), or the DPST flag is exactly
      #   one Hash entry with valueBoolean true and no other value[x];
      # - :not_demo when that single flag entry has valueBoolean false and the
      #   name side is :ordinary;
      # - :unreadable otherwise: extension not an Array, flag absent, repeated or
      #   carrying another value[x], valueBoolean not a real boolean, or a name
      #   side that is :unreadable. Never raises on malformed data.
      def demo_status(as_of)
        name_status = name_demo_status(as_of)
        return :demo if name_status == :demo

        flag = demo_flag
        return :demo if flag == true
        return :not_demo if flag == false && name_status == :ordinary

        :unreadable
      end

      def demo?(as_of) = demo_status(as_of) == :demo

      # -- Population bases (populations.md; spec §1.2.2–1.2.3) --------------

      # User Population (National GPRA): seen at least once in the three
      # years prior to period end via an ambulatory / hospitalization /
      # telemedicine visit; alive at period end; AI/AN (Beneficiary 01);
      # GPRA community residency.
      def user_population?(period)
        window = (period.end << 36)..period.end
        qualifying = encounters.any? do |e|
          klass = e.dig("class", "code")
          date = encounter_date(e)
          QUALIFYING_CLASSES.include?(klass) && date && window.cover?(date)
        end
        qualifying && alive_on?(period.end) && beneficiary_class == "01" && gpra_community?
      end

      # -- Visits -------------------------------------------------------------

      QUALIFYING_CLASSES = %w[AMB SS OBSENC IMP VR].freeze

      def qualifying_visit_dates
        encounters.filter_map do |e|
          encounter_date(e) if QUALIFYING_CLASSES.include?(e.dig("class", "code"))
        end
      end

      # "At least two visits during the Report Period" (§2.1.2.3) on the
      # User Population base — any qualifying service category, not
      # ambulatory-only.
      def visits_during(period)
        qualifying_visit_dates.count { |d| period.cover?(d) }
      end

      # -- Diagnosis facts ----------------------------------------------------

      def povs
        conditions.select { |c| condition_category(c) == "encounter-diagnosis" }
      end

      def problem_list
        conditions.select { |c| condition_category(c) == "problem-list-item" }
      end

      # First DM POV or Problem List entry date (§2.1.2.5: "First DM Purpose
      # of Visit recorded in the V POV file or Problem List Entry where the
      # status is not Deleted with Date of Onset or Date Entered prior to the
      # Report Period"). Deleted PL entries are absent by mapping; Inactive
      # DM PL entries still count (the DM rule excludes only Deleted).
      def first_diabetes_evidence_date
        dates = povs.select { |c| coded?(c, :diabetes_code?) }.filter_map { |c| condition_date(c) }
        # Problem List date rule (M-verified, PLTAXNDR^BGPXDU): when a Date
        # of Onset exists it ALONE governs; Date Entered applies only when
        # onset is absent — not min(), not entered-first.
        dates += problem_list.select { |c| coded?(c, :diabetes_code?) }
                             .filter_map { |c| problem_list_date(c) }
        dates.min
      end

      def diabetes_problem_list_entry?
        problem_list.any? { |c| coded?(c, :diabetes_code?) }
      end

      # Distinct dates of visits carrying a DM POV, ever ("two DM-related
      # visits ever", §2.1.2.3).
      def diabetes_pov_visit_dates
        povs.select { |c| coded?(c, :diabetes_code?) }.filter_map { |c| condition_date(c) }.uniq
      end

      # Hypertension diagnosis within the window (period + year prior):
      # POV, or Problem List entry with clinicalStatus not inactive
      # (§2.6.2.5 — "status is not Inactive or Deleted").
      def hypertension_dx_in?(window)
        pov_hit = povs.any? do |c|
          coded?(c, :hypertension_code?) && (d = condition_date(c)) && window.cover?(d)
        end
        pl_hit = problem_list.any? do |c|
          coded?(c, :hypertension_code?) &&
            c.dig("clinicalStatus", "coding", 0, "code") != "inactive" &&
            (d = problem_list_date(c)) && window.cover?(d)
        end
        pov_hit || pl_hit
      end

      # ESRD ever (§2.6.2.5) — trio scope: diagnosis set; CPT/procedure ESRD
      # evidence arrives with the full taxonomy (#83).
      def esrd_ever?
        conditions.any? { |c| coded?(c, :esrd_code?) }
      end

      def currently_pregnant_during?(period)
        observations.any? do |o|
          obs_code(o) == [ Terminology::LOINC, Terminology::PREGNANCY_STATUS_LOINC ] &&
            value_coding(o) == [ Terminology::SNOMED, Terminology::PREGNANT_SNOMED ] &&
            (d = obs_date(o)) && period.cover?(d)
        end
      end

      # -- A1c selection (§2.1.2.5; M-verified HGBA1C^BGPXD2) -----------------

      # Most recent RESULTED A1c candidate in the period, across lab results
      # (ordered by result date-time, falling back to visit date-time) and
      # CPT band evidence. Unresulted tests are skipped in selection (they
      # only mark "documented"), which yields same-day resulted-beats-
      # unresulted. Returns nil when no resulted candidate exists.
      A1cCandidate = Struct.new(:date, :value, :cpt, keyword_init: true)

      def latest_a1c(period)
        a1c_candidates(period).select { |c| c.value || c.cpt }.max_by(&:date)
      end

      # Any A1c evidence in the period, resulted or not ("documented").
      def a1c_documented?(period)
        !a1c_candidates(period).empty?
      end

      # -- Blood pressure (§2.6.2.5) ------------------------------------------

      # Readings on the LAST date with a BP documented in the period; the
      # same-day rule ("first look for a blood pressure less than 140/90 on
      # that day") is applied by the measure over this set.
      # §2.6.2.5 BP exclusions: readings taken in hospital-side service
      # categories or excluded clinics (ER among them) never qualify.
      BP_EXCLUDED_CLASSES = %w[IMP SS OBSENC].freeze
      BP_EXCLUDED_CLINICS = %w[23 30 44 79 C1 D4].freeze

      def last_day_bps(period)
        readings = observations.filter_map do |o|
          next unless obs_code(o) == [ Terminology::LOINC, "85354-9" ]
          next if bp_excluded_setting?(o)
          date = obs_date(o)
          next unless date && period.cover?(date)
          systolic = component_value(o, "8480-6")
          diastolic = component_value(o, "8462-4")
          { date: date, systolic: systolic, diastolic: diastolic }
        end
        last = readings.map { |r| r[:date] }.max
        readings.select { |r| r[:date] == last }
      end

      def bp_excluded_setting?(observation)
        ref = observation.dig("encounter", "reference").to_s.split("/").last
        encounter = encounters.find { |e| e["id"] == ref }
        return false unless encounter

        BP_EXCLUDED_CLASSES.include?(encounter.dig("class", "code")) ||
          BP_EXCLUDED_CLINICS.include?(ihs_clinic_code(encounter))
      end

      # -- Depression screening evidence (§2.5.4.5) ---------------------------

      def depression_screened?(period)
        screened_by_measurement?(period) || screened_by_bh_exam?(period) ||
          screened_by_pov?(period) || screened_by_cpt?(period) ||
          screened_by_bhs_problem?(period)
      end

      # Mood disorder: at least two visits during the period with a mood
      # disorder POV (distinct visit dates).
      def mood_disorder_visits(period)
        povs.select { |c| coded?(c, :mood_disorder_code?) }
            .filter_map { |c| condition_date(c) }
            .select { |d| period.cover?(d) }
            .uniq.size
      end

      private

      # First Coding in clinic-code-system order across every +type+ concept.
      # A coding in another system is not a clinic. A non-array +type+, or a
      # non-hash concept or coding, contributes nothing and does not raise.
      def ihs_clinic_code(encounter)
        concepts = encounter["type"]
        return nil unless concepts.is_a?(Array)

        concepts.each do |concept|
          coding = first_ihs_clinic_coding(concept)
          return coding["code"] if coding
        end
        nil
      end

      def first_ihs_clinic_coding(concept)
        return nil unless concept.is_a?(Hash)

        coding = concept["coding"]
        return nil unless coding.is_a?(Array)

        coding.find do |entry|
          entry.is_a?(Hash) && entry["system"] == Terminology::CLINIC_CODE_SYSTEM
        end
      end

      # The single DPST flag's valueBoolean (true/false), or nil when the flag
      # cannot be read: extension not an Array, zero or several Hash entries
      # with the DPST url, a value that is not a real boolean, or the entry also
      # carrying any other value[x] key or any key starting with "_value" (a
      # primitive extension on the value). Every String key and every String
      # value of that entry must be readable (#readable_string); one that is
      # not makes the flag unreadable. Encodings are checked before any
      # comparison, so nothing here raises.
      def demo_flag
        extensions = @patient["extension"]
        return nil unless extensions.is_a?(Array)

        entries = extensions.select do |entry|
          entry.is_a?(Hash) && entry["url"] == Terminology::DEMO_PATIENT_EXT
        end
        return nil unless entries.size == 1

        entry = entries.first
        return nil unless entry.all? { |key, value| demo_flag_pair_readable?(key, value) }

        value = entry["valueBoolean"]
        [ true, false ].include?(value) ? value : nil
      end

      # One key/value pair of the DPST flag entry is readable when a String key
      # is readable and neither starts with "_value" nor is a value[x] other
      # than valueBoolean, and a String value is readable.
      def demo_flag_pair_readable?(key, value)
        return false if value.is_a?(String) && readable_string(value).nil?
        return true unless key.is_a?(String)

        utf8 = readable_string(key)
        return false if utf8.nil?

        !(utf8.start_with?("_value") || (utf8.start_with?("value") && utf8 != "valueBoolean"))
      end

      # +value+ in UTF-8 when it can be read without doubt: a UTF-8 String that
      # is valid UTF-8, or a String in another ASCII-compatible encoding that
      # holds only ASCII. Nil otherwise (invalid UTF-8, UTF-16/UTF-32 or any
      # other wide encoding, non-ASCII bytes in a non-UTF-8 encoding), and nil
      # for anything that is not a String. Callers check this before any regex
      # match or comparison, so a bad encoding never raises.
      def readable_string(value)
        return nil unless value.is_a?(String)

        if value.encoding == Encoding::UTF_8
          value.valid_encoding? ? value : nil
        elsif value.encoding.ascii_compatible? && value.ascii_only?
          value.dup.force_encoding(Encoding::UTF_8)
        end
      end

      # The DEMO name rule over Patient.name, as of +as_of+ (the end of the
      # report period). "Any doubt reads unreadable; DEMO is decided only from
      # one clear name." Array order never decides.
      # - :unreadable when name is not an Array, any entry is malformed
      #   (#malformed_name_entry?), or two or more entries are official
      #   (current or not);
      # - :demo when the deciding entries (#deciding_name_entries) are at least
      #   one, and every candidate each of them gives (#name_candidates) is, in
      #   strict form (#strict_name), exactly DEMO,PATIENT, with each entry
      #   giving at least one;
      # - otherwise :unreadable when no entry gives a candidate, any candidate
      #   anywhere is strictly DEMO,PATIENT (it did not make the patient DEMO),
      #   or any candidate loosely reads DEMO PATIENT (#loose_demo_name?). How
      #   CRS matches the name is unverified, so these fail closed;
      # - :ordinary otherwise.
      # prefix and suffix are ignored entirely. Never raises.
      def name_demo_status(as_of)
        entries = @patient["name"]
        return :unreadable unless entries.is_a?(Array)
        return :unreadable if entries.any? { |entry| malformed_name_entry?(entry) }
        return :unreadable if entries.count { |entry| entry["use"] == "official" } > 1

        return :demo if deciding_entries_read_demo?(deciding_name_entries(entries, as_of))

        candidates = entries.flat_map { |entry| name_candidates(entry) }
        return :unreadable if candidates.empty?
        return :unreadable if candidates.any? { |strict, raw| strict == DEMO_PATIENT_NAME || loose_demo_name?(raw) }

        :ordinary
      end

      # The entries that may decide DEMO, current at +as_of+
      # (#current_name_entry?). When exactly one entry is official it alone
      # may decide (nothing, when it is not current). When none is official,
      # every current entry whose use is absent or "usual" decides together.
      # Expects well-formed entries with at most one official.
      def deciding_name_entries(entries, as_of)
        official = entries.select { |entry| entry["use"] == "official" }
        pool = official.empty? ? entries.select { |entry| [ nil, "usual" ].include?(entry["use"]) } : official
        pool.select { |entry| current_name_entry?(entry, as_of) }
      end

      # True when there is at least one deciding entry and every one of them
      # gives candidates that are all strictly DEMO,PATIENT and each allowed to
      # decide (#name_candidates: a parts candidate with a comma inside a part
      # is not). An entry whose text and parts disagree, or that gives no
      # candidate, does not read DEMO.
      def deciding_entries_read_demo?(deciders)
        return false if deciders.empty?

        deciders.all? do |entry|
          candidates = name_candidates(entry)
          candidates && !candidates.empty? &&
            candidates.all? { |strict, _, decides| decides && strict == DEMO_PATIENT_NAME }
        end
      end

      # A use is absent, or a readable String (#readable_string) of lower-case
      # ASCII letters ("official", "usual", "old", "nickname", or an unknown
      # code that is not a candidate).
      NAME_USE = /\A[a-z]+\z/

      # Name period dates: a full date YYYY-MM-DD alone, or FHIR's dateTime
      # pattern with a full date: year 0001-9999, hour 00-23, minute 00-59,
      # second 00-60, an optional fraction, and a zone that is Z or
      # +/-(00-13):(00-59) or +/-14:00. A time needs its zone. The date part is
      # read with Date.iso8601; times and zones are not compared.
      NAME_PERIOD_DATE = /\A((?!0000)\d{4}-\d{2}-\d{2})
        (?:T(?:[01]\d|2[0-3]):[0-5]\d:(?:[0-5]\d|60)(?:\.\d+)?
        (?:Z|[+-](?:(?:0\d|1[0-3]):[0-5]\d|14:00)))?\z/x

      # True when one Patient.name entry cannot be read: not a Hash, any String
      # key that is not readable (#readable_string) or that starts with "_" (a
      # primitive extension such as _use, _text, _family, _given or _period),
      # use present and not a readable lower-case word (NAME_USE),
      # text/family/given not readable (#name_candidates), or a period that is
      # malformed (#name_period_dates). prefix and suffix are not read.
      def malformed_name_entry?(entry)
        return true unless entry.is_a?(Hash)
        return true if primitive_extension_key?(entry)

        use = entry["use"]
        return true unless use.nil? || NAME_USE.match?(readable_string(use).to_s)
        return true if name_candidates(entry).nil?

        name_period_dates(entry) == :malformed
      end

      # True when +hash+ has a String key that is not readable
      # (#readable_string) or that starts with "_".
      def primitive_extension_key?(hash)
        hash.each_key.any? do |key|
          next false unless key.is_a?(String)

          utf8 = readable_string(key)
          utf8.nil? || utf8.start_with?("_")
        end
      end

      # [start, end] Dates of an entry's period (each nil when absent or nil),
      # or :malformed when the period is present and not a Hash, carries a
      # String key that is unreadable or starts with "_" (_start, _end), or has
      # a start or end that is not a readable String (#readable_string) fully
      # matching NAME_PERIOD_DATE on a real calendar day.
      def name_period_dates(entry)
        period = entry["period"]
        return [ nil, nil ] if period.nil?
        return :malformed unless period.is_a?(Hash)
        return :malformed if primitive_extension_key?(period)

        dates = [ period["start"], period["end"] ].map { |value| name_period_date(value) }
        dates.include?(:malformed) ? :malformed : dates
      end

      # Nil for nil; the Date of a NAME_PERIOD_DATE String; :malformed otherwise.
      # The encoding is checked first (#readable_string): a String that is not
      # valid UTF-8, or is in UTF-16, UTF-32 or another wide encoding, is
      # malformed and never matched.
      def name_period_date(value)
        return nil if value.nil?

        utf8 = readable_string(value)
        match = NAME_PERIOD_DATE.match(utf8) if utf8
        return :malformed unless match

        Date.iso8601(match[1])
      rescue Date::Error
        :malformed
      end

      # A well-formed entry is current at +as_of+ when its start (if present)
      # is on or before +as_of+ and its end (if present) is on or after it.
      # Dates only; no timezone shift. A malformed period is never current.
      def current_name_entry?(entry, as_of)
        dates = name_period_dates(entry)
        return false if dates == :malformed

        start, finish = dates
        (start.nil? || start <= as_of) && (finish.nil? || finish >= as_of)
      end

      # Candidates of one Patient.name entry as [strict, raw, decides] triples:
      # its text, and its family and given parts as "FAMILY,GIVEN1 GIVEN2" (or
      # whichever side is present); parts blank in strict form give none. The
      # text candidate may decide DEMO. The parts candidate may decide DEMO
      # only when no family or given part holds a comma: a comma inside a part
      # is not the FAMILY,GIVEN join, so that candidate never decides (fails
      # closed; the loose rule then reads it unreadable). Nil when the entry is
      # malformed: not a Hash, text or family present but not a String, given
      # present but not an Array of Strings (a null inside given included), or
      # any of those strings not readable (#readable_string: not valid UTF-8,
      # or in UTF-16, UTF-32 or another encoding that is not ASCII-compatible).
      def name_candidates(entry)
        return nil unless entry.is_a?(Hash)

        text = name_part(entry["text"])
        family = name_part(entry["family"])
        given = entry["given"]
        return nil if [ text, family ].include?(:malformed)
        return nil unless given.nil? || given.is_a?(Array)

        given_parts = Array(given).map { |part| part.nil? ? :malformed : name_part(part) }
        return nil if given_parts.include?(:malformed)

        family = nil if family && family[0].empty?
        given_parts = given_parts.reject { |strict, _| strict.empty? }
        triples = [ text && [ *text, true ] ]
        unless family.nil? && given_parts.empty?
          parts = [ family, *given_parts ].compact
          strict = join_name(family&.first, given_parts.map(&:first))
          raw = parts.map(&:last).join(",")
          triples << [ strict, raw, parts.none? { |_, utf8| utf8.include?(",") } ]
        end
        triples.compact.reject { |strict, _, _| strict.empty? }
               .map { |strict, raw, decides| [ strict.gsub(/ ?, ?/, ","), raw, decides ] }
      end

      # One name string as [strict form, the String in UTF-8]. Nil when absent;
      # :malformed when not a readable String (#readable_string).
      def name_part(value)
        return nil if value.nil?

        utf8 = readable_string(value)
        utf8 ? [ strict_name(utf8), utf8 ] : :malformed
      end

      # Strict form for the DEMO comparison: ASCII letters upcased, every
      # whitespace run (NBSP included) one space, ASCII spaces stripped at the
      # ends (a NUL or other character is kept).
      def strict_name(utf8)
        utf8.upcase(:ascii).gsub(/[[:space:]]+/, " ").delete_prefix(" ").delete_suffix(" ")
      end

      # Loose form: NFKC, format and control characters removed, full upcase,
      # letters only. True when it contains DEMOPATIENT or PATIENTDEMO, or
      # when the string cannot be normalised (fails closed).
      def loose_demo_name?(utf8)
        loose = utf8.unicode_normalize(:nfkc).gsub(/[\p{Cf}\p{Cc}]/, "").upcase.gsub(/\P{L}/, "")
        loose.include?("DEMOPATIENT") || loose.include?("PATIENTDEMO")
      rescue StandardError
        true
      end

      def chosen_name_entry
        entries = @patient["name"]
        return nil unless entries.is_a?(Array)

        hashes = entries.select { |entry| entry.is_a?(Hash) }
        hashes.find { |entry| entry["use"] == "official" } || hashes.first
      end

      def given_names(entry)
        given = entry["given"]
        return [] unless given.is_a?(Array)

        given.filter_map { |part| present_string(part) }
      end

      def join_name(family, given)
        return nil if family.nil? && given.empty?
        return family if given.empty?
        return given.join(" ") if family.nil?

        "#{family},#{given.join(" ")}"
      end

      def present_string(value)
        return nil unless value.is_a?(String)

        stripped = value.strip
        stripped.empty? ? nil : stripped
      end

      def screened_by_measurement?(period)
        observations.any? do |o|
          system, code = obs_code(o)
          Terminology.depression_measurement?(system, code) &&
            (d = obs_date(o)) && period.cover?(d)
        end
      end

      # BH exam 36 counts only with result P or N — refusals (R) excluded
      # (M-verified: ^AMHREC result check in BGPXD25/BGPXPC11).
      def screened_by_bh_exam?(period)
        observations.any? do |o|
          obs_code(o) == [ Terminology::BH_EXAM_SYSTEM, "36" ] &&
            %w[P N].include?(value_coding(o)&.last) &&
            (d = obs_date(o)) && period.cover?(d)
        end
      end

      def screened_by_pov?(period)
        povs.any? do |c|
          coded?(c, :depression_screen_pov?) && (d = condition_date(c)) && period.cover?(d)
        end
      end

      def screened_by_cpt?(period)
        procedures.any? do |p|
          Terminology::DEPRESSION_SCREEN_CPTS.include?(p.dig("code", "coding", 0, "code")) &&
            (d = parse_date(p["performedDateTime"])) && period.cover?(d)
        end
      end

      def screened_by_bhs_problem?(period)
        observations.any? do |o|
          obs_code(o) == [ Terminology::BHS_PROBLEM_SYSTEM, "14.1" ] &&
            (d = obs_date(o)) && period.cover?(d)
        end
      end

      def a1c_candidates(period)
        labs = observations.filter_map do |o|
          system, code = obs_code(o)
          next unless Terminology.a1c_lab_code?(system, code)
          date = parse_date(o["issued"]) || obs_date(o)
          next unless date && period.cover?(date)
          A1cCandidate.new(date: date, value: o.dig("valueQuantity", "value"), cpt: nil)
        end
        cpts = procedures.filter_map do |p|
          code = p.dig("code", "coding", 0, "code")
          next unless Terminology::A1C_CPT_BANDS.include?(code)
          date = parse_date(p["performedDateTime"])
          next unless date && period.cover?(date)
          A1cCandidate.new(date: date, value: nil, cpt: code)
        end
        labs + cpts
      end

      def ext(url)
        Array(@patient["extension"]).find { |e| e["url"] == url }
      end

      def coded?(condition, predicate)
        Array(condition.dig("code", "coding")).any? do |coding|
          Terminology.public_send(predicate, coding["system"], coding["code"])
        end
      end

      def condition_category(condition)
        condition.dig("category", 0, "coding", 0, "code")
      end

      def condition_date(condition)
        parse_date(condition["recordedDate"] || condition["onsetDateTime"])
      end

      # Onset governs when present; entered (recordedDate) only otherwise —
      # PLTAXNDR^BGPXDU (M-verified).
      def problem_list_date(condition)
        parse_date(condition["onsetDateTime"] || condition["recordedDate"])
      end

      def encounter_date(encounter)
        parse_date(encounter.dig("period", "start"))
      end

      def obs_code(observation)
        coding = observation.dig("code", "coding", 0)
        [ coding&.dig("system"), coding&.dig("code") ]
      end

      def value_coding(observation)
        coding = observation.dig("valueCodeableConcept", "coding", 0)
        coding && [ coding["system"], coding["code"] ]
      end

      def obs_date(observation)
        parse_date(observation["effectiveDateTime"])
      end

      def component_value(observation, loinc)
        Array(observation["component"]).each do |comp|
          next unless Array(comp.dig("code", "coding")).any? { |c| c["code"] == loinc }
          return comp.dig("valueQuantity", "value")
        end
        nil
      end

      # Fail closed on unparseable dates (same rule as the supplemental
      # port): a bad date must not silently become "undated".
      def parse_date(value)
        return nil if value.nil? || value.to_s.empty?

        strict_date(value)
      end

      def strict_date(value)
        self.class.parse_fhir_date(value) ||
          raise(ArgumentError, "unparseable date on patient #{id}: #{value.inspect}")
      end
    end
  end
end
