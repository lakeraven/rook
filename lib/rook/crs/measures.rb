# frozen_string_literal: true

require "rook/measure_definition"
require "rook/crs/terminology"

module Rook
  module Crs
    # Targets CRS 26.0. GPRA measure logic over Crs::PatientRecord objects is
    # encoded from the v25 evidence (superseded). The 26.0 text delta changes no
    # encoded rule (see the dossiers' CRS 26.0 delta). M evidence is still
    # v25.1 (superseded).
    # Each class encodes its dossier (docs/measures/) — spec §-references and
    # M-verified rules — and is exercised by the parity features
    # (features/parity/) that the #99 harness also runs against real CRS.
    module Measures
      # The measure classes, sorted by name.
      def self.measure_classes
        constants.map { |name| const_get(name, false) }
                 .select { |value| value.is_a?(Class) && value < MeasureDefinition }
                 .sort_by(&:name)
      end

      # Every CRS measure cites clauses of the ihs-crs definitions, so a MeasureReport it
      # produces names the generated FHIR Measure of that program (rook#236).
      module DefinitionProgram
        def definition_program = "ihs-crs"
      end

      # The canonical data elements (Rook::SourceCoverage::ELEMENTS) a measure
      # reads, from its class's frozen REQUIRED_ELEMENTS (rook#158). Every
      # element whose evidence can place a patient in or out of a population
      # is listed, so a missing one fails the measure closed.
      module RequiredElements
        def required_elements = self.class::REQUIRED_ELEMENTS
      end

      # PatientRecord#user_population? reads birth and death (alive at period
      # end), the IHS beneficiary class, GPRA community and qualifying visits.
      USER_POPULATION_ELEMENTS = %w[patient-demographics ihs-beneficiary-class gpra-community encounters].freeze

      # The User Population criteria (§1.2.3.1, National GPRA/GPRAMA Reporting)
      # every class encodes through PatientRecord#user_population?.
      USER_POPULATION_CRITERIA = %w[
        populations#criterion-1.2.3.1-1 populations#criterion-1.2.3.1-2
        populations#criterion-1.2.3.1-3 populations#criterion-1.2.3.1-4
      ].freeze
      # §1.2.1 age as of the beginning of the Report Period.
      AGE_AT_PERIOD_START = "populations#criterion-1.2.1-2"

      # §2.1.2.3 denominator — GPRAMA: User Pop Diabetic (dossier
      # diabetes-glycemic-control.md). NO age band.
      module UserPopDiabetic
        def in_denominator?(patient, period)
          first = patient.first_diabetes_evidence_date
          patient.user_population?(period) &&
            !first.nil? && first < period.start_date &&
            patient.visits_during(period) >= 2 &&
            (patient.diabetes_pov_visit_dates.size >= 2 || patient.diabetes_problem_list_entry?)
        end
      end

      # §2.1.2.4 numerator 2 — GPRAMA: Poor control: A1c greater (>) than 9.
      # M-verified: a patient with NO resulted A1c is NOT in this numerator
      # (HGBA1C^BGPXD2 returns not-done; opposite of the UDS/eCQM
      # convention). CPT 3046F counts as > 9.
      class PoorGlycemicControl < MeasureDefinition
        include DefinitionProgram
        include RequiredElements

        # Diabetes POVs and Problem List; A1c labs and CPT band procedures.
        REQUIRED_ELEMENTS = (USER_POPULATION_ELEMENTS + %w[diagnoses problem-list lab-results procedures]).freeze

        implements "diabetes-glycemic-control#denominator-1", release: "26.0"
        implements "diabetes-glycemic-control#numerator-2", release: "26.0"
        implements "diabetes-glycemic-control#definition-diabetes", release: "26.0"
        implements "diabetes-glycemic-control#definition-a1c", release: "26.0"
        USER_POPULATION_CRITERIA.each { |id| implements id, release: "26.0" }

        include UserPopDiabetic

        def id = "crs-v26-diabetes-poor-glycemic-control"
        def title = "Diabetes: Glycemic Control — Poor Control (A1c > 9)"
        def interpretation = "Lower is better. Numerator = most recent resulted A1c greater than 9."
        def improvement_notation = :decrease

        def in_numerator?(patient, period)
          latest = patient.latest_a1c(period)
          return false if latest.nil?
          return true if Terminology::A1C_CPT_POOR.include?(latest.cpt)

          !latest.value.nil? && latest.value > 9
        end

        def care_gap?(patient, period)
          in_numerator?(patient, period)
        end

        def gap_reason(patient, period)
          latest = patient.latest_a1c(period)
          format("Most recent A1c evidence (%s) shows poor control (> 9)", latest.date)
        end
      end

      # Good control — A1c < 8 (§2.1.2.4 numerator 4; non-GPRA). CPT 3044F
      # and 3051F count in the < 8 numerator (§2.1.2.5).
      class GoodGlycemicControl < MeasureDefinition
        include DefinitionProgram
        include RequiredElements

        # Diabetes POVs and Problem List; A1c labs and CPT band procedures.
        REQUIRED_ELEMENTS = (USER_POPULATION_ELEMENTS + %w[diagnoses problem-list lab-results procedures]).freeze

        implements "diabetes-glycemic-control#denominator-1", release: "26.0"
        implements "diabetes-glycemic-control#numerator-4", release: "26.0"
        implements "diabetes-glycemic-control#definition-diabetes", release: "26.0"
        implements "diabetes-glycemic-control#definition-a1c", release: "26.0"
        USER_POPULATION_CRITERIA.each { |id| implements id, release: "26.0" }

        include UserPopDiabetic

        def id = "crs-v26-diabetes-good-glycemic-control"
        def title = "Diabetes: Glycemic Control — Good Control (A1c < 8)"
        def interpretation = "Higher is better. Numerator = most recent resulted A1c below 8."

        def in_numerator?(patient, period)
          latest = patient.latest_a1c(period)
          return false if latest.nil?
          return true if Terminology::A1C_CPT_GOOD.include?(latest.cpt)

          !latest.value.nil? && latest.value < 8
        end

        def care_gap?(patient, period)
          !in_numerator?(patient, period)
        end

        def gap_reason(_patient, _period)
          "No resulted A1c below 8 in the measurement period"
        end
      end

      # GPRA: Controlling High Blood Pressure — Million Hearts / NQF 0018
      # (§2.6.2; dossier controlling-high-blood-pressure.md). User Population
      # 18–85 with hypertension diagnosed during the period or the year
      # prior, excluding ESRD-ever and current pregnancy. Numerator: last BP
      # of the period < 140/90, same-day tie-break preferring the controlled
      # reading. Only readings on an encounter Rook can resolve count
      # (§2.6.2.5 exclusions apply to it); an unresolved in-period reading
      # dated after the last resolved one fails the numerator closed (rook#251).
      class ControllingHighBloodPressure < MeasureDefinition
        include DefinitionProgram
        include RequiredElements

        # Hypertension and ESRD diagnoses; the hypertension Problem List
        # entries; BP readings; the pregnancy-status Observation the
        # current-pregnancy exclusion reads.
        REQUIRED_ELEMENTS = (USER_POPULATION_ELEMENTS + %w[diagnoses problem-list vital-signs pregnancy-status]).freeze

        implements "controlling-high-blood-pressure-million-hearts#denominator-1", release: "26.0"
        implements "controlling-high-blood-pressure-million-hearts#numerator-1", release: "26.0"
        implements "controlling-high-blood-pressure-million-hearts#definition-age", release: "26.0"
        implements "controlling-high-blood-pressure-million-hearts#definition-hypertension", release: "26.0"
        implements "controlling-high-blood-pressure-million-hearts#definition-esrd", release: "26.0"
        implements "controlling-high-blood-pressure-million-hearts#definition-pregnancy-definition", release: "26.0"
        implements "controlling-high-blood-pressure-million-hearts#definition-bp-values", release: "26.0"
        USER_POPULATION_CRITERIA.each { |id| implements id, release: "26.0" }

        def id = "crs-v26-controlling-high-blood-pressure"
        def title = "Controlling High Blood Pressure — Million Hearts"
        def interpretation = "Higher is better. Numerator = last BP of the period below 140/90."

        def in_denominator?(patient, period)
          age = patient.age_on(period.end)
          window = (period.start_date << 12)..period.end
          patient.user_population?(period) &&
            age >= 18 && age <= 85 &&
            patient.hypertension_dx_in?(window) &&
            !patient.esrd_ever? &&
            !patient.currently_pregnant_during?(period)
        end

        def in_numerator?(patient, period)
          return false if patient.unplaced_bp_after_last_placed?(period)

          patient.last_day_bps(period).any? do |bp|
            !bp[:systolic].nil? && !bp[:diastolic].nil? &&
              bp[:systolic] < 140 && bp[:diastolic] < 90
          end
        end

        def care_gap?(patient, period)
          !in_numerator?(patient, period)
        end

        def gap_reason(patient, period)
          return "Most recent blood pressure is not placed on a known visit" if patient.unplaced_bp_after_last_placed?(period)

          patient.last_day_bps(period).empty? ? "No blood pressure recorded in the measurement period" : "Most recent blood pressure not controlled (below 140/90)"
        end
      end

      # GPRA: Depression Screening (§2.5.4; dossier depression-screening.md).
      # One numerator definition — screened for depression OR diagnosed with
      # a mood disorder (two visits) during the period, refusals excluded —
      # applied per User Population age stratum (12–17 and 18+).
      class DepressionScreening < MeasureDefinition
        include DefinitionProgram
        include RequiredElements

        # Screening and BH observations; screening and mood-disorder POVs;
        # screening CPT procedures.
        REQUIRED_ELEMENTS = (USER_POPULATION_ELEMENTS + %w[diagnoses screenings procedures]).freeze

        implements "depression-screening#denominator-3", release: "26.0"
        implements "depression-screening#denominator-4", release: "26.0"
        implements "depression-screening#numerator-1", release: "26.0"
        implements "depression-screening#definition-depression-screening", release: "26.0"
        implements "depression-screening#definition-mood-disorders", release: "26.0"
        USER_POPULATION_CRITERIA.each { |id| implements id, release: "26.0" }
        implements AGE_AT_PERIOD_START, release: "26.0"

        def initialize(age_range:, stratum_label:, **options)
          super(**options)
          @age_range = age_range
          @stratum_label = stratum_label
        end

        attr_reader :stratum_label

        # The cited User Population denominator of this age range (12 through 17, 18 and older);
        # nil for any other range, which a MeasureReport refuses.
        def denominator_clause
          if @age_range == (12..17) then "depression-screening#denominator-3"
          elsif @age_range == (18..) then "depression-screening#denominator-4"
          end
        end

        def id = "crs-v26-depression-screening-#{@stratum_label.downcase.tr(' +', '-')}"
        def title = "Depression Screening (#{@stratum_label})"
        def interpretation = "Higher is better. Numerator = screened for depression or diagnosed with a mood disorder."

        # GPRA strata age at the report period start. BGP0D25 tag IA (CRS 26.0):
        # BGPAGEB=$$AGE^AUPNPAT(DFN,BGPBDATE); BGPACTUP with BGPAGEB>11 and
        # BGPAGEB<18 is 12-17, and BGPAGEB>17 is 18+.
        def in_denominator?(patient, period)
          patient.user_population?(period) && @age_range.cover?(patient.crs_age_on(period.start_date))
        end

        def in_numerator?(patient, period)
          patient.depression_screened?(period) || patient.mood_disorder_visits(period) >= 2
        end

        def care_gap?(patient, period)
          !in_numerator?(patient, period)
        end

        def gap_reason(_patient, _period)
          "No depression screening or mood disorder diagnosis in the measurement period"
        end
      end

      # Care-gap text shared by the dental measures: a patient outside the
      # numerator with an undated dental record is undetermined, not absent.
      module DentalGapReason
        def gap_reason(patient, period)
          case patient.undetermined_dental_reason(dental_key, period)
          when :undated
            "A dental record has no date; cannot determine whether #{gap_subject} in the measurement period"
          when :status_unknown
            "A dental record's status is unknown; cannot determine whether #{gap_subject} in the measurement period"
          when :unlinked
            "A dental code's visit could not be confirmed; cannot determine whether #{gap_subject} in the measurement period"
          else
            absence_reason
          end
        end
      end

      # GPRA: Access to Dental Services (§2.2.1; dossier dental.md). User
      # Population, no age limit (BGP0D21 I9: `I '$G(BGPACTUP) S BGPSTOP=1 Q`);
      # numerator: a documented dental visit in the period
      # (DENTSRVD^BGP0D211).
      class DentalAccess < MeasureDefinition
        include DefinitionProgram
        include RequiredElements

        # Dental visit POVs; PCC exam 30 observations; V DENTAL and CPT procedures.
        REQUIRED_ELEMENTS = (USER_POPULATION_ELEMENTS + %w[diagnoses screenings procedures]).freeze

        implements "access-to-dental-services#denominator-1", release: "26.0"
        implements "access-to-dental-services#numerator-1", release: "26.0"
        implements "access-to-dental-services#definition-documented-dental-visit", release: "26.0"
        USER_POPULATION_CRITERIA.each { |id| implements id, release: "26.0" }

        include DentalGapReason

        def dental_key = :access
        def id = "crs-v26-dental-access"
        def title = "Access to Dental Services"
        def interpretation = "Higher is better. Numerator = documented dental visit during the Report Period."

        def in_denominator?(patient, period)
          patient.user_population?(period)
        end

        def in_numerator?(patient, period)
          patient.dental_visit_documented?(period)
        end

        def care_gap?(patient, period)
          !in_numerator?(patient, period)
        end

        def gap_subject = "a dental visit was documented"
        def absence_reason = "No documented dental visit in the measurement period"
      end

      # GPRA: Dental Sealants (§2.2.2; dossier dental.md). User Population
      # ages 2-15: I10^BGP0D3 BGPD7 is `BGPAGEB>1,BGPAGEB<16` with
      # BGPAGEB=$$AGE^AUPNPAT(DFN,BGPBDATE) (BGP0D1), the CRS age at the
      # period start. Numerator: an intact sealant (I10/I101^BGP0D3,
      # SEAL/SEALR/SEALDEV^BGP0D3A).
      class DentalSealants < MeasureDefinition
        include DefinitionProgram
        include RequiredElements

        # V DENTAL and CPT sealant procedures.
        REQUIRED_ELEMENTS = (USER_POPULATION_ELEMENTS + %w[procedures]).freeze

        implements "dental-sealants#denominator-1", release: "26.0"
        implements "dental-sealants#numerator-1", release: "26.0"
        implements "dental-sealants#definition-intact-dental-sealant", release: "26.0"
        USER_POPULATION_CRITERIA.each { |id| implements id, release: "26.0" }
        implements AGE_AT_PERIOD_START, release: "26.0"

        include DentalGapReason

        def dental_key = :sealants
        def id = "crs-v26-dental-sealants"
        def title = "Dental Sealants"
        def interpretation = "Higher is better. Numerator = at least one intact dental sealant."

        def in_denominator?(patient, period)
          patient.user_population?(period) && (2..15).cover?(patient.crs_age_on(period.start_date))
        end

        def in_numerator?(patient, period)
          patient.intact_sealant?(period)
        end

        def care_gap?(patient, period)
          !in_numerator?(patient, period)
        end

        def gap_subject = "an intact dental sealant was documented"
        def absence_reason = "No intact dental sealant documented"
      end

      # GPRA: Topical Fluoride (§2.2.3; dossier dental.md). User Population
      # ages 1-15: I11^BGP0D3 BGPD2 is `BGPAGEB>0,BGPAGEB<16` (CRS age at the
      # period start). Numerator: one or more topical fluoride applications
      # in the period (TF^BGP0D3A; I11^BGP0D3 BGPN3 is the TF count > 0).
      class TopicalFluoride < MeasureDefinition
        include DefinitionProgram
        include RequiredElements

        # Topical fluoride POVs; V DENTAL and CPT procedures.
        REQUIRED_ELEMENTS = (USER_POPULATION_ELEMENTS + %w[diagnoses procedures]).freeze

        implements "topical-fluoride#denominator-1", release: "26.0"
        implements "topical-fluoride#numerator-1", release: "26.0"
        implements "topical-fluoride#definition-topical-fluoride-application", release: "26.0"
        USER_POPULATION_CRITERIA.each { |id| implements id, release: "26.0" }
        implements AGE_AT_PERIOD_START, release: "26.0"

        include DentalGapReason

        def dental_key = :fluoride
        def id = "crs-v26-topical-fluoride"
        def title = "Topical Fluoride"
        def interpretation = "Higher is better. Numerator = one or more topical fluoride applications during the Report Period."

        def in_denominator?(patient, period)
          patient.user_population?(period) && (1..15).cover?(patient.crs_age_on(period.start_date))
        end

        def in_numerator?(patient, period)
          patient.topical_fluoride?(period)
        end

        def care_gap?(patient, period)
          !in_numerator?(patient, period)
        end

        def gap_subject = "a topical fluoride application was received"
        def absence_reason = "No topical fluoride application in the measurement period"
      end

      # GPRA: Influenza Immunization (§2.3.1; dossier influenza.md). User
      # Population in three strata (I12^BGP0D3): 6 months through 17 years
      # (BGPD13: BGPAIM>5, BGPAGEB<18), 18 and older (BGPD16: BGPAGEB>17) and
      # 65 and older (BGPD7: BGPAGEB>64), all with BGPAGEB the CRS age at the
      # period start. A patient with no usable birth date is in no stratum.
      # Active Clinical denominators 1 and 2 are not encoded. One numerator: an influenza
      # vaccine in the vaccine window, an Anaphylaxis contraindication, or an
      # NMI refusal (an Immunization via NMIREF^BGP0UTL1, or a CPT Procedure
      # via CPTREFT^BGP0UTL1; FLU^BGP0D37 returns 1 or 3).
      class InfluenzaImmunization < MeasureDefinition
        include DefinitionProgram
        include RequiredElements

        # Influenza POVs; Anaphylaxis contraindications (AllergyIntolerance);
        # CPT vaccines and refusals; Immunizations.
        REQUIRED_ELEMENTS = (USER_POPULATION_ELEMENTS + %w[diagnoses allergies procedures immunizations]).freeze

        implements "influenza#denominator-3", release: "26.0"
        implements "influenza#denominator-4", release: "26.0"
        implements "influenza#denominator-5", release: "26.0"
        implements "influenza#numerator-1", release: "26.0"
        (1..4).each { |n| implements "influenza#patient-list-#{n}", release: "26.0" }
        implements "influenza#definition-influenza-vaccine", release: "26.0"
        implements "influenza#definition-contraindication-to-influenza-vaccine", release: "26.0"
        USER_POPULATION_CRITERIA.each { |id| implements id, release: "26.0" }
        implements AGE_AT_PERIOD_START, release: "26.0"

        STRATA = {
          pediatric: { id: "crs-v26-influenza-6mo-17", label: "6 months-17", denominator: "influenza#denominator-3" },
          adult: { id: "crs-v26-influenza-18-plus", label: "18+", denominator: "influenza#denominator-4" },
          elderly: { id: "crs-v26-influenza-65-plus", label: "65+", denominator: "influenza#denominator-5" }
        }.freeze

        def initialize(stratum:, **options)
          super(**options)
          raise ArgumentError, "unknown influenza stratum: #{stratum.inspect}" unless STRATA.key?(stratum)

          @stratum = stratum
        end

        attr_reader :stratum

        def id = STRATA.fetch(@stratum).fetch(:id)

        # The cited User Population denominator of this stratum (ages 6 months to 17 years, 18 years
        # and older, 65 years and older).
        def denominator_clause = STRATA.fetch(@stratum).fetch(:denominator)
        def title = "Influenza Immunization (#{STRATA.fetch(@stratum).fetch(:label)})"
        def interpretation = "Higher is better. Numerator = influenza vaccine, Anaphylaxis contraindication or NMI refusal documented."

        def in_denominator?(patient, period)
          return false unless patient.user_population?(period)
          return false unless patient.birth_date_known?

          age = patient.crs_age_on(period.start_date)
          case @stratum
          when :pediatric
            months = patient.crs_age_in_months_on(period.start_date)
            !months.nil? && months >= 6 && age <= 17
          when :elderly then age >= 65
          else age >= 18
          end
        end

        def in_numerator?(patient, period)
          patient.influenza_vaccinated_or_excepted?(period)
        end

        def care_gap?(patient, period)
          !in_numerator?(patient, period)
        end

        def gap_reason(patient, period)
          if patient.undetermined_influenza_evidence?(period)
            "An influenza record has no parseable date, an unknown status or conflicting codings or a same-day conflicting CPT refusal, " \
              "an Immunization is not coded in CVX, or a POV verificationStatus is malformed; " \
              "cannot determine whether an influenza vaccine, contraindication or NMI refusal was documented"
          else
            "No influenza vaccine, contraindication or NMI refusal documented"
          end
        end
      end
    end
  end
end
