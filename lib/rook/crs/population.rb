# frozen_string_literal: true

require "date"

require "rook/crs/terminology"
require "rook/crs/fact_determination"
require "rook/source_descriptor"
require "rook/site_profile"
require "rook/extracted_evidence"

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
      # One trailing +/_history/<vid>+ on a reference (a FHIR versioned reference).
      HISTORY_SUFFIX = %r{/_history/[^/]+/?\z}

      # The id a reference points at: one trailing +/_history/<vid>+ removed,
      # then the last non-empty +/+ segment. Nil when the reference is not a
      # String or has no such segment.
      def self.reference_id(reference)
        return nil unless reference.is_a?(String)

        reference.sub(HISTORY_SUFFIX, "").split("/").reject(&:empty?).last
      end

      # The id a reference points at only when it names resource type +type+:
      # a relative +Type/id+, optionally with one trailing +/_history/<vid>+,
      # or an absolute URL ending in +/Type/id+. Nil for another type, a bare
      # id with no type, or a reference that is not a String (fail closed).
      def self.typed_reference_id(reference, type)
        return nil unless reference.is_a?(String)

        *, named_type, id = reference.sub(HISTORY_SUFFIX, "").split("/").reject(&:empty?)
        id if named_type == type
      end

      # True when +reference+ names a Patient: a String whose resource-type
      # segment, when present, is +Patient+, and which has an id (so
      # "Patient/" names no one).
      def self.patient_reference?(reference)
        return false unless reference.is_a?(String)

        stripped = reference.sub(HISTORY_SUFFIX, "")
        segments = stripped.split("/").reject(&:empty?)
        return false if segments.empty? || stripped.end_with?("/")

        segments.size < 2 || segments[-2] == "Patient"
      end

      # The patient id an Immunization or AllergyIntolerance +patient+ element
      # names: nil unless it is a Hash whose +type+ (when present) is Patient
      # and whose reference names a Patient (see .patient_reference?).
      def self.patient_reference_id(container)
        return nil unless container.is_a?(Hash)
        return nil if !container["type"].nil? && container["type"] != "Patient"
        return nil unless patient_reference?(container["reference"])

        reference_id(container["reference"])
      end

      # Counted Encounters carrying the undetermined marker whose subject
      # resolves to no Patient in the set. They cannot be attributed, so any
      # patient could be affected.
      attr_reader :unattributed_undetermined_encounters

      # Supplemental-fact Observations that were not read: not on a
      # :supplemental source in +sources:+, a fact name outside
      # SupplementalFacts::FACT_NAMES, or a subject.reference that does not
      # name type Patient (see .typed_reference_id) or names no Patient in the set.
      attr_reader :ignored_supplemental_facts

      # Extracted evidence nobody confirmed (excluded, "could not determine")
      # and evidence a person confirmed (rook#202). Records are built from
      # the counted resources only.
      attr_reader :excluded_unconfirmed, :confirmed_extracted

      # Tagged extraction Provenance entries: lineage, neither counted nor excluded.
      attr_reader :extraction_lineage

      # +sources:+ is an Array of Rook::SourceDescriptor with distinct ids: the
      # feeds the resources came from. A supplemental-fact Observation is read
      # only when its meta.source names one of them on the :supplemental
      # channel (rook#255).
      def initialize(resources, sources: [])
        @sources = index_sources(sources)
        @unattributed_undetermined_encounters = 0
        @ignored_supplemental_facts = 0
        evidence = Rook::ExtractedEvidence.partition(resources)
        @excluded_unconfirmed = evidence.excluded
        @confirmed_extracted = evidence.confirmed
        @extraction_lineage = evidence.lineage
        @held_out_with_unconfirmed_patients = count_held_out(evidence.counted, evidence.excluded)
        @records = build_records(evidence.counted)
      end

      # Resources (any type) whose subject, beneficiary or patient reference
      # resolves to the id of an excluded, unconfirmed Patient: they cannot be
      # attributed to anyone until a person confirms the Patient.
      attr_reader :held_out_with_unconfirmed_patients

      def patients
        @records.values
      end

      def record(patient_id)
        @records.fetch(patient_id.to_s)
      end

      # Patients whose fact could not be determined, per fact name. Clinic
      # code counts conflicting or unreadable clinics only (a missing clinic
      # is unchanged: no clinic).
      def undetermined_fact_counts
        SupplementalFacts::FACT_NAMES.to_h do |name|
          [ name, patients.count { |record| record.undetermined_facts.include?(name) } ]
        end
      end

      private

      # Only these resource types name their patient, and only by
      # +patient.reference+ (never subject or beneficiary); every other type
      # attributes by subject or beneficiary.
      PATIENT_REFERENCE_TYPES = %w[Immunization AllergyIntolerance].freeze

      def index_sources(sources)
        unless sources.is_a?(Array) && sources.all?(Rook::SourceDescriptor)
          raise ArgumentError, "sources: must be an Array of Rook::SourceDescriptor"
        end

        indexed = sources.to_h { |source| [ source.id, source ] }
        raise ArgumentError, "sources: must not share an id" unless indexed.size == sources.size

        indexed
      end

      def build_records(resources)
        by_type = resources.group_by { |r| r["resourceType"] }
        # A Patient with a blank or nil id gets no record: no reference can
        # resolve to it, so nothing attaches to it and it joins no membership.
        patients = (by_type["Patient"] || []).reject { |p| p.fetch("id").to_s.empty? }
        records = patients.to_h { |p| [ p.fetch("id").to_s, PatientRecord.new(p) ] }
        {
          "Encounter" => :add_encounter, "Condition" => :add_condition,
          "Observation" => :add_observation, "Procedure" => :add_procedure,
          "Immunization" => :add_immunization, "AllergyIntolerance" => :add_allergy_intolerance
        }.each do |type, adder|
          (by_type[type] || []).each do |resource|
            next add_fact(records, resource) if type == "Observation" && SupplementalFacts.fact?(resource)

            record = records[subject_id(resource)]
            if record
              record.public_send(adder, resource)
            elsif type == "Encounter" && PatientRecord.counted_undetermined_encounter?(resource)
              @unattributed_undetermined_encounters += 1
            end
          end
        end
        records
      end

      # Routes a supplemental-fact Observation to its patient, or counts it as
      # ignored. Entered-in-error and cancelled facts are dropped as if absent.
      def add_fact(records, resource)
        return if SupplementalFacts::DROPPED_STATUSES.include?(resource["status"])

        source_id = supplemental_source_id(resource)
        names = SupplementalFacts.fact_codes(resource) & SupplementalFacts::FACT_NAMES
        record = records[self.class.typed_reference_id(resource.dig("subject", "reference"), "Patient")]
        return @ignored_supplemental_facts += 1 unless source_id && record && !names.empty?

        names.each { |name| record.add_fact(name, source_id, resource, ambiguous: names.size > 1) }
      end

      # The source id of a resource whose meta.source names a :supplemental
      # descriptor in +sources:+, otherwise nil.
      def supplemental_source_id(resource)
        source = SupplementalFacts.dict(resource["meta"])["source"]
        id = Rook::SourceDescriptor.id_from_uri(source) if source.is_a?(String)
        id if @sources[id]&.supplemental?
      end

      # The patient id a resource refers to (see .reference_id), or nil when
      # nothing resolves.
      def count_held_out(resources, excluded)
        ids = excluded.select { |entry| entry.resource_type == "Patient" }.map(&:id).compact
        return 0 if ids.empty?

        resources.count do |resource|
          resource.is_a?(Hash) && %w[subject beneficiary patient].any? do |key|
            ref = resource[key]
            ref = ref["reference"] if ref.is_a?(Hash)
            ref.is_a?(String) && self.class.patient_reference?(ref) && ids.include?(self.class.reference_id(ref))
          end
        end
      end

      def subject_id(resource)
        if PATIENT_REFERENCE_TYPES.include?(resource["resourceType"])
          return self.class.patient_reference_id(resource["patient"])
        end

        self.class.reference_id(resource.dig("subject", "reference") || resource.dig("beneficiary", "reference"))
      end
    end

    # One patient's CRS-relevant facts plus the derived population/measure
    # predicates. Date handling: FHIR date/dateTime strings compared as Date.
    class PatientRecord
      attr_reader :id, :encounters, :conditions, :observations, :procedures,
                  :immunizations, :allergy_intolerances

      def initialize(patient)
        @patient = patient
        @id = patient.fetch("id").to_s
        @encounters = []
        @conditions = []
        @observations = []
        @procedures = []
        @immunizations = []
        @allergy_intolerances = []
        @undetermined = false
        @encounter_ids = []
        @fact_readings = {}
        @clinic_readings = {}
      end

      # Cancelled / entered-in-error visits never count (CRS does not count
      # cancelled visits; mapping requires real visits only). They do not
      # make the patient undetermined either.
      def add_encounter(r)
        @encounter_ids << r["id"] if r["id"].is_a?(String)
        return if %w[cancelled entered-in-error].include?(r["status"])

        @encounters << r
        @undetermined = true if self.class.undetermined_encounter?(r)
      end

      # True for a counted (not cancelled, not entered-in-error) Encounter
      # that carries the undetermined marker.
      def self.counted_undetermined_encounter?(encounter)
        !%w[cancelled entered-in-error].include?(encounter["status"]) &&
          undetermined_encounter?(encounter)
      end

      # True when a counted Encounter carries the site profile's undetermined
      # marker: its clinic or class could not be derived, so the patient is
      # neither in nor out of any measure and is held out of all of them.
      def undetermined?
        @undetermined == true || !undetermined_facts.empty?
      end

      # Fact names (SupplementalFacts::FACT_NAMES) this patient's sources could
      # not determine. Beneficiary class and GPRA community: any status but
      # :determined (missing is "could not determine", never "not 01" or "not a
      # resident"). Clinic code: a conflicting or unreadable clinic on a counted
      # Encounter, or a clinic fact whose encounter is not one of this patient's.
      def undetermined_facts
        names = %w[beneficiary-class gpra-community].reject { |name| fact_determination(name).determined? }
        names << "clinic-code" if clinic_undetermined?
        names
      end

      # A supplemental fact read from +source_id+ (a :supplemental feed). A
      # resource naming more than one fact (+ambiguous+) is unreadable for each.
      def add_fact(name, source_id, resource, ambiguous: false)
        value = ambiguous ? SupplementalFacts::UNREADABLE : SupplementalFacts.fact_value(name, resource)
        reading = SupplementalFacts::Reading.new(source: source_id, value: value)
        if name == "clinic-code"
          encounter_id = Population.typed_reference_id(SupplementalFacts.dict(resource["encounter"])["reference"], "Encounter")
          (@clinic_readings[encounter_id] ||= []) << reading
        else
          (@fact_readings[name] ||= []) << reading
        end
      end

      # "beneficiary-class" or "gpra-community" across the Patient extensions
      # and this patient's supplemental facts.
      def fact_determination(name)
        url, reader =
          case name
          when "beneficiary-class" then [ Terminology::IHS_BENEFICIARY_EXT, ->(e) { SupplementalFacts.code_value(e["valueCode"]) } ]
          when "gpra-community" then [ Terminology::GPRA_COMMUNITY_EXT, ->(e) { SupplementalFacts.boolean_value(e["valueBoolean"]) } ]
          else raise ArgumentError, "unknown fact #{name.inspect}"
          end
        # Only an Array is a list of extensions here; any other shape reads as
        # none (the reached read, #extension_entry, raises on the bad ones).
        extensions = @patient["extension"].is_a?(Array) ? @patient["extension"].grep(Hash) : []
        extensions = extensions.select { |e| e["url"] == url }.map do |e|
          SupplementalFacts::Reading.new(source: SupplementalFacts::EXTENSION_SOURCE, value: reader.call(e))
        end
        SupplementalFacts.determine(extensions + @fact_readings.fetch(name, []))
      end

      # The IHS clinic of this patient's Encounter +encounter_id+ across its
      # own type (the first IHS clinic coding) and the clinic-code facts that
      # reference it.
      def clinic_code_determination(encounter_id)
        clinic_determination(encounters.find { |e| e["id"] == encounter_id.to_s }, encounter_id.to_s)
      end

      def self.undetermined_encounter?(encounter)
        # A lone Hash extension (not an Array) is read too: fail closed.
        extensions = encounter["extension"]
        extensions = [ extensions ] if extensions.is_a?(Hash)
        extensions.is_a?(Array) && extensions.any? do |entry|
          entry.is_a?(Hash) && entry["url"] == Rook::SiteProfile::UNDETERMINED_EXTENSION
        end
      end

      def add_condition(r) = @conditions << r
      def add_observation(r) = @observations << r
      def add_procedure(r) = @procedures << r
      def add_immunization(r) = @immunizations << r
      def add_allergy_intolerance(r) = @allergy_intolerances << r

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

      # True when Patient.birthDate is a parseable FHIR date. The influenza
      # denominators check this first: no usable birth date means no CRS age,
      # so the patient is in no influenza stratum ("cannot determine age").
      def birth_date_known?
        !self.class.parse_fhir_date(@patient["birthDate"]).nil?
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

      # CRS age in completed calendar months as of +date+ ($$AGE^BGP0D36 with
      # type 2): 12*(y2-y1) + (m2-m1), less one when the day of month is
      # earlier than the birth day. Integer year/month/day arithmetic, not
      # Date#>> (which clamps to month end). Nil when +date+ is before birth.
      def crs_age_in_months_on(date)
        born = birth_date
        return nil if date < born

        12 * (date.year - born.year) + (date.month - born.month) - (date.day < born.day ? 1 : 0)
      end

      # Alive on the last day of the Report Period (populations.md).
      def alive_on?(date)
        deceased = @patient["deceasedDateTime"]
        return false if @patient["deceasedBoolean"] == true
        deceased.nil? || strict_date(deceased) > date
      end

      # The beneficiary class only when determined, otherwise nil.
      def beneficiary_class
        determination = fact_determination("beneficiary-class")
        determination.value if determination.determined?
      end

      # True only when GPRA community residency is determined as true.
      def gpra_community?
        fact_determination("gpra-community").value == true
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
      # GPRA community residency. A patient with a fact its sources could not
      # determine (#undetermined_facts, e.g. a clinic-code fact naming no
      # Encounter of theirs) is held out, so never in it.
      def user_population?(period)
        registration_reads_reached?(period) && undetermined_facts.empty? &&
          beneficiary_class == "01" && gpra_community?
      end

      # True when this patient is held out of every measure for +period+: an
      # undetermined Encounter (#undetermined?) or a fact its sources could
      # not determine (#undetermined_facts). The registration reads are
      # reached here exactly as in #user_population?, so a Patient.extension
      # shape they cannot walk raises the same way.
      def held_out?(period)
        return true if @undetermined == true

        registration_reads_reached?(period)
        !undetermined_facts.empty?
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

      # §2.6.2.5 BP exclusions: readings taken in hospital-side service
      # categories or excluded clinics (ER among them) never qualify.
      BP_EXCLUDED_CLASSES = %w[IMP SS OBSENC].freeze
      BP_EXCLUDED_CLINICS = %w[23 30 44 79 C1 D4].freeze
      BP_LOINC = [ Terminology::LOINC, "85354-9" ].freeze

      # A strict encounter reference: +[<absolute http(s) base URL>/]Encounter/<id>
      # [/_history/<vid>]+. The only prefix allowed is an absolute base URL
      # ending in +/+; +Patient/P9/Encounter/E1+ or +foo/Encounter/E1+ is not one.
      ENCOUNTER_REFERENCE = %r{\A(?:https?://[^\s]*/)?Encounter/([^/]+)(?:/_history/([^/]+))?\z}

      # Readings on the LAST date with a BP documented in the period; the
      # same-day rule ("first look for a blood pressure less than 140/90 on
      # that day") is applied by the measure over this set. Only readings
      # whose encounter resolves (see #bp_encounter) and is not excluded
      # (§2.6.2.5) are considered; unplaced readings fail closed (rook#251),
      # see #unresolved_bp_readings and #latest_unresolved_bp_date.
      def last_day_bps(period)
        readings = bp_readings(period).filter_map do |o, encounter, date|
          next if encounter.nil?

          { date: date, systolic: component_value(o, "8480-6"),
            diastolic: component_value(o, "8462-4") }
        end
        last = readings.map { |r| r[:date] }.max
        readings.select { |r| r[:date] == last }
      end

      # In-period BP readings whose encounter does not resolve (rook#251).
      def unresolved_bp_readings(period)
        unresolved_bps(period).size
      end

      # Date of the latest unresolved in-period BP reading, or nil.
      def latest_unresolved_bp_date(period)
        unresolved_bps(period).filter_map { |_o, _e, date| date }.max
      end

      # True when an unplaced in-period BP reading is dated after the last
      # placed one (or there is no placed one): the measure then fails closed
      # (rook#251).
      def unplaced_bp_after_last_placed?(period)
        unplaced = latest_unresolved_bp_date(period)
        return false if unplaced.nil?

        placed = last_day_bps(period)
        placed.empty? || unplaced > placed.first[:date]
      end

      # The patient's own Encounter a BP Observation's +encounter.reference+
      # places it on, or nil. Resolved only when +encounter+ is a Hash whose
      # reference is a String of the strict form above, exactly one of this
      # patient's encounters has that +id+ (nil or empty never match;
      # duplicates are ambiguous), and, for a versioned reference, that
      # encounter's +meta.versionId+ equals the version.
      def bp_encounter(observation)
        holder = observation["encounter"]
        return nil unless holder.is_a?(Hash) && holder["reference"].is_a?(String)

        match = ENCOUNTER_REFERENCE.match(holder["reference"])
        return nil unless match

        found = encounters.select { |e| e["id"] == match[1] }
        return nil unless found.one?

        encounter = found.first
        return encounter if match[2].nil?

        meta = encounter["meta"]
        encounter if meta.is_a?(Hash) && meta["versionId"] == match[2]
      end

      # In-period BP readings as [observation, encounter-or-nil, date]. A
      # reading placed on an excluded encounter is dropped before its date is
      # parsed; every other reading's date is parsed strictly.
      def bp_readings(period)
        observations.filter_map do |o|
          next unless obs_code(o) == BP_LOINC

          encounter = bp_encounter(o)
          next if encounter && bp_excluded_encounter?(encounter)

          date = obs_date(o)
          [ o, encounter, date ] if date && period.cover?(date)
        end
      end

      def unresolved_bps(period)
        bp_readings(period).select { |_o, encounter, _date| encounter.nil? }
      end

      def bp_excluded_encounter?(encounter)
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

      # -- Dental evidence (§2.2; rook#121; CRS 26.0 BGP0D211, BGP0D3, BGP0D3A) --

      # DENTSRVD^BGP0D211, all dated within the period: V DENTAL 0000 or 0190;
      # CPT in [BGP DENTAL VISIT CPT CODES] (CPT^BGP0DU, no service-category
      # exclusion); PCC exam 30; POV [BGP DENTAL VISIT DXS]; then any other V
      # DENTAL code accepted by DVADA^BGP0D211. M skips chart-review (C) and
      # telephone (T) visits for that last arm; the Encounter contract cannot
      # show those categories, so the arm counts a code only when its
      # Procedure's encounter reference resolves to one of this patient's
      # Encounters of a QUALIFYING_CLASSES class (fail closed). An undated
      # record never counts.
      def dental_visit_documented?(period)
        dental_ada_procedure?(period) { |code| Terminology::DENTAL_VISIT_TRACKING_CODES.include?(code) } ||
          dental_cpt_procedure?(period) { |code| Terminology.dental_visit_cpt?(code) } ||
          dental_exam_30?(period) ||
          dental_pov?(period, :dental_visit_dx?) ||
          dvada_on_qualifying_visit?(period)
      end

      # I10/I101^BGP0D3 with SEAL/SEALR/SEALDEV^BGP0D3A: a sealant code
      # (V DENTAL or CPT) in the period, or IHS Dental Tracking 0007 within
      # the 1,096 days ending at the period end (FMADD(BGPEDATE,-1096)),
      # inclusive.
      def intact_sealant?(period)
        tracking_window = (period.end_date - Terminology::SEALANT_TRACKING_DAYS)..period.end_date
        dental_ada_procedure?(period) { |code| Terminology::SEALANT_ADA_CODES.include?(code) } ||
          dental_cpt_procedure?(period) { |code| Terminology::SEALANT_CPT_CODES.include?(code) } ||
          dental_ada_procedure?(tracking_window) { |code| code == Terminology::SEALANT_TRACKING_CODE }
      end

      # TF^BGP0D3A, dated in the period: V DENTAL in [BGP TOPICAL FLUORIDE ADA
      # CODES] (the hard-coded VAL^XBDIQ1 arm is not encoded), CPT in
      # [BGP CPT TOPICAL FLUORIDE], or POV [BGP TOPICAL FLUORIDE DXS].
      def topical_fluoride?(period)
        dental_ada_procedure?(period) { |code| Terminology::FLUORIDE_ADA_CODES.include?(code) } ||
          dental_cpt_procedure?(period) { |code| Terminology::FLUORIDE_CPT_CODES.include?(code) } ||
          dental_pov?(period, :fluoride_dx?)
      end

      # Dental records one of the three dental measures would read but that
      # carry no date: they never satisfy a numerator. Counted per record,
      # after the same status gate the numerators use: a V DENTAL Procedure, a
      # CPT Procedure in a dental CPT set, a PCC exam 30 Observation, or an
      # encounter-diagnosis Condition with a dental POV code that the engine
      # cannot date (#dental_pov_date is nil).
      def undetermined_dental_record_count
        dental_cpt_sets = [ Terminology::FLUORIDE_CPT_CODES, Terminology::SEALANT_CPT_CODES ]
        undated_procedures = dental_procedures.count do |procedure, system, code|
          dental = system == Terminology::RPMS_DENTAL_SYSTEM ||
                   (system == Terminology::CPT &&
                    (Terminology.dental_visit_cpt?(code) || dental_cpt_sets.any? { |set| set.include?(code) }))
          dental && parse_date(procedure["performedDateTime"]).nil?
        end
        undated_exams = dental_exams.count { |o| obs_date(o).nil? }
        undated_povs = dental_povs.count do |c|
          (coded?(c, :dental_visit_dx?) || coded?(c, :fluoride_dx?)) && dental_pov_date(c).nil?
        end
        undated_procedures + undated_exams + undated_povs
      end

      # Why a dental measure cannot be determined for this patient, or nil:
      # :undated when a record that measure could accept carries no date;
      # :status_unknown when such a record's status is outside its FHIR R4
      # value set, "unknown", or absent
      # (never evidence, but not known to be a non-event either);
      # :unlinked (Access only) when a V DENTAL code accepted by DVADA is in the
      # period but its visit link fails. +measure+ is :access, :sealants or
      # :fluoride.
      def undetermined_dental_reason(measure, period)
        return :undated if undated_dental_for?(measure)
        return :status_unknown if status_unknown_dental_for?(measure)
        return :unlinked if measure == :access && unlinked_dvada_code?(period)

        nil
      end

      # -- Influenza (§2.3.1; FLU^BGP0D37, NMIREF^BGP0UTL1, CPTREFT^BGP0UTL1; rook#256, rook#273) --

      # A documented influenza vaccine (Immunization CVX, CPT/HCPCS Procedure
      # or ICD-9 POV) in the vaccine window, an Anaphylaxis contraindication,
      # or an NMI refusal (Immunization via NMIREF^BGP0UTL1, or a not-done
      # CPT Procedure via CPTREFT^BGP0UTL1). Contraindications and both
      # refusals are dated from birth through the period end. Undated or
      # malformed-dated records never count.
      def influenza_vaccinated_or_excepted?(period)
        window = influenza_vaccine_window(period)
        influenza_evidence.any? do |kind, raw_date|
          date = self.class.parse_fhir_date(raw_date)
          next false unless date

          kind == :vaccine ? window.cover?(date) : influenza_history_window(period).cover?(date)
        end
      end

      # Otherwise-qualifying influenza records with no parseable date.
      def undetermined_influenza_record_count
        influenza_evidence.count { |_kind, raw_date| self.class.parse_fhir_date(raw_date).nil? }
      end

      # Immunizations (not entered-in-error) with no CVX coding carrying a
      # String code: Rook cannot tell whether they are influenza.
      def unclassified_immunization_count
        immunizations.count do |r|
          r["status"] != "entered-in-error" &&
            codings_of(r["vaccineCode"]).none? do |c|
              c["system"] == Terminology::CVX && c["code"].is_a?(String)
            end
        end
      end

      # True when the influenza answer for this patient is not known: an
      # undated influenza record, an unclassified Immunization, or an
      # influenza-coded Immunization or Procedure dated in the vaccine window
      # whose status is unknown, or undated or with an unreadable date (see
      # #unknown_status_influenza_record?).
      def undetermined_influenza_evidence?(period)
        undetermined_influenza_record_count.positive? || unclassified_immunization_count.positive? ||
          unknown_status_influenza_record?(period)
      end

      private

      DENTAL_EXAM_STATUSES = %w[final amended corrected].freeze
      IMMUNIZATION_STATUSES = %w[completed entered-in-error not-done].freeze
      # FHIR R4 value sets; matched exactly, with no case or whitespace folding.
      PROCEDURE_STATUSES = %w[
        preparation in-progress not-done on-hold stopped completed entered-in-error unknown
      ].freeze
      OBSERVATION_STATUSES = %w[
        registered preliminary final amended corrected cancelled entered-in-error unknown
      ].freeze
      # Access accepts, for V DENTAL, the tracking codes (arms 1 and 2) and any
      # code DVADA accepts (arm 6): an RPMS V DENTAL entry is dated by its
      # visit, so an undated DVADA code is not evidence of absence.
      DENTAL_ACCEPTED = {
        access: {
          procedures: [
            [ Terminology::RPMS_DENTAL_SYSTEM,
              ->(c) { Terminology::DENTAL_VISIT_TRACKING_CODES.include?(c) || Terminology.dvada_code?(c) } ],
            [ Terminology::CPT, ->(c) { Terminology.dental_visit_cpt?(c) } ]
          ],
          exam: true, pov: :dental_visit_dx?
        },
        sealants: {
          procedures: [
            [ Terminology::RPMS_DENTAL_SYSTEM,
              ->(c) { Terminology::SEALANT_ADA_CODES.include?(c) || c == Terminology::SEALANT_TRACKING_CODE } ],
            [ Terminology::CPT, ->(c) { Terminology::SEALANT_CPT_CODES.include?(c) } ]
          ],
          exam: false, pov: nil
        },
        fluoride: {
          procedures: [
            [ Terminology::RPMS_DENTAL_SYSTEM, ->(c) { Terminology::FLUORIDE_ADA_CODES.include?(c) } ],
            [ Terminology::CPT, ->(c) { Terminology::FLUORIDE_CPT_CODES.include?(c) } ]
          ],
          exam: false, pov: :fluoride_dx?
        }
      }.freeze
      private_constant :DENTAL_ACCEPTED

      REFUTED_VERIFICATION = %w[entered-in-error refuted].freeze

      # The one status gate for dental evidence. Procedures: status
      # "completed" with String system and code, as [procedure, system, code].
      def dental_procedures
        procedures.filter_map do |p|
          next unless p["status"] == "completed"

          coding = p.dig("code", "coding", 0)
          system = coding.is_a?(Hash) ? coding["system"] : nil
          code = coding.is_a?(Hash) ? coding["code"] : nil
          [ p, system, code ] if system.is_a?(String) && code.is_a?(String)
        end
      end

      # PCC exam 30 Observations with status final, amended or corrected.
      def dental_exams
        observations.select do |o|
          DENTAL_EXAM_STATUSES.include?(o["status"]) &&
            obs_code(o) == [ Terminology::PCC_EXAM_SYSTEM, Terminology::DENTAL_EXAM_CODE ]
        end
      end

      # A status that neither confirms nor refutes a record: outside its FHIR
      # R4 value set (+known+), "unknown", or absent (not a String).
      def unknown_dental_status?(record, known)
        status = record["status"]
        !status.is_a?(String) || status == "unknown" || !known.include?(status)
      end

      # Dental Procedures and exam 30 Observations a measure would accept by
      # code but whose status is outside its FHIR R4 value set, "unknown", or
      # absent. Their dates are not read.
      def status_unknown_dental_for?(measure)
        accepted = DENTAL_ACCEPTED.fetch(measure)
        return true if procedures.any? do |p|
          next false unless unknown_dental_status?(p, PROCEDURE_STATUSES)

          coding = p.dig("code", "coding", 0)
          system = coding.is_a?(Hash) ? coding["system"] : nil
          code = coding.is_a?(Hash) ? coding["code"] : nil
          system.is_a?(String) && code.is_a?(String) &&
            accepted[:procedures].any? { |sys, test| system == sys && test.call(code) }
        end

        accepted[:exam] && observations.any? do |o|
          unknown_dental_status?(o, OBSERVATION_STATUSES) && obs_code(o) == [ Terminology::PCC_EXAM_SYSTEM, Terminology::DENTAL_EXAM_CODE ]
        end
      end

      # Undated gated records one measure could accept (the undated count's
      # per-measure form). Records are classified by system and code before
      # their date is read.
      def undated_dental_for?(measure)
        accepted = DENTAL_ACCEPTED.fetch(measure)
        undated = dental_procedures.any? do |p, system, code|
          accepted[:procedures].any? { |sys, test| system == sys && test.call(code) } &&
            parse_date(p["performedDateTime"]).nil?
        end
        undated ||= accepted[:exam] && dental_exams.any? { |o| obs_date(o).nil? }
        undated || (accepted[:pov] && dental_povs.any? do |c|
          coded?(c, accepted[:pov]) && dental_pov_date(c).nil?
        end)
      end

      # An in-period V DENTAL code accepted by DVADA whose visit link fails.
      def unlinked_dvada_code?(period)
        dental_procedures.any? do |p, system, code|
          system == Terminology::RPMS_DENTAL_SYSTEM && Terminology.dvada_code?(code) &&
            (d = parse_date(p["performedDateTime"])) && period.cover?(d) &&
            !qualifying_visit_on?(p.dig("encounter", "reference"), d)
        end
      end

      # Influenza evidence as [kind, raw date] pairs, classified by status or
      # form and code BEFORE the date is read. :vaccine records are dated by the
      # vaccine window; :history records (contraindication, Immunization NMI
      # refusal, CPT NMI refusal) from birth through the period end. A CPT NMI
      # refusal in a same-day conflict (rook#273) is left out, so it neither
      # counts nor adds to the undated count.
      def influenza_evidence
        vaccines = immunizations.select { |r| r["status"] == "completed" && influenza_cvx_coded?(r["vaccineCode"]) }
        refusals = immunizations.select { |r| nmi_influenza_refusal?(r) }
        cpts = influenza_procedures.select { |r| r["status"] == "completed" && influenza_cpt_coded?(r["code"]) }
        cpt_refusals = influenza_procedures.select { |r| cpt_nmi_refusal?(r) && !same_day_conflicting_cpt_refusal?(r) }
        povs = influenza_povs.select { |c| verification_state(c) == :verified && influenza_dx_coded?(c["code"]) }
        contraindications = allergy_intolerances.select { |r| influenza_contraindication?(r) }
        [ [ vaccines, :vaccine, "occurrenceDateTime" ], [ cpts, :vaccine, "performedDateTime" ],
          [ povs, :vaccine, "recordedDate" ], [ refusals, :history, "occurrenceDateTime" ],
          [ cpt_refusals, :history, "performedDateTime" ],
          [ contraindications, :history, "recordedDate" ] ].flat_map do |records, kind, key|
          records.map { |r| [ kind, r[key] ] }
        end
      end

      # Influenza records that would qualify but cannot be read reliably: the
      # patient's answer is unknown, not "no". Each is dated in the window its
      # arm uses; an unknown-status record is also undetermined with no
      # parseable date (it could be in the window).
      #   - an influenza-coded Immunization or Procedure whose status is
      #     outside its FHIR R4 value set, "unknown", absent or not a String
      #     (vaccine window), or an NMI-reason influenza Immunization or CPT
      #     Procedure with such a status (birth..period end);
      #   - conflicting codings (an influenza code beside a non-influenza one
      #     in the one system the arm classifies by) on an Immunization (CVX),
      #     a completed Procedure (CPT), a not-done CPT Procedure that carries
      #     reason N, a verified POV (ICD-9) or an active, confirmed
      #     contraindication (CVX, or the Anaphylaxis reason beside another in
      #     the contraindication system); refusal reasons mixing N with another
      #     code on an Immunization or an influenza CPT. Codings in other
      #     systems are ignored;
      #   - a CPT NMI refusal that shares a parseable date and a [BGP CPT FLU]
      #     code with another Procedure that is not-done or whose status
      #     cannot be read, unless that competitor is itself a clean N refusal,
      #     when that date is in birth..period end (rook#273). The Immunization refusal
      #     has no cross-record conflict rule;
      #   - a verificationStatus that is present but malformed on an
      #     influenza POV. A contraindication that is not active and
      #     confirmed is a "no", never undetermined.
      def unknown_status_influenza_record?(period)
        vaccine = vaccine_window_test(period)
        history = history_window_test(period)
        unknown_status_immunization?(vaccine, history) || unknown_status_procedure?(vaccine, history) ||
          conflicting_immunization?(vaccine, history) || conflicting_procedure?(vaccine, history) ||
          conflicting_pov?(vaccine) || conflicting_contraindication?(history) ||
          malformed_verification_influenza_record?(vaccine) || same_day_cpt_refusal_conflict?(history)
      end

      # A lambda: true when the raw date is parseable and in the window, or
      # (unless +strict+) not parseable at all. Only the same-day CPT refusal
      # rule passes +strict+ (its date is always parseable there).
      def window_test(window)
        lambda do |raw, strict: false|
          date = self.class.parse_fhir_date(raw)
          date ? window.cover?(date) : !strict
        end
      end

      def vaccine_window_test(period) = window_test(influenza_vaccine_window(period))
      def history_window_test(period) = window_test(influenza_history_window(period))

      def unknown_status_immunization?(vaccine, history)
        immunizations.any? do |r|
          next false unless unknown_dental_status?(r, IMMUNIZATION_STATUSES)

          (!cvx_agreement(r["vaccineCode"]).nil? && vaccine.call(r["occurrenceDateTime"])) ||
            (!cvx_agreement(r["vaccineCode"]).nil? && n_reason_coded?(r["statusReason"]) &&
              history.call(r["occurrenceDateTime"]))
        end
      end

      # The vaccine-window rule is unchanged. An N-reason CPT Procedure with
      # an unknown status is also unreadable from birth through the period end.
      def unknown_status_procedure?(vaccine, history)
        influenza_procedures.any? do |r|
          next false unless unknown_dental_status?(r, PROCEDURE_STATUSES)

          (!cpt_agreement(r["code"]).nil? && vaccine.call(r["performedDateTime"])) ||
            (!cpt_agreement(r["code"]).nil? && n_reason_coded?(r["statusReason"]) &&
              history.call(r["performedDateTime"]))
        end
      end

      def conflicting_immunization?(vaccine, history)
        immunizations.any? do |r|
          (r["status"] == "completed" && conflicting_cvx?(r["vaccineCode"]) &&
            vaccine.call(r["occurrenceDateTime"])) ||
            (r["status"] == "not-done" && n_reason_coded?(r["statusReason"]) &&
              (conflicting_cvx?(r["vaccineCode"]) || (influenza_cvx_coded?(r["vaccineCode"]) &&
                conflicting_reasons?(r["statusReason"]))) &&
              history.call(r["occurrenceDateTime"]))
        end
      end

      def conflicting_procedure?(vaccine, history)
        influenza_procedures.any? do |r|
          (r["status"] == "completed" && conflicting_cpt?(r["code"]) && vaccine.call(r["performedDateTime"])) ||
            (r["status"] == "not-done" && n_reason_coded?(r["statusReason"]) &&
              (conflicting_cpt?(r["code"]) || (influenza_cpt_coded?(r["code"]) &&
                conflicting_reasons?(r["statusReason"]))) &&
              history.call(r["performedDateTime"]))
        end
      end

      def conflicting_pov?(vaccine)
        influenza_povs.any? do |c|
          verification_state(c) == :verified && conflicting_dx?(c["code"]) && vaccine.call(c["recordedDate"])
        end
      end

      # An active, confirmed contraindication whose CVX codings or whose
      # reasons conflict.
      def conflicting_contraindication?(history)
        allergy_intolerances.any? do |r|
          active_confirmed?(r) &&
            ((conflicting_cvx?(r["code"]) && anaphylaxis_reasons?(r)) ||
              (influenza_cvx_coded?(r["code"]) && conflicting_reasons_of?(r))) &&
            history.call(r["recordedDate"])
        end
      end

      def malformed_verification_influenza_record?(vaccine)
        influenza_povs.any? { |c| verification_state(c) == :malformed && vaccine.call(c["recordedDate"]) }
      end

      # The Report Period intersected with FLU^BGP0D37's ED-365..ED window.
      def influenza_vaccine_window(period)
        [ period.start_date, period.end_date - 365 ].max..period.end_date
      end

      # FLCONT / NMIREF / CPTREFT: from the date of birth through the period
      # end. No usable birth date gives an empty window.
      def influenza_history_window(period)
        born = self.class.parse_fhir_date(@patient["birthDate"])
        born ? born..period.end_date : (1..0)
      end

      # The code values of a CodeableConcept's codings in +system+.
      def codes_in(concept, system)
        codings_of(concept).select { |c| c["system"] == system }.map { |c| c["code"] }
      end

      # How the codes of one system agree on influenza (+flu+ is the code
      # test): :influenza when there is at least one and all are influenza,
      # :conflict when an influenza code sits beside another, else nil. Every
      # arm classifies this way, by the one system it reads; codings in other
      # systems are ignored.
      def influenza_agreement(codes, &flu)
        hits = codes.count(&flu)
        return nil if hits.zero?

        hits == codes.size ? :influenza : :conflict
      end

      def cvx_agreement(concept)
        influenza_agreement(codes_in(concept, Terminology::CVX)) { |code| Terminology.influenza_cvx?(Terminology::CVX, code) }
      end

      def cpt_agreement(concept)
        influenza_agreement(codes_in(concept, Terminology::CPT)) { |code| Terminology.influenza_cpt?(Terminology::CPT, code) }
      end

      def dx_agreement(concept)
        influenza_agreement(codes_in(concept, Terminology::ICD9)) { |code| Terminology.influenza_dx?(Terminology::ICD9, code) }
      end

      def influenza_cvx_coded?(concept) = cvx_agreement(concept) == :influenza
      def conflicting_cvx?(concept) = cvx_agreement(concept) == :conflict
      def influenza_cpt_coded?(concept) = cpt_agreement(concept) == :influenza
      def conflicting_cpt?(concept) = cpt_agreement(concept) == :conflict
      def influenza_dx_coded?(concept) = dx_agreement(concept) == :influenza
      def conflicting_dx?(concept) = dx_agreement(concept) == :conflict

      def refusal_reasons(concept)
        codings_of(concept).select { |c| c["system"] == Terminology::PCC_REFUSAL_REASON_SYSTEM }.map { |c| c["code"] }
      end

      # Every PCC refusal reason coding is N (at least one).
      def nmi_reason?(concept)
        reasons = refusal_reasons(concept)
        !reasons.empty? && reasons.all?("N")
      end

      def n_reason_coded?(concept) = refusal_reasons(concept).include?("N")

      def conflicting_reasons?(concept) = n_reason_coded?(concept) && !nmi_reason?(concept)

      # A not-done Immunization of an influenza vaccine whose status reason is
      # PCC refusal reason N (NOT MEDICALLY INDICATED).
      def nmi_influenza_refusal?(immunization)
        immunization["status"] == "not-done" && influenza_cvx_coded?(immunization["vaccineCode"]) &&
          nmi_reason?(immunization["statusReason"])
      end

      # A not-done Procedure in [BGP CPT FLU] whose status reason is PCC
      # refusal reason N (CPTREFT^BGP0UTL1). The subject already names a Patient.
      def cpt_nmi_refusal?(procedure)
        procedure["status"] == "not-done" && influenza_cpt_coded?(procedure["code"]) &&
          nmi_reason?(procedure["statusReason"])
      end

      # CPTREFT counts an N refusal even beside an R of the same code on the
      # same day. Rook does not (rook#273): another influenza Procedure that
      # is a refusal (status not-done) or whose status cannot be read
      # (unknown, absent, non-String, or outside the FHIR R4 value set),
      # shares a [BGP CPT FLU] code and a parseable performedDateTime, and is
      # not itself a clean N refusal (its pcc-refusal-reason may be R, absent
      # or unreadable). A known non-refusal
      # status (completed, entered-in-error, in-progress, and the rest of
      # the value set) is no conflict.
      def same_day_conflicting_cpt_refusal?(refusal)
        day = self.class.parse_fhir_date(refusal["performedDateTime"])
        return false unless day

        influenza_procedures.any? do |other|
          next false if other.equal?(refusal)
          next false unless other["status"] == "not-done" || unknown_dental_status?(other, PROCEDURE_STATUSES)
          next false unless shares_influenza_cpt?(refusal["code"], other["code"])
          next false unless self.class.parse_fhir_date(other["performedDateTime"]) == day

          !nmi_reason?(other["statusReason"])
        end
      end

      # Undetermined only when the shared date is in birth..period end. A
      # separate qualifying record still counts; the conflicted refusal is
      # already excluded from #influenza_evidence.
      def same_day_cpt_refusal_conflict?(history)
        influenza_procedures.any? do |r|
          cpt_nmi_refusal?(r) && same_day_conflicting_cpt_refusal?(r) &&
            history.call(r["performedDateTime"], strict: true)
        end
      end

      def shares_influenza_cpt?(left, right)
        (influenza_cpt_codes(left) & influenza_cpt_codes(right)).any?
      end

      def influenza_cpt_codes(concept)
        codes_in(concept, Terminology::CPT).select { |code| Terminology.influenza_cpt?(Terminology::CPT, code) }
      end

      # An AllergyIntolerance contraindicating an influenza vaccine with the
      # reason exactly "Anaphylaxis" (FLCONT^BGP0D37), active and confirmed.
      # FLCONT reads no status: requiring both is stricter, an owner decision
      # (docs/measures/influenza.md).
      def influenza_contraindication?(allergy)
        active_confirmed?(allergy) && influenza_cvx_coded?(allergy["code"]) &&
          reason_agreement(allergy) == :anaphylaxis
      end

      # clinicalStatus has a coding in the allergyintolerance-clinical system
      # and every coding, in any or no system, is "active"; verificationStatus
      # likewise with "confirmed". Any other shape is a no.
      def active_confirmed?(allergy)
        status_all?(allergy["clinicalStatus"], Terminology::ALLERGY_CLINICAL_SYSTEM, "active") &&
          status_all?(allergy["verificationStatus"], Terminology::ALLERGY_VERIFICATION_SYSTEM, "confirmed")
      end

      def status_all?(concept, system, wanted)
        list = concept.is_a?(Hash) ? concept["coding"] : nil
        return false unless list.is_a?(Array) && list.all?(Hash)

        list.any? { |c| c["system"] == system } && list.all? { |c| c["code"] == wanted }
      end

      # The reason codes of every reaction manifestation, in the
      # contraindication system.
      def reason_codes(allergy)
        reactions = allergy["reaction"]
        return [] unless reactions.is_a?(Array)

        reactions.flat_map do |reaction|
          manifestations = reaction.is_a?(Hash) ? reaction["manifestation"] : nil
          next [] unless manifestations.is_a?(Array)

          manifestations.flat_map { |m| codes_in(m, Terminology::IMMUNIZATION_CONTRAINDICATION_SYSTEM) }
        end
      end

      def reason_agreement(allergy)
        influenza_agreement(reason_codes(allergy)) { |code| code == "Anaphylaxis" }&.then do |a|
          a == :influenza ? :anaphylaxis : a
        end
      end

      def anaphylaxis_reasons?(allergy) = !reason_agreement(allergy).nil?
      def conflicting_reasons_of?(allergy) = reason_agreement(allergy) == :conflict

      # The Hash codings of a CodeableConcept; [] for anything else.
      def codings_of(concept)
        list = concept.is_a?(Hash) ? concept["coding"] : nil
        list.is_a?(Array) ? list.grep(Hash) : []
      end

      # :verified for an absent verificationStatus or a Hash with no +coding+
      # key (text only, or {}) or whose coding Array of Hashes has no
      # entered-in-error or refuted code; :refuted when such a code is present
      # in an Array; :malformed for any other present shape.
      def verification_state(resource)
        status = resource["verificationStatus"]
        return :verified if status.nil?
        return :malformed unless status.is_a?(Hash)
        return :verified unless status.key?("coding")

        coding = status["coding"]
        return :malformed unless coding.is_a?(Array)
        return :refuted if coding.any? { |c| c.is_a?(Hash) && REFUTED_VERIFICATION.include?(c["code"]) }

        coding.all?(Hash) ? :verified : :malformed
      end

      # Encounter-diagnosis Conditions with no verificationStatus coding of
      # entered-in-error or refuted.
      def dental_povs
        povs.reject do |c|
          codings = c.dig("verificationStatus", "coding")
          codings.is_a?(Array) && codings.any? do |coding|
            coding.is_a?(Hash) && REFUTED_VERIFICATION.include?(coding["code"])
          end
        end
      end

      # A Procedure of +system+ whose code satisfies the block and whose
      # performedDateTime is a date within +window+ (a period or Range).
      def dated_procedure?(system, window)
        dental_procedures.any? do |p, procedure_system, code|
          procedure_system == system && yield(code) &&
            (d = parse_date(p["performedDateTime"])) && window.cover?(d)
        end
      end

      def dental_ada_procedure?(window, &)
        dated_procedure?(Terminology::RPMS_DENTAL_SYSTEM, window, &)
      end

      def dental_cpt_procedure?(window, &)
        dated_procedure?(Terminology::CPT, window, &)
      end

      def dental_exam_30?(period)
        dental_exams.any? { |o| (d = obs_date(o)) && period.cover?(d) }
      end

      def dental_pov?(period, predicate)
        dental_povs.any? do |c|
          coded?(c, predicate) && (d = dental_pov_date(c)) && period.cover?(d)
        end
      end

      # Dental POVs are dated by recordedDate only; an onset date is not the
      # visit date (condition_date, which other measures use, is unchanged).
      def dental_pov_date(condition)
        parse_date(condition["recordedDate"])
      end

      # DVADA arm: a V DENTAL code accepted by DVADA^BGP0D211 on a visit that
      # is not chart review or telephone. The Procedure's encounter reference
      # must name an Encounter of this patient, of a QUALIFYING_CLASSES class,
      # with status "finished" (the visit happened), starting on the
      # Procedure's date (DENTSRVD links the V DENTAL entry to
      # its visit).
      def dvada_on_qualifying_visit?(period)
        dental_procedures.any? do |p, system, code|
          system == Terminology::RPMS_DENTAL_SYSTEM && Terminology.dvada_code?(code) &&
            (d = parse_date(p["performedDateTime"])) && period.cover?(d) &&
            qualifying_visit_on?(p.dig("encounter", "reference"), d)
        end
      end

      def qualifying_visit_on?(reference, date)
        return false unless reference.is_a?(String)

        segments = reference.sub(Population::HISTORY_SUFFIX, "").split("/").reject(&:empty?)
        return false unless segments.size >= 2 && segments[-2] == "Encounter"

        encounters.any? do |e|
          e["status"] == "finished" && e["id"] == segments.last && QUALIFYING_CLASSES.include?(e.dig("class", "code")) &&
            encounter_date(e) == date
        end
      end

      # The Encounter's IHS clinic when determined (#clinic_code_determination),
      # otherwise nil: no clinic is invented.
      def ihs_clinic_code(encounter)
        determination = clinic_determination(encounter, encounter["id"])
        determination.value if determination.determined?
      end

      # +encounter+ (or nil) contributes its first IHS clinic coding when that
      # carries a non-empty String code (any other code is no clinic, as
      # before rook#255); the clinic-code facts referencing +encounter_id+
      # contribute theirs.
      def clinic_determination(encounter, encounter_id)
        own = encounter && first_ihs_clinic_coding_in(encounter)&.dig("code")
        own = nil unless own.is_a?(String) && !own.empty?
        readings = own ? [ SupplementalFacts::Reading.new(source: SupplementalFacts::ENCOUNTER_TYPE_SOURCE, value: own) ] : []
        facts = encounter_id.is_a?(String) ? @clinic_readings.fetch(encounter_id, []) : []
        SupplementalFacts.determine(readings + facts)
      end

      # A clinic-code fact names no Encounter of this patient, or a counted
      # Encounter's clinic conflicts or is unreadable.
      def clinic_undetermined?
        return true unless (@clinic_readings.keys - @encounter_ids).empty?

        encounters.any? { |e| %i[conflict unreadable].include?(clinic_determination(e, e["id"]).status) }
      end

      # First Coding in clinic-code-system order across every +type+ concept.
      # A coding in another system is not a clinic. A non-array +type+, or a
      # non-hash concept or coding, contributes nothing and does not raise.
      def first_ihs_clinic_coding_in(encounter)
        concepts = encounter["type"]
        return nil unless concepts.is_a?(Array)

        concepts.each do |concept|
          coding = first_ihs_clinic_coding(concept)
          return coding if coding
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
      # cannot be read: extension not an Array, any Hash entry whose url is not
      # a readable string (#readable_string), zero or several Hash entries
      # with the DPST url (compared in readable UTF-8 form), a value that is
      # not a real boolean, or the entry also
      # carrying any other value[x] key or any key starting with "_value" (a
      # primitive extension on the value). Every String key and every String
      # value of that entry must be readable (#readable_string); one that is
      # not makes the flag unreadable. Encodings are checked before any
      # comparison, so nothing here raises.
      def demo_flag
        extensions = @patient["extension"]
        return nil unless extensions.is_a?(Array)

        # An entry whose url is not a readable string makes the flag unreadable
        # (issue #246); urls compare in their readable UTF-8 form.
        return nil if extensions.any? { |entry| entry.is_a?(Hash) && readable_string(entry["url"]).nil? }

        entries = extensions.select do |entry|
          entry.is_a?(Hash) && readable_string(entry["url"]) == Terminology::DEMO_PATIENT_EXT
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

      # True when the registration reads are reached: a qualifying visit in
      # the three years before period end and alive at period end. Reaching
      # them walks Patient.extension (#extension_entry) for the beneficiary
      # class and, only when that class is 01, for GPRA community.
      def registration_reads_reached?(period)
        window = (period.end << 36)..period.end
        qualifying = encounters.any? do |e|
          klass = e.dig("class", "code")
          date = encounter_date(e)
          QUALIFYING_CLASSES.include?(klass) && date && window.cover?(date)
        end
        return false unless qualifying && alive_on?(period.end)

        extension_entry(Terminology::IHS_BENEFICIARY_EXT)
        extension_entry(Terminology::GPRA_COMMUNITY_EXT) if beneficiary_class == "01"
        true
      end

      # Must raise, as the read did before rook#255, on a non-empty Hash, a
      # number or a boolean, or on an entry that is neither a Hash nor a
      # String met before the first entry with +url+ (populations.md).
      def extension_entry(url)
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

      # Shape-safe reading for the influenza path, which never raises on a
      # malformed Condition.
      def safe_condition_category(condition)
        category = condition["category"]
        concept = category.is_a?(Array) ? category.first : nil
        coding = concept.is_a?(Hash) && concept["coding"].is_a?(Array) ? concept["coding"].first : nil
        coding.is_a?(Hash) ? coding["code"] : nil
      end

      # Encounter-diagnosis Conditions of a Patient carrying an influenza
      # ICD-9 code (alone or beside another), whatever their
      # verificationStatus.
      def influenza_povs
        conditions.select do |c|
          names_patient_subject?(c) && safe_condition_category(c) == "encounter-diagnosis" &&
            !dx_agreement(c["code"]).nil?
        end
      end

      # Procedures whose +subject+ names a Patient.
      def influenza_procedures
        procedures.select { |r| names_patient_subject?(r) }
      end

      # Influenza arms only: +subject.type+, when present, must be Patient
      # (as for an Immunization's +patient.type+); trio and dental
      # attribution is unchanged.
      def names_patient_subject?(resource)
        subject = resource["subject"]
        subject.is_a?(Hash) && (subject["type"].nil? || subject["type"] == "Patient") &&
          Population.patient_reference?(subject["reference"])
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
