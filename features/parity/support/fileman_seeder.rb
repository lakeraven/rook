# frozen_string_literal: true

require "date"
require_relative "crs_twin"
require_relative "lab_taxonomy_setup"

module ParityHarness
  # Seeds canonical RPMS records into the CRS twin (#99 P2, rook#142) through
  # rpms-rpc's symbolic APIs over stock RPCs, and through nothing else:
  # Registration.register (AGG ADD NEW PATIENT) as the registration persona,
  # Encounter.save (BEHOENPC SAVE), Problem.add (BGOPROB SET) and
  # Measurement.add (BGOVMSR SET) as the provider, DDR FILER for a
  # problem's DATE ENTERED on the disposable twin, Problem.delete (BGOPROB
  # DEL) to roll a planted problem back, and DDR reads for lookups and
  # read-back. Lakeraven authors no M and the harness runs no direct-mode M,
  # so FileMan's input transforms and cross-references fire inside RPMS's own
  # entry points and BGP sees real PCC data. Both seed_lab (V LAB, no stock RPC
  # files it) and seed_problem's DATE ENTERED (.08, not an argument of
  # Problem.add) call DDR FILER without the `E` flag, so the values are filed
  # as internal values. seed_dental (V DENTAL) and seed_exam (V EXAM) are the
  # same posture (rook#150): no stock RPC files either, so each is one DDR
  # FILER ADD as the provider, read back with DDR GETS ENTRY.
  #
  # A date of death goes through DDR FILER on PATIENT .351 as the registration
  # persona because no AG window files it, and only onto a harness chart.
  #
  # Every seed that is refused, or that names something the twin does not
  # have, raises SeedRejected and sends nothing after it — a rejected seed
  # must never look planted. A seed_lab read-back rejection leaves the filed
  # row on the disposable twin. DATE ENTERED is not an argument of Problem.add,
  # so DDR FILER writes it afterwards and the diagnosis pointer is read back.
  # Any failure after the add is rolled back through BGOPROB DEL. When that
  # delete does not succeed, or when it raises, SeedRejected names the
  # original failure and says the problem remains on the twin; a raised
  # delete also names that error. Problem.add reporting success without an
  # integer problem IEN is SeedRejected: rollback has nothing to remove.
  # A Problem.add reply that is not success but carries an integer IEN is
  # rolled back the same way, and the message names the refusal. rpms-rpc
  # answers that way, { success: false, ien: <saved ien>, error: :not_filed },
  # when BGOPROB SET saved the entry and its read-back did not verify. A
  # failed add without an integer IEN raises SeedRejected and sends no
  # delete. DATE ENTERED (.08) verifies only when the internal value, after
  # strip, equals fm_date(entered).to_s; anything else is a mismatch naming
  # the raw value. A #9000011 read-back (.08 or .01) with stray, altered or
  # malformed set does not verify.
  #
  # A purpose of visit seeded here is also a problem-list entry: BEHOENPC SAVE
  # reuses the patient's undeleted problem for the concept, and a POV whose
  # concept has no seeded problem makes RPMS file a problem-list entry of its
  # own (status Episodic, date entered the seeding day). seed_pov reports the
  # problem it was linked to. When problem_ien is given and the linked problem
  # IEN differs, SeedRejected names the ICD code, the visit IEN, the linked
  # problem IEN and the expected problem IEN, and says the V POV remains on
  # the twin. A filed diagnosis with a non-empty additional list is
  # SeedRejected, naming those extra ICD codes. BGOPROB SET never dedupes.
  class FilemanSeeder
    class SeedRejected < StandardError; end

    PATIENT_PREFIX = "ZZROOKPARITY,"
    NARRATIVE = "ROOK PARITY SEED"

    BENEFICIARY_FILE = "9999999.25"
    COMMUNITY_FILE = "9999999.05"
    HOSPITAL_LOCATION_FILE = "44"
    PATIENT_FILE = "2"
    ICD_FILE = "80"
    ID_FORMAT = /\A[A-Z0-9]+(-[A-Z0-9]+)*\z/
    # A SNOMED CT concept id as RPMS files it: 6 to 18 digits, no leading zero.
    # Defined here so seed_problem does not depend on ParityPopulation.
    SNOMED_CT = /\A[1-9]\d{5,17}\z/
    # DDR GETS ENTRY DATA flags. When one is set, a #9000011 read-back does not verify.
    REPLY_UNTRUSTED = %i[stray altered malformed].freeze
    IHS_PATIENT_FILE = "9000001"
    V_LAB_FILE = "9000010.09"
    V_DENTAL_FILE = "9000010.05"
    V_EXAM_FILE = "9000010.13"
    ADA_FILE = "9999999.31"
    IMMUNIZATION_FILE = "9999999.14"
    V_IMMUNIZATION_FILE = "9000010.11"
    CONTRAINDICATION_FILE = "9002084.11"
    CONTRA_REASON_FILE = "9002084.81"
    REFUSAL_FILE = "9000022"
    REFUSAL_TYPE_FILE = "9999999.73"
    # The CVX code as the population carries it, and the PCC REASON NOT DONE
    # codes (#9000022 field .07). Defined here so the seeder does not depend
    # on ParityPopulation.
    CVX_CODE = /\A[1-9]\d{0,2}\z/
    REFUSAL_REASONS = %w[R N F P U S].freeze
    REFUSAL_TYPE_NAME = "IMMUNIZATION"
    EXAM_FILE = "9999999.15"
    LAB_TEST_FILE = "60"
    LAB_LOINC_FILE = "95.3"
    V_MEASUREMENT_FILE = "9000010.01"
    # Abbreviation => the unit BGOVMSR SET does not transmit (rpms-rpc still
    # requires units:) and, for a scored instrument, the inclusive total.
    # BP's value is "<systolic>/<diastolic>": both unsigned integers without
    # leading zeros, and systolic greater than diastolic. PHQ values are integers.
    MEASUREMENT_TYPES = {
      "BP" => { units: "mmHg", pattern: /\A[1-9]\d*\/[1-9]\d*\z/ }.freeze,
      "PHQ9" => { units: "score", range: 0..27 }.freeze,
      "PHQ2" => { units: "score", range: 0..6 }.freeze
    }.freeze

    def initialize(twin)
      @twin = twin
      @visits = {}
    end

    # @return [Integer] DFN of the created patient
    def seed_patient(id:, sex:, dob:, beneficiary: "01", community: nil)
      # AG files the name stripped and upper-cased; an id in any other form would
      # pass the exact-name review and then file a second chart.
      raise SeedRejected, "patient id #{id.inspect} must be upper-case letters and digits, with single hyphens between" unless id.to_s.match?(ID_FORMAT)

      @twin.as_registration do
        # Synthetic patients carry no SSN; AG wants the reason instead
        # (N: no SSN assigned).
        attrs = { name: PATIENT_PREFIX + id, sex: sex, dob: dob, no_ssn_reason: "N",
                  # Harness patients share a surname and dates of birth, which AG's name/DOB
                  # lookup reports as candidates. The override stands on the exact-name review
                  # below: an id already on the twin never reaches the add.
                  allow_duplicate: true,
                  classification: lookup_ien(BENEFICIARY_FILE, "C", beneficiary, "beneficiary code") }
        if community.to_s.empty?
          # no community, so no history entry for it
        else
          attrs[:community_ien] = lookup_ien(COMMUNITY_FILE, "B", community.to_s, "community")
          attrs[:community_since] = :birth
        end

        reject_existing_patient(attrs[:name])

        result = RpmsRpc::Registration.register(attrs)
        raise SeedRejected, "registration of #{attrs[:name]} had no reply" if result.nil?
        raise SeedRejected, "registration of #{attrs[:name]} refused: #{describe(result)}" unless result[:success]

        Integer(result.fetch(:dfn))
      end
    end

    # DATE OF DEATH (PATIENT #2, .351). One DDR FILER edit as the registration
    # persona: AG's registration update does not offer the field. The chart
    # must already be a harness patient, with no date of death on file. The
    # date must not fall before the date of birth, and a date after today is
    # refused before any twin call. A refused filer stops before the
    # read-back, so a rejection never looks planted. A read-back failure
    # leaves the filed date named in the message, so it cannot be mistaken
    # for nothing written.
    # @return [Date] the date filed
    def seed_death(dfn:, date:)
      chart = require_death_args(dfn, date)
      @twin.as_registration do
        refuse_unseedable_death(chart, date)
        file_death(chart, date)
        read_back_death(chart, date)
        date
      end
    end

    # @return [Integer] visit IEN. service_category: "A" ambulatory, "H"
    # hospitalization, ...; clinic: RPMS clinic stop code. The visit goes at the
    # location that carries the stop; the harness creates no locations.
    def seed_visit(dfn:, date:, service_category: "A", clinic: "01")
      @twin.as_provider do |cia|
        visit = { dfn: Integer(dfn), location_ien: location_for_clinic(clinic.to_s, date), datetime: fm_datetime(date),
                  service_category: service_category, provider_duz: cia.duz }
        result = save_encounter(visit, [])
        raise SeedRejected, "visit for clinic #{clinic} refused: #{describe(result)}" unless result[:success]

        ien = Integer(result.fetch(:visit_ien))
        @visits[ien] = visit
        ien
      end
    end

    # Adds a purpose of visit to a visit this seeder opened.
    # snomed_ct must be a String matching SNOMED_CT. Anything else raises
    # ArgumentError before any RPC, the same check seed_problem uses.
    # problem_ien is optional. nil passes. An Integer, or a String of decimal
    # digits, is accepted and compared as an Integer. Anything else raises
    # ArgumentError before any RPC, naming the value with inspect. After the
    # read-back checks — a missing problem-list link is still rejected first —
    # a given problem_ien that differs raises SeedRejected naming the ICD code,
    # the visit IEN, the linked problem IEN and the expected problem IEN, and
    # saying the V POV remains on the twin.
    # @return [Hash] { ien:, problem_ien: } the V POV and the problem-list entry
    # BEHOENPC linked it to
    def seed_pov(visit_ien:, dfn:, icd_code:, snomed_ct:, problem_ien: nil)
      require_snomed_ct(snomed_ct, "POV")
      expected_problem = expected_problem_ien(problem_ien)
      visit = @visits[Integer(visit_ien)]
      raise SeedRejected, "visit #{visit_ien} was not seeded by this seeder" if visit.nil?
      raise SeedRejected, "visit #{visit_ien} belongs to patient #{visit[:dfn]}, not #{dfn}" unless visit[:dfn] == Integer(dfn)

      @twin.as_provider do
        icd = lookup_icd(icd_code)
        diagnosis = { icd: icd.fetch(:code), snomed: snomed_ct.to_s, narrative: NARRATIVE, primary: true }
        result = save_encounter(visit, [ diagnosis ])
        filed = Array(result[:diagnoses]).first
        # A V POV read back with no problem link is success false, error
        # :partial. That rejection is the check below, ahead of a problem_ien
        # mismatch, not a generic refusal.
        unless result[:success] || (filed && filed[:problem_ien].to_s.empty?)
          raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} refused: #{describe(result)}"
        end

        unless Integer(result[:visit_ien].to_s, exception: false) == Integer(visit_ien.to_s)
          raise SeedRejected, "POV #{icd_code} was saved onto visit #{result[:visit_ien].inspect}, not visit #{visit_ien}"
        end

        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} was not read back" if filed.nil?
        # BEHOENPC files the ICD the SNOMED concept maps to. Compare that with
        # the #80 .01 spelling lookup_icd resolved (I10 is I10. on the twin).
        filed_icd = filed[:icd].to_s
        unless filed_icd == icd.fetch(:code)
          raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} filed as #{filed[:icd]}, expected #{icd.fetch(:code)}"
        end
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} has no problem-list link" if filed[:problem_ien].to_s.empty?
        reject_extra_diagnoses(filed, icd_code, visit_ien)
        reject_mismatched_problem(filed, icd_code, visit_ien, expected_problem)

        { ien: Integer(filed.fetch(:ien)), problem_ien: Integer(filed.fetch(:problem_ien)) }
      end
    end

    # Nil when the type and value may be filed; otherwise the refusal reason.
    # seed_measurement raises that reason, and SeedRenderer uses the same rule.
    def self.measurement_refusal(type, value)
      spec = MEASUREMENT_TYPES[type] if type.is_a?(String)
      return "unknown measurement type #{type.inspect}" if spec.nil?
      return if measurement_accepted?(value, spec)

      "#{type} value #{value.inspect} is not valid; #{type} accepts #{accepted_measurement_description(spec)}"
    end

    class << self
      private

      def measurement_accepted?(value, spec)
        if spec.key?(:range)
          value.is_a?(Integer) && spec[:range].cover?(value)
        else
          value.is_a?(String) && value.match?(spec.fetch(:pattern)) && systolic_greater_than_diastolic?(value)
        end
      end

      def accepted_measurement_description(spec)
        if spec.key?(:range)
          "an Integer in #{spec[:range]}"
        else
          "a \"systolic/diastolic\" string of unsigned integers without leading zeros, " \
            "with systolic greater than diastolic"
        end
      end

      # Pattern has already required one slash and two integers without leading zeros.
      def systolic_greater_than_diastolic?(value)
        systolic, diastolic = value.split("/", 2).map { |part| Integer(part, 10) }
        systolic > diastolic
      end
    end

    # Files one V MEASUREMENT (#9000010.01) on a visit this seeder opened.
    # BGOVMSR SET is the stock PCC measurement RPC; its event date (1201) is
    # the filing time, and CRS reads V MEASUREMENT by the visit
    # (^AUPNVMSR("AD",visit)) and by visit date ("AA" index), so the seed
    # counts on the visit's date. A refused type or value raises SeedRejected
    # with measurement_refusal's reason before the visit check and before any
    # twin call.
    # @return [Integer] V MEASUREMENT ien
    def seed_measurement(visit_ien:, dfn:, type:, value:)
      reason = self.class.measurement_refusal(type, value)
      raise SeedRejected, reason if reason

      spec = MEASUREMENT_TYPES.fetch(type)
      visit = @visits[Integer(visit_ien)]
      raise SeedRejected, "visit #{visit_ien} was not seeded by this seeder" if visit.nil?
      raise SeedRejected, "visit #{visit_ien} belongs to patient #{visit[:dfn]}, not #{dfn}" unless visit[:dfn] == Integer(dfn)

      @twin.as_provider do
        filed = RpmsRpc::Measurement.add(Integer(dfn), Integer(visit_ien), type, value.to_s, units: spec.fetch(:units))
        unless filed && filed[:success]
          raise SeedRejected, "measurement #{type} on visit #{visit_ien} refused: #{describe(filed)}"
        end

        ien = Integer(filed.fetch(:ien))
        read_back_measurement(ien, type: type, value: value.to_s, visit_ien: visit_ien, dfn: dfn)
        ien
      end
    end

    # Files one V LAB (#9000010.09) result on a visit this seeder opened.
    # BGP reads ^AUPNVLAB("AE",patient,inverse VISIT date,...), so the visit's
    # date is what CRS counts; the collection time filed from +resulted+ does
    # not choose which visit the result is attributed to.
    #
    # Guards raise SeedRejected before any RPC, in this order: the visit must
    # be one this seeder opened and belong to the patient; the LOINC must be
    # a key of LabTaxonomySetup::TESTS, and the message names that row's
    # laboratory test and LOINC; a nil +value+ files no .04 and the read-back
    # requires that .04 key present with internal nil or "" (on the live twin
    # a requested empty field comes back present with internal ""; a missing
    # key is a malformed reply and raises SeedRejected naming the lab and the
    # field); an empty or whitespace-only +value+, one with
    # leading or trailing whitespace, or one containing "^" is rejected
    # naming the lab; +resulted+ that is not a Time or DateTime (a Date, a
    # String) is rejected naming the lab; a +resulted+ whose FileMan calendar
    # date differs from the visit date is rejected naming the lab and both
    # dates. A non-nil value keeps the .04 rules: the field is filed and read
    # back equal to the value. The 95.3 entry and the file-60 test for that
    # LOINC are looked up by exact match; a missing one means lab setup has
    # not run. A filer that answers success with no resolved V LAB IEN raises
    # SeedRejected naming the lab. FileMan time is HHMMSS with trailing zeros
    # dropped (2025-05-01 09:00 is "3250501.09").
    # @return [Integer] V LAB IEN
    def seed_lab(visit_ien:, dfn:, loinc:, value:, resulted:)
      visit = seeded_visit(visit_ien, dfn)

      spec = LabTaxonomySetup::TESTS[loinc.to_s]
      raise SeedRejected, "no harness laboratory test for LOINC #{loinc}" unless spec

      @lab_label = "#{spec[:test_name]} (#{loinc})"
      refuse_lab_value(value)
      unless resulted.is_a?(Time) || resulted.is_a?(DateTime)
        raise SeedRejected, "lab #{lab_name} resulted is not a Time or DateTime"
      end

      visit_day = visit[:datetime].to_s[/\A\d{7}/]
      result_day = fm_date(resulted).to_s
      if visit_day != result_day
        raise SeedRejected, "lab #{lab_name} resulted #{result_day}, not visit date #{visit_day}"
      end

      @twin.as_provider do
        test_ien, loinc_ien = harness_lab_pointers(spec.merge(loinc: loinc.to_s))
        file_v_lab(test_ien: test_ien, loinc_ien: loinc_ien, dfn: dfn, visit_ien: visit_ien, value: value, resulted: resulted)
      end
    end

    # V DENTAL (#9000010.05): .01 the ADA (#9999999.31) entry whose .01 is
    # exactly +code+ (the four-digit RPMS Dental code, "0180"), .02 the
    # patient, .03 the visit. One DDR FILER ADD as the provider, read back on
    # .01/.02/.03 with flags "I". The visit must be one this seeder opened for
    # that patient, and the code exactly one ADA entry (a prefix is not a
    # match, a repeated code is not one entry); otherwise SeedRejected before
    # any write. A read-back that differs is SeedRejected and leaves the
    # filed row on the disposable twin.
    # @return [Integer] V DENTAL IEN
    def seed_dental(visit_ien:, dfn:, code:)
      seeded_visit(visit_ien, dfn)
      @twin.as_provider do
        ada = exact_indexed(ADA_FILE, "B", code.to_s)
        raise SeedRejected, "no ADA code #{code} on the twin" if ada.nil?

        file_v_visit_fact(V_DENTAL_FILE, "V DENTAL #{code}", ada[:ien], dfn, visit_ien)
      end
    end

    # V IMMUNIZATION (#9000010.11): .01 the IMMUNIZATION (#9999999.14) entry
    # whose CVX (.03) is exactly +cvx+, .02 the patient, .03 the visit. One DDR
    # FILER ADD as the provider, read back with flags "I". The visit must be
    # one this seeder opened for that patient, and the CVX exactly one
    # IMMUNIZATION entry (none, or more than one, is SeedRejected before any
    # write: CRS resolves a CVX with $O(^AUTTIMM("C",CVX,0)), so two entries
    # would make the seeded pointer ambiguous).
    # @return [Integer] V IMMUNIZATION IEN
    def seed_immunization(visit_ien:, dfn:, cvx:)
      require_cvx(cvx)
      seeded_visit(visit_ien, dfn)
      @twin.as_provider do
        vaccine = vaccine_ien(cvx)
        file_v_visit_fact(V_IMMUNIZATION_FILE, "V IMMUNIZATION #{cvx}", vaccine, dfn, visit_ien)
      end
    end

    # BI PATIENT CONTRAINDICATIONS (#9002084.11): .01 the patient, .02 the
    # vaccine (as seed_immunization resolves +cvx+), .03 the BI TABLE CONTRA
    # REASON (#9002084.81) entry whose .01 is exactly +reason+, .04 DATE NOTED.
    # +date+ is a Date. One DDR FILER ADD as the provider, read back on
    # .01-.04 with flags "I"; a read-back that differs is SeedRejected.
    # @return [Integer] contraindication IEN
    def seed_contraindication(dfn:, cvx:, reason:, date:)
      require_cvx(cvx)
      require_seed_date(date, "contraindication")
      raise ArgumentError, "contraindication reason #{reason.inspect} must be a non-empty String" unless reason.is_a?(String) && !reason.strip.empty?

      @twin.as_provider do
        vaccine = vaccine_ien(cvx)
        reason_ien = exact_entry(CONTRA_REASON_FILE, reason, "contraindication reason")
        file_entry(CONTRAINDICATION_FILE, "contraindication #{cvx}",
          { ".01" => Integer(dfn).to_s, ".02" => vaccine.to_s, ".03" => reason_ien.to_s, ".04" => fm_date(date).to_s })
      end
    end

    # PCC refusal (#9000022), an NMI refusal of an immunization: .01 SERVICE
    # TYPE, the REFUSAL TYPE (#9999999.73) entry named exactly "IMMUNIZATION",
    # .02 the patient, .03 the date, .05 POINTER FILE "9999999.14", .06 POINTER
    # VALUE the vaccine IEN (as a String), .07 the reason, one of R N F P U S.
    # One DDR FILER ADD as the provider, read back on the six filed fields
    # with flags "I".
    # @return [Integer] refusal IEN
    def seed_refusal(dfn:, cvx:, reason:, date:)
      require_cvx(cvx)
      require_seed_date(date, "refusal")
      unless REFUSAL_REASONS.include?(reason)
        raise ArgumentError, "refusal reason #{reason.inspect} is not one of #{REFUSAL_REASONS.join(" ")}"
      end

      @twin.as_provider do
        vaccine = vaccine_ien(cvx)
        type_ien = exact_entry(REFUSAL_TYPE_FILE, REFUSAL_TYPE_NAME, "refusal type")
        file_entry(REFUSAL_FILE, "refusal #{cvx}",
          { ".01" => type_ien.to_s, ".02" => Integer(dfn).to_s, ".03" => fm_date(date).to_s,
            ".05" => IMMUNIZATION_FILE, ".06" => vaccine.to_s, ".07" => reason })
      end
    end

    # V EXAM (#9000010.13): .01 the EXAM (#9999999.15) entry whose CODE (.02)
    # is exactly +code+ (the PCC exam code, "30"), .02 the patient, .03 the
    # visit. Same posture and refusals as seed_dental. The EXAM file is small,
    # so it is read whole and matched on .02, with no reliance on an index.
    # @return [Integer] V EXAM IEN
    def seed_exam(visit_ien:, dfn:, code:)
      seeded_visit(visit_ien, dfn)
      @twin.as_provider do
        rows = RpmsRpc::DdrFileman.list_all(file: EXAM_FILE, fields: "@;.01;.02", xref: "#")
          .select { |entry| entry[:pieces][1] == code.to_s }
        raise SeedRejected, "no exam code #{code} on the twin" if rows.empty?
        raise SeedRejected, "exam code #{code} is on the twin more than once" if rows.size > 1

        file_v_visit_fact(V_EXAM_FILE, "V EXAM #{code}", rows.first[:ien], dfn, visit_ien)
      end
    end

    # status: a non-empty String, a name BGOPROB SET files ("Chronic",
    # "Inactive", "Episodic", ...). snomed_ct: a String matching SNOMED_CT.
    # onset nil = omit; otherwise a Date, never a DateTime. entered is DATE
    # ENTERED (.08): a Date, never a DateTime, filed through DDR FILER after
    # Problem.add and read back. Status, the concept and both dates are
    # checked before any RPC.
    # .01 is read back with flags "I" and must be the resolved #80 IEN.
    # .08 verifies only when its internal value, after strip, equals
    # fm_date(entered).to_s. Anything else is a mismatch naming the raw value.
    # A #9000011 reply with stray, altered or malformed set does not verify.
    # Problem.add must report an integer IEN; success without one is
    # SeedRejected, because rollback would have nothing to remove. A reply
    # that is not success but carries an integer IEN is rolled back through
    # raise_with_rollback, and the message names the refusal. A failed add
    # without an integer IEN raises SeedRejected and sends no delete.
    # A failure after a successful Problem.add is rolled back through BGOPROB DEL.
    # RPMS numbers the problem itself.
    # @return [Integer] problem IEN
    def seed_problem(dfn:, icd_code:, snomed_ct:, entered:, status: "Chronic", onset: nil)
      check_problem_arguments(entered:, onset:, status:, snomed_ct:)

      @twin.as_provider do |cia|
        icd = lookup_icd(icd_code)
        problem = { snomed_ct: snomed_ct, icd_code: icd.fetch(:code), description: NARRATIVE,
                    location_ien: cia.division.fetch(:ien), status: status }
        problem[:onset_date] = onset.strftime("%m/%d/%Y") if onset

        result = RpmsRpc::Problem.add(Integer(dfn), problem)
        ien = problem_add_ien(dfn, icd_code, result)

        begin
          file_date_entered(ien, entered)
          # Both read-backs run. A miss names every one that did not match,
          # then BGOPROB DEL rolls the planted problem back.
          missed = [ date_entered_mismatch(ien, entered), diagnosis_mismatch(ien, icd, icd_code) ].compact
          raise SeedRejected, missed.join("; ") if missed.any?
        rescue StandardError => error
          raise_with_rollback(dfn, ien, error)
        end
        ien
      end
    end

    # Reads the patient back through DDR GETS ENTRY DATA.
    # @return [Hash] { name:, sex:, dob: (Date), beneficiary_ien: }
    def show(dfn)
      @twin.as_registration do
        patient = gets(PATIENT_FILE, dfn, ".01;.02;.03")
        ihs = gets(IHS_PATIENT_FILE, dfn, "1111")
        { name: patient.dig(".01", :internal), sex: patient.dig(".02", :internal),
          dob: fm_to_date(patient.dig(".03", :internal)),
          beneficiary_ien: ihs.dig("1111", :internal).to_s.to_i }
      end
    end

    # FileMan internal date: (year-1700)*10000 + month*100 + day.
    def fm_date(date)
      ((date.year - 1700) * 10_000) + (date.month * 100) + date.day
    end

    # Visit date-times want a time; noon keeps the day unambiguous.
    def fm_datetime(date)
      "#{fm_date(date)}.12"
    end

    private

    # Imprecise FileMan dates (month or day 0, such as "2750000") are not
    # calendar dates. Refuse them here so every caller gets SeedRejected
    # rather than Date::Error.
    def fm_to_date(internal)
      digits = internal.to_s[/\A\d{7}/] or raise SeedRejected, "not a FileMan date: #{internal.inspect}"
      value = Integer(digits, 10)
      year = (value / 10_000) + 1700
      month = (value / 100) % 100
      day = value % 100
      raise SeedRejected, "not a FileMan date: #{internal.inspect}" unless Date.valid_date?(year, month, day)

      Date.new(year, month, day)
    end

    # DATE ENTERED (.08) is not an argument of Problem.add. File it on the
    # problem Problem.add just created, still as the provider. Fail closed
    # unless the filer reply is a Hash whose :success is true; a nil reply
    # or any other reply names the IEN, the entered date, and the errors.
    # The read-back is date_entered_mismatch.
    def file_date_entered(ien, entered)
      filed = RpmsRpc::DdrFileman.filer(
        mode: "EDIT",
        rows: [ { file: "9000011", field: ".08", iens: "#{ien},", value: fm_date(entered).to_s } ]
      )
      unless filed.is_a?(Hash) && filed[:success] == true
        errors = filed.is_a?(Hash) ? Array(filed[:errors]).inspect : "no reply"
        raise SeedRejected, "problem #{ien} date entered #{entered.iso8601} refused: #{errors}"
      end
    end

    # Status, the SNOMED CT concept and both dates are refused before any RPC.
    # SNOMED_CT is this seeder's own pattern, not ParityPopulation's.
    def check_problem_arguments(entered:, onset:, status:, snomed_ct:)
      unless entered.instance_of?(Date)
        raise ArgumentError, "problem entered #{entered.inspect} is not a Date"
      end
      unless onset.nil? || onset.instance_of?(Date)
        raise ArgumentError, "problem onset #{onset.inspect} is not a Date"
      end
      unless status.instance_of?(String) && !status.empty?
        raise ArgumentError, "problem status #{status.inspect} is not a non-empty String"
      end
      require_snomed_ct(snomed_ct, "problem")
    end

    # SNOMED_CT, and a String: an Integer or a near-miss is ArgumentError
    # before any RPC. +kind+ is "problem" or "POV" so the message names the seed.
    def require_snomed_ct(snomed_ct, kind)
      return if snomed_ct.instance_of?(String) && snomed_ct.match?(SNOMED_CT)

      raise ArgumentError, "#{kind} snomed_ct #{snomed_ct.inspect} is not a SNOMED CT concept"
    end

    # The integer IEN Problem.add reported. Success without one is
    # SeedRejected and sends no delete. A reply that is not success but
    # carries an integer IEN is rolled back through raise_with_rollback, and
    # the message names the refusal. A failed add without an integer IEN
    # raises SeedRejected and sends no delete.
    def problem_add_ien(dfn, icd_code, result)
      ien = integer_ien(result && result[:ien])
      if result && result[:success]
        raise SeedRejected, missing_problem_ien(icd_code, dfn) if ien.nil?

        return ien
      end

      refusal = SeedRejected.new("problem #{icd_code} for patient #{dfn} refused: #{describe(result)}")
      raise_with_rollback(dfn, ien, refusal) unless ien.nil?
      raise refusal
    end

    # nil when the add did not report an integer problem IEN.
    def integer_ien(value)
      Integer(value, exception: false)
    end

    def missing_problem_ien(icd_code, dfn)
      "problem #{icd_code} for patient #{dfn} add reported success with no problem IEN, " \
        "so rollback has nothing to remove"
    end

    # nil when problem_ien was omitted. An Integer, or a String of decimal
    # digits, is that Integer. Anything else raises ArgumentError naming the
    # value, before any RPC.
    def expected_problem_ien(problem_ien)
      return if problem_ien.nil?
      return problem_ien if problem_ien.instance_of?(Integer)
      return Integer(problem_ien, 10) if problem_ien.instance_of?(String) && problem_ien.match?(/\A\d+\z/)

      raise ArgumentError, "POV problem_ien #{problem_ien.inspect} is not an Integer or a string of decimal digits"
    end

    # The no-link rejection has already run. A given problem_ien that is not
    # the problem BEHOENPC linked leaves the V POV on the twin.
    def reject_mismatched_problem(filed, icd_code, visit_ien, expected)
      return if expected.nil?

      linked = Integer(filed[:problem_ien])
      return if linked == expected

      raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} linked problem IEN #{linked}, " \
                          "expected problem IEN #{expected}; the V POV remains on the twin"
    end

    # BEHOENPC files one V POV per ICD a concept maps to. Extras arrive on the
    # filed diagnosis as :additional; they are not the POV that was asked for.
    def reject_extra_diagnoses(filed, icd_code, visit_ien)
      extras = Array(filed[:additional])
      return if extras.empty?

      codes = extras.map { |row| row.is_a?(Hash) ? row[:icd].to_s : row.to_s }
      raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} filed extra additional ICD codes #{codes.join(', ')}"
    end

    # nil when .08's internal, after strip, equals fm_date(+entered+).to_s on
    # a reply that can be trusted. Otherwise the rejection text: unreadable
    # (a stray, altered or malformed reply does not verify), the other date
    # when the stripped internal is itself a bare FileMan date, or the raw
    # value. A longer or punctuated string is not verified from its first
    # seven digits.
    def date_entered_mismatch(ien, entered)
      entry = problem_entry(ien, ".08")
      return nil if date_entered_verified?(entry, entered)

      read_back = date_from_entry(entry)
      "problem #{ien} date entered #{entered.iso8601} read back as #{entered_read_back_text(read_back, entry)}"
    end

    def date_entered_verified?(entry, entered)
      internal = readable_date_internal(entry)
      return false if internal.nil?

      internal.to_s.strip == fm_date(entered).to_s
    end

    def entered_read_back_text(read_back, entry)
      flagged = untrusted_reply_text(entry)
      return flagged if flagged
      return read_back.iso8601 if read_back.instance_of?(Date)
      return "unreadable" if read_back.nil?

      read_back.to_s
    end

    # The date when the stripped internal is exactly fm_date of that date.
    # nil when .08 cannot be read, the reply is not trusted, or the internal
    # is blank. The raw internal when it is present but not that bare date.
    def date_from_entry(entry)
      internal = readable_date_internal(entry)
      return nil if internal.nil? || internal.to_s.strip.empty?

      bare_fileman_date(internal) || internal
    end

    def readable_date_internal(entry)
      return nil if entry.nil? || entry[:error] || !trusted_reply?(entry)

      fields = entry[:fields]
      return nil unless fields.is_a?(Hash) && !fields.empty?

      fields.dig(".08", :internal)
    end

    # +internal+ after strip, when that whole value is fm_date of the date it
    # names. A prefix, a time, or trailing junk is not a bare FileMan date.
    def bare_fileman_date(internal)
      bare = internal.to_s.strip
      return nil unless bare.match?(/\A\d+\z/)

      value = Integer(bare, 10)
      date = Date.new((value / 10_000) + 1700, (value / 100) % 100, value % 100)
      date if fm_date(date).to_s == bare
    rescue ArgumentError
      nil
    end

    # nil when PROBLEM .01's internal IEN (flags "I") is the #80 entry
    # lookup_icd resolved and the reply can be trusted. Otherwise the
    # rejection text, naming the code. A stray, altered or malformed reply
    # does not verify.
    def diagnosis_mismatch(ien, icd, icd_code)
      entry = problem_entry(ien, ".01")
      internal = diagnosis_internal(entry)
      expected = icd.fetch(:ien)
      return nil if trusted_reply?(entry) && matching_diagnosis?(internal, expected)

      "problem #{ien} code #{icd_code} read back as #{diagnosis_shown(internal, entry)}, " \
        "expected #80 IEN #{expected} (#{icd.fetch(:code)})"
    end

    def matching_diagnosis?(internal, expected)
      !internal.nil? && Integer(internal.to_s.strip, exception: false) == expected
    end

    def diagnosis_shown(internal, entry)
      untrusted_reply_text(entry) || internal.inspect
    end

    def diagnosis_internal(entry)
      return nil if entry.nil? || entry[:error] || !trusted_reply?(entry)

      fields = entry[:fields]
      return nil unless fields.is_a?(Hash)

      fields.dig(".01", :internal)
    end

    def problem_entry(ien, fields)
      RpmsRpc::DdrFileman.gets_entry(file: "9000011", iens: "#{ien},", fields: fields, flags: "I")
    end

    def trusted_reply?(entry)
      untrusted_flags(entry).empty?
    end

    def untrusted_flags(entry)
      return [] unless entry.is_a?(Hash)

      REPLY_UNTRUSTED.select { |flag| entry[flag] }
    end

    # nil when the reply can be trusted. Otherwise text that names the flags
    # and says the read-back did not verify, so a matching internal is still
    # unreadable.
    def untrusted_reply_text(entry)
      flags = untrusted_flags(entry)
      return nil if flags.empty?

      "unreadable; #{flags.join(', ')} reply did not verify"
    end

    # Problem.add already planted this problem. BGOPROB DEL removes it. The
    # raised SeedRejected names the original failure. A delete that returns
    # success says the problem was rolled back; any other reply, or a delete
    # that raises, says the problem remains on the twin. A raised delete also
    # names that error, and the original exception does not escape.
    def raise_with_rollback(dfn, ien, error)
      result = begin
        RpmsRpc::Problem.delete(Integer(dfn), ien, reason: "ROOK PARITY SEED ROLLBACK")
      rescue StandardError => delete_error
        raise SeedRejected, delete_failed(error, ien, delete_error)
      end
      outcome = result.is_a?(Hash) && result[:success] == true ? "was rolled back" : "remains on the twin"
      raise SeedRejected, "#{error.message}; problem #{ien} #{outcome}"
    end

    def delete_failed(error, ien, delete_error)
      "#{error.message}; problem #{ien} remains on the twin; delete error: #{delete_error.class}: #{delete_error.message}"
    end

    def save_encounter(visit, diagnoses)
      RpmsRpc::Encounter.save(visit[:dfn], location_ien: visit[:location_ien], datetime: visit[:datetime],
                              service_category: visit[:service_category], provider_duz: visit[:provider_duz],
                              diagnoses: diagnoses) || raise(SeedRejected, "Encounter.save had no reply")
    end

    # The harness's own identity review: PATIENT (#2) must not already hold
    # this exact name. A prefix read also answers longer ids (T10 for T1).
    def reject_existing_patient(name)
      found = RpmsRpc::DdrFileman.list_all(file: PATIENT_FILE, fields: "@;.01", part: name, xref: "B")
        .find { |e| e[:pieces].first == name }
      raise SeedRejected, "#{name} is already on the twin (patient #{found[:ien]}); not registering it again" if found
    end

    # The ICD DIAGNOSIS (#80) entry (IEN and .01) whose .01 equals the code,
    # or, only when the code contains no ".", whose .01 is the code plus ".".
    # RPMS spells a code with no subdivision with a trailing dot (I10 is
    # I10.). BEHOENPC SAVE files the SNOMED concept's own code whatever is
    # sent, and BGOPROB SET files an unresolved one as .01 = -1, so the check
    # comes before any write. The returned :code is the .01 spelling on file.
    def lookup_icd(code)
      code = code.to_s
      rows = RpmsRpc::DdrFileman.list_all(file: ICD_FILE, fields: "@;.01", part: code, xref: "B")
      found = rows.find { |entry| entry[:pieces].first == code }
      if found.nil? && !code.include?(".")
        found = rows.find { |entry| entry[:pieces].first == "#{code}." }
      end
      raise SeedRejected, "no ICD code #{code} on the twin" if found.nil?

      { ien: Integer(found[:ien]), code: found[:pieces].first.to_s }
    end

    # The IEN of the entry whose indexed value is exactly +value+; an unknown
    # value raises before anything is written.
    def lookup_ien(file, xref, value, what)
      fields = file == BENEFICIARY_FILE ? "@;.02" : "@;.01"
      entry = RpmsRpc::DdrFileman.list_all(file: file, fields: fields, part: value, xref: xref)
        .find { |e| e[:pieces].first == value }
      raise SeedRejected, "no #{what} #{value} on the twin" if entry.nil?

      Integer(entry[:ien])
    end

    # The first HOSPITAL LOCATION whose STOP CODE NUMBER (#8) is the clinic
    # stop carrying the code, of TYPE C (a clinic, BSDU.m:110), and active on the
    # visit's date.
    def location_for_clinic(code, date)
      stop = RpmsRpc::SchedulingSetup.clinic_stops.find { |s| s[:code].to_s == code && s[:inactive_date].nil? }
      raise SeedRejected, "no clinic stop #{code} on the twin" if stop.nil?

      location = RpmsRpc::DdrFileman.list_all(file: HOSPITAL_LOCATION_FILE, fields: "@;.01;2;8;2505;2506", xref: "#")
        .find do |e|
          e[:pieces][1] == "C" && e[:pieces][2].to_s == stop[:id].to_s && location_active?(e[:pieces][3], e[:pieces][4], fm_date(date))
        end
      raise SeedRejected, "no hospital location carries clinic stop #{code}; the harness creates none" if location.nil?

      Integer(location[:ien])
    end

    # The stock rule (BSDU.m:111): no INACTIVATE DATE, or one after the date, is
    # active; otherwise active only again from a REACTIVATE DATE not after it.
    def location_active?(inactivated, reactivated, on)
      return true if inactivated.to_s.empty? || inactivated.to_f > on

      !reactivated.to_s.empty? && reactivated.to_f <= on
    end

    def read_back_measurement(ien, type:, value:, visit_ien:, dfn:)
      entry = RpmsRpc::DdrFileman.gets_entry(file: V_MEASUREMENT_FILE, iens: "#{ien},",
                                              fields: ".01;.02;.03;.04", flags: "IE")
      fields = measurement_fields(entry, type, visit_ien)
      check_measurement_field(fields, ".01", :external, type)
      check_measurement_field(fields, ".04", :internal, value)
      check_measurement_field(fields, ".03", :internal, Integer(visit_ien).to_s)
      check_measurement_field(fields, ".02", :internal, Integer(dfn).to_s)
    end

    def measurement_fields(entry, type, visit_ien)
      if entry.nil? || entry[:error] || !entry[:fields].is_a?(Hash)
        raise SeedRejected, "measurement #{type} on visit #{visit_ien} was not read back: #{describe(entry)}"
      end

      fields = entry[:fields]
      missing = %w[.01 .02 .03 .04].reject { |field| fields.key?(field) }
      return fields if missing.empty?

      raise SeedRejected, "measurement #{type} on visit #{visit_ien} read-back missing #{missing.join(" ")}"
    end

    def check_measurement_field(fields, field, side, sent)
      got = fields.dig(field, side)
      return if got.to_s == sent.to_s

      raise SeedRejected, "measurement #{field} sent #{sent.inspect} read back #{got.inspect}"
    end

    def gets(file, dfn, fields)
      entry = RpmsRpc::DdrFileman.gets_entry(file: file, iens: "#{Integer(dfn)},", fields: fields, flags: "I")
      read_fields(entry, fields) || raise(SeedRejected, "could not read ##{file} entry #{dfn}")
    end

    # Nil, an error, stray, altered, or a missing requested field is a failed
    # read. An empty row is data; a missing key is not.
    def read_fields(entry, requested)
      return unless entry.is_a?(Hash)
      return if entry[:error] || entry[:stray] || entry[:altered]
      return unless entry[:fields].is_a?(Hash)

      wanted = requested.to_s.split(";")
      return unless wanted.all? { |field| entry[:fields].key?(field) }

      entry[:fields]
    end

    # Argument checks run before any DDR call. date must be a Date (a
    # DateTime is a Date, so the class itself has to match) and not after
    # today. dfn is a positive Integer, or a string of digits with no sign,
    # underscore, space, or leading zero.
    def require_death_args(dfn, date)
      raise SeedRejected, "date #{date.inspect} must be a Date" unless date.instance_of?(Date)
      raise SeedRejected, "date #{date.inspect} is in the future" if date > Date.today

      if dfn.instance_of?(Integer) && dfn.positive?
        dfn
      elsif dfn.instance_of?(String) && dfn.match?(/\A[1-9]\d*\z/)
        Integer(dfn, 10)
      else
        raise SeedRejected, "dfn #{dfn.inspect} must be a positive integer"
      end
    end

    def refuse_unseedable_death(dfn, date)
      patient = gets(PATIENT_FILE, dfn, ".01;.03;.351")
      name = patient.dig(".01", :internal).to_s
      raise SeedRejected, "patient #{dfn} has no .01 name" if name.empty?
      unless name.start_with?(PATIENT_PREFIX)
        raise SeedRejected, "patient #{dfn} name #{name.inspect} does not start with #{PATIENT_PREFIX}; " \
                            "the harness writes deaths only on its own charts"
      end

      on_file = patient.dig(".351", :internal).to_s
      raise SeedRejected, "patient #{dfn} already has a date of death" unless on_file.empty?

      dob_internal = patient.dig(".03", :internal).to_s
      raise SeedRejected, "patient #{dfn} has no date of birth" if dob_internal.empty?

      dob = fm_to_date(dob_internal)
      raise SeedRejected, "date of death #{date} is before dob #{dob}" if date < dob
    end

    def file_death(dfn, date)
      row = { file: PATIENT_FILE, field: ".351", iens: "#{dfn},", value: fm_date(date) }
      filed = RpmsRpc::DdrFileman.filer(mode: "EDIT", rows: [ row ])
      raise SeedRejected, "date of death for patient #{dfn} had no reply" if filed.nil?
      return if filed[:success]

      raise SeedRejected, "date of death for patient #{dfn} refused: #{Array(filed[:errors]).join(" ")}"
    end

    def read_back_death(dfn, date)
      sent = fm_date(date).to_s
      entry = RpmsRpc::DdrFileman.gets_entry(file: PATIENT_FILE, iens: "#{dfn},", fields: ".351", flags: "I")
      internal = read_fields(entry, ".351")&.dig(".351", :internal)
      return if !internal.nil? && !internal.to_s.empty? && internal.to_s.split(".", 2).first == sent

      raise SeedRejected, "DDR FILER reported .351 filed for patient #{dfn} as #{sent}; read back #{internal.inspect}"
    end

    # nil files no result. Anything else must be a single FileMan piece: no
    # blank, no surrounding whitespace, no "^".
    def refuse_lab_value(value)
      return if value.nil?

      raise SeedRejected, "lab #{lab_name} value is blank" if value.to_s.strip.empty?
      # M reads " 10" numerically as 0, and "^" shifts the pieces of the V LAB node.
      if value.to_s != value.to_s.strip
        raise SeedRejected, "lab #{lab_name} value has leading or trailing whitespace"
      end
      raise SeedRejected, "lab #{lab_name} value contains ^" if value.to_s.include?("^")
    end

    # The 95.3 row for this LOINC number (no check digit; DINUM) and the
    # file-60 row named on the TESTS table. Either missing means lab setup
    # has not run. Two exact matches is not one entry. The message names
    # that LOINC's test and LOINC.
    def harness_lab_pointers(spec)
      number = spec[:loinc].split("-", 2).first
      loinc_entry = exact_indexed(LAB_LOINC_FILE, "B", number)
      test_entry = exact_indexed(LAB_TEST_FILE, "B", spec[:test_name])
      missing = []
      missing << "LOINC #{spec[:loinc]}" if loinc_entry.nil?
      missing << "laboratory test #{spec[:test_name]}" if test_entry.nil?
      raise SeedRejected, "lab setup has not run: no #{missing.join(' or ')} on the twin" unless missing.empty?
      unless loinc_entry[:ien].to_s == spec[:loinc_ien].to_s
        raise SeedRejected, "LOINC #{spec[:loinc]} is #{loinc_entry[:ien]}, not #{spec[:loinc_ien]}"
      end

      [ Integer(test_entry[:ien]), Integer(loinc_entry[:ien]) ]
    end

    # The visit record of a visit this seeder opened for this patient.
    def seeded_visit(visit_ien, dfn)
      visit = @visits[Integer(visit_ien)]
      raise SeedRejected, "visit #{visit_ien} was not seeded by this seeder" if visit.nil?
      raise SeedRejected, "visit #{visit_ien} belongs to patient #{visit[:dfn]}, not #{dfn}" unless visit[:dfn] == Integer(dfn)

      visit
    end

    # One DDR FILER ADD on a V file with .01 (the pointer), .02 patient and
    # .03 visit, then a read-back of the three with flags "I".
    def file_v_visit_fact(file, label, pointer_ien, dfn, visit_ien)
      expected = { ".01" => Integer(pointer_ien).to_s, ".02" => Integer(dfn).to_s, ".03" => Integer(visit_ien).to_s }
      file_entry(file, label, expected)
    end

    # One DDR FILER ADD of +expected+ (field => value) on +file+, then a
    # read-back of every field with flags "I".
    # @return [Integer] the new entry's IEN
    def file_entry(file, label, expected)
      rows = expected.map { |field, filed| { file: file, field: field, iens: "+1,", value: filed } }
      result = RpmsRpc::DdrFileman.filer(mode: "ADD", rows: rows)
      raise SeedRejected, "#{label} filer refused: #{lab_refusal(result)}" unless result && result[:success]

      ien = (result.fetch(:iens, {}).to_h[1] || result.dig(:iens, "1")).to_s.split(",").first
      raise SeedRejected, "#{label} could not be read: no IEN filed" if ien.to_s.empty?

      require_v_visit_fact(file, label, ien, expected)
      Integer(ien)
    end

    def require_v_visit_fact(file, label, ien, expected)
      got = RpmsRpc::DdrFileman.gets_entry(file: file, iens: "#{ien},", fields: expected.keys.join(";"), flags: "I")
      raise SeedRejected, "#{label} could not be read: #{describe(got)}" if got.nil? || got[:error]

      fields = got[:fields].to_h
      expected.each do |field, wanted|
        actual = fields.dig(field, :internal)
        next if !actual.nil? && actual.to_s == wanted

        raise SeedRejected, "#{label} field #{field} read back #{actual.inspect}, not #{wanted}"
      end
    end

    def require_cvx(cvx)
      return if cvx.is_a?(String) && cvx.match?(CVX_CODE)

      raise ArgumentError, "cvx #{cvx.inspect} must be a CVX code string of 1-3 digits with no leading zero"
    end

    def require_seed_date(date, kind)
      return if date.instance_of?(Date)

      raise ArgumentError, "#{kind} date #{date.inspect} must be a Date"
    end

    # The IMMUNIZATION entry on the C (CVX) index whose CVX piece (.03) is
    # exactly +cvx+. The index match is a prefix, so entries are filtered
    # here; none, or more than one, is SeedRejected naming the CVX.
    def vaccine_ien(cvx)
      rows = RpmsRpc::DdrFileman.list_all(file: IMMUNIZATION_FILE, fields: "@;.01;.03", xref: "C")
        .select { |entry| entry[:pieces][1] == cvx }
      raise SeedRejected, "no IMMUNIZATION with CVX #{cvx} on the twin" if rows.empty?
      raise SeedRejected, "CVX #{cvx} is on the twin more than once" if rows.size > 1

      Integer(rows.first[:ien])
    end

    # The entry of a small lookup file whose .01 is exactly +name+.
    def exact_entry(file, name, what)
      entry = exact_indexed(file, "B", name)
      raise SeedRejected, "no #{what} #{name} on the twin" if entry.nil?

      Integer(entry[:ien])
    end

    def exact_indexed(file, xref, value)
      matches = RpmsRpc::DdrFileman.list_all(file: file, fields: "@;.01", part: value, xref: xref)
        .select { |entry| entry[:pieces].first == value }
      raise SeedRejected, "duplicate entry for #{value}" if matches.size > 1

      matches.first
    end

    def file_v_lab(test_ien:, loinc_ien:, dfn:, visit_ien:, value:, resulted:)
      iens = "+1,"
      expected = {
        ".01" => test_ien.to_s,
        ".02" => Integer(dfn).to_s,
        ".03" => Integer(visit_ien).to_s,
        "1201" => fm_collected(resulted),
        "1113" => loinc_ien.to_s
      }
      expected[".04"] = value.to_s unless value.nil?
      rows = expected.map { |field, filed| { file: V_LAB_FILE, field: field, iens: iens, value: filed } }
      result = RpmsRpc::DdrFileman.filer(mode: "ADD", rows: rows)
      unless result && result[:success]
        raise SeedRejected, "lab #{lab_name} filer refused: #{lab_refusal(result)}"
      end

      ien = (result.fetch(:iens, {}).to_h[1] || result.dig(:iens, "1")).to_s.split(",").first
      raise SeedRejected, "lab #{lab_name} could not be read" if ien.to_s.empty?

      read_back = expected.dup
      read_back[".04"] = nil if value.nil?
      require_v_lab(ien, read_back)
      Integer(ien)
    end

    # FileMan date plus HHMMSS with trailing zeros dropped. Midnight, all
    # zeros, is the date alone.
    def fm_collected(time)
      date = fm_date(time)
      clock = format("%02d%02d%02d", time.hour, time.min, time.sec).sub(/0+\z/, "")
      clock.empty? ? date.to_s : "#{date}.#{clock}"
    end

    def require_v_lab(ien, expected)
      got = RpmsRpc::DdrFileman.gets_entry(
        file: V_LAB_FILE, iens: "#{ien},", fields: expected.keys.join(";"), flags: "I"
      )
      raise SeedRejected, "lab #{lab_name} could not be read" if got.nil? || got[:error]

      fields = got[:fields].to_h
      expected.each do |field, wanted|
        present = fields.key?(field)
        actual = fields.dig(field, :internal)
        raise SeedRejected, "lab #{lab_name} field #{field} is missing" if wanted.nil? && !present
        next if blank_result?(wanted, actual, present)
        next if !wanted.nil? && !actual.nil? && actual.to_s == wanted.to_s

        raise SeedRejected, "lab #{lab_name} field #{field} is #{actual.inspect}, not #{wanted}"
      end
    end

    # A nil expected result verifies only when the field key is present and
    # its internal value is nil or "". A missing key is a malformed reply:
    # the live twin returns a requested empty field with internal "".
    def blank_result?(wanted, actual, present)
      wanted.nil? && present && (actual.nil? || actual.to_s.empty?)
    end

    def lab_name
      @lab_label
    end

    def lab_refusal(result)
      return "no reply" if result.nil?

      parts = Array(result[:errors]).map(&:to_s).reject(&:empty?)
      parts.empty? ? describe(result) : parts.join(" ")
    end

    # One line naming why an rpms-rpc result says no.
    def describe(result)
      return "no reply" if result.nil?

      parts = result.values_at(:error, :message, :raw).compact.map(&:to_s).reject(&:empty?)
      parts << "not filed: #{result[:not_filed].inspect}" unless Array(result[:not_filed]).empty?
      parts.empty? ? result.inspect : parts.join(" ")
    end
  end
end
