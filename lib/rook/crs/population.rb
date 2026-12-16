# frozen_string_literal: true

require "date"

require "rook/crs/terminology"
require "rook/crs/fact_determination"
require "rook/source_descriptor"
require "rook/site_profile"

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

      # Counted Encounters carrying the undetermined marker whose subject
      # resolves to no Patient in the set. They cannot be attributed, so any
      # patient could be affected.
      attr_reader :unattributed_undetermined_encounters

      # Supplemental-fact Observations that were not read: not on a
      # :supplemental source in +sources:+, a fact name outside
      # SupplementalFacts::FACT_NAMES, or a subject.reference that does not
      # name type Patient (see .typed_reference_id) or names no Patient in the set.
      attr_reader :ignored_supplemental_facts

      # +sources:+ is an Array of Rook::SourceDescriptor with distinct ids: the
      # feeds the resources came from. A supplemental-fact Observation is read
      # only when its meta.source names one of them on the :supplemental
      # channel (rook#255).
      def initialize(resources, sources: [])
        @sources = index_sources(sources)
        @unattributed_undetermined_encounters = 0
        @ignored_supplemental_facts = 0
        @records = build_records(resources)
      end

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
          "Observation" => :add_observation, "Procedure" => :add_procedure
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
      def subject_id(resource)
        self.class.reference_id(resource.dig("subject", "reference") || resource.dig("beneficiary", "reference"))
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
        extensions = SupplementalFacts.hashes(@patient["extension"]).select { |e| e["url"] == url }.map do |e|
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

      # The beneficiary class only when determined, otherwise nil.
      def beneficiary_class
        determination = fact_determination("beneficiary-class")
        determination.value if determination.determined?
      end

      # True only when GPRA community residency is determined as true.
      def gpra_community?
        fact_determination("gpra-community").value == true
      end

      # -- Population bases (populations.md; spec §1.2.2–1.2.3) --------------

      # User Population (National GPRA): seen at least once in the three
      # years prior to period end via an ambulatory / hospitalization /
      # telemedicine visit; alive at period end; AI/AN (Beneficiary 01);
      # GPRA community residency. A patient with a fact its sources could not
      # determine (#undetermined_facts, e.g. a clinic-code fact naming no
      # Encounter of theirs) is held out, so never in it.
      def user_population?(period)
        return false unless undetermined_facts.empty?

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
        ref = Population.reference_id(observation.dig("encounter", "reference"))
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

      private

      DENTAL_EXAM_STATUSES = %w[final amended corrected].freeze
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
