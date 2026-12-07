# frozen_string_literal: true

require "date"
require_relative "crs_twin"
require_relative "lab_taxonomy_setup"

module ParityHarness
  # Seeds canonical RPMS records into the CRS twin (#99 P2, rook#142) through
  # rpms-rpc's symbolic APIs over stock RPCs, and through nothing else:
  # Registration.register (AGG ADD NEW PATIENT) as the registration persona,
  # Encounter.save (BEHOENPC SAVE), Problem.add (BGOPROB SET) and
  # Measurement.add (BGOVMSR SET) as the provider, DDR reads for lookups and
  # read-back. Lakeraven authors no M and the harness runs no direct-mode M,
  # so FileMan's input transforms and cross-references fire inside RPMS's own
  # entry points and BGP sees real PCC data. seed_lab is the exception: no stock
  # RPC files V LAB, so it files internal values through DDR FILER (no input
  # transform).
  #
  # A date of death goes through DDR FILER on PATIENT .351 as the registration
  # persona because no AG window files it, and only onto a harness chart.
  #
  # Every seed that is refused, or that names something the twin does not
  # have, raises SeedRejected and sends nothing after it — a rejected seed
  # must never look planted. A seed_lab read-back rejection leaves the filed
  # row on the disposable twin.
  #
  # A purpose of visit seeded here is also a problem-list entry: BEHOENPC SAVE
  # reuses or files the problem for the diagnosis's SNOMED concept (that is how
  # RPMS EHR data looks), so seed_pov reports the problem it was linked to.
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
    IHS_PATIENT_FILE = "9000001"
    V_LAB_FILE = "9000010.09"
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
    # @return [Hash] { ien:, problem_ien: } the V POV and the problem-list entry
    # BEHOENPC linked it to
    def seed_pov(visit_ien:, dfn:, icd_code:, snomed_ct:)
      visit = @visits[Integer(visit_ien)]
      raise SeedRejected, "visit #{visit_ien} was not seeded by this seeder" if visit.nil?
      raise SeedRejected, "visit #{visit_ien} belongs to patient #{visit[:dfn]}, not #{dfn}" unless visit[:dfn] == Integer(dfn)

      @twin.as_provider do
        require_icd(icd_code)
        diagnosis = { icd: icd_code, snomed: snomed_ct.to_s, narrative: NARRATIVE, primary: true }
        result = save_encounter(visit, [ diagnosis ])
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} refused: #{describe(result)}" unless result[:success]

        unless Integer(result[:visit_ien].to_s, exception: false) == Integer(visit_ien.to_s)
          raise SeedRejected, "POV #{icd_code} was saved onto visit #{result[:visit_ien].inspect}, not visit #{visit_ien}"
        end

        filed = Array(result[:diagnoses]).first
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} was not read back" if filed.nil?
        # BEHOENPC files the ICD the SNOMED concept maps to, so a different code
        # back is a POV that is not the one asked for.
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} filed as #{filed[:icd]}" unless filed[:icd].to_s == icd_code
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} has no problem-list link" if filed[:problem_ien].to_s.empty?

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
    # be one this seeder opened and belong to the patient; only
    # LabTaxonomySetup::LOINC has a harness laboratory test; a nil, empty, or
    # whitespace-only +value+, one with leading or trailing whitespace, or one
    # containing "^" is rejected naming the lab; +resulted+ that is not a Time
    # or DateTime (a Date, a String) is rejected naming the lab; a
    # +resulted+ whose FileMan calendar date differs from the visit date is
    # rejected naming the lab and both dates. The 95.3 entry and the file-60
    # test are looked up by exact match; a missing one means lab setup has not
    # run. A filer that answers success with no resolved V LAB IEN raises
    # SeedRejected naming the lab. FileMan time is HHMMSS with trailing zeros
    # dropped (2025-05-01 09:00 is "3250501.09").
    # @return [Integer] V LAB IEN
    def seed_lab(visit_ien:, dfn:, loinc:, value:, resulted:)
      visit = @visits[Integer(visit_ien)]
      raise SeedRejected, "visit #{visit_ien} was not seeded by this seeder" if visit.nil?
      raise SeedRejected, "visit #{visit_ien} belongs to patient #{visit[:dfn]}, not #{dfn}" unless visit[:dfn] == Integer(dfn)
      unless loinc.to_s == LabTaxonomySetup::LOINC
        raise SeedRejected, "no harness laboratory test for LOINC #{loinc}"
      end
      raise SeedRejected, "lab #{lab_name} value is blank" if value.to_s.strip.empty?
      # M reads " 10" numerically as 0, and "^" shifts the pieces of the V LAB node.
      raise SeedRejected, "lab #{lab_name} value has leading or trailing whitespace" if value.to_s != value.to_s.strip
      raise SeedRejected, "lab #{lab_name} value contains ^" if value.to_s.include?("^")
      unless resulted.is_a?(Time) || resulted.is_a?(DateTime)
        raise SeedRejected, "lab #{lab_name} resulted is not a Time or DateTime"
      end

      visit_day = visit[:datetime].to_s[/\A\d{7}/]
      result_day = fm_date(resulted).to_s
      if visit_day != result_day
        raise SeedRejected, "lab #{lab_name} resulted #{result_day}, not visit date #{visit_day}"
      end

      @twin.as_provider do
        test_ien, loinc_ien = harness_lab_pointers
        file_v_lab(test_ien: test_ien, loinc_ien: loinc_ien, dfn: dfn, visit_ien: visit_ien, value: value, resulted: resulted)
      end
    end

    # status: a name BGOPROB SET files ("Chronic", "Inactive", "Episodic", ...).
    # onset nil = omit. RPMS numbers the problem itself.
    # @return [Integer] problem IEN
    def seed_problem(dfn:, icd_code:, snomed_ct:, status: "Chronic", onset: nil)
      @twin.as_provider do |cia|
        require_icd(icd_code)
        problem = { snomed_ct: snomed_ct.to_s, icd_code: icd_code, description: NARRATIVE,
                    location_ien: cia.division.fetch(:ien), status: status }
        problem[:onset_date] = onset.strftime("%m/%d/%Y") if onset

        result = RpmsRpc::Problem.add(Integer(dfn), problem)
        raise SeedRejected, "problem #{icd_code} for patient #{dfn} refused: #{describe(result)}" unless result && result[:success]

        Integer(result.fetch(:ien))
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

    # ICD DIAGNOSIS (#80) must hold the code exactly. BEHOENPC SAVE files the
    # SNOMED concept's own code whatever is sent, and BGOPROB SET files an
    # unresolved one as .01 = -1, so the check comes before any write.
    def require_icd(code)
      found = RpmsRpc::DdrFileman.list_all(file: ICD_FILE, fields: "@;.01", part: code, xref: "B")
        .find { |e| e[:pieces].first == code }
      raise SeedRejected, "no ICD code #{code} on the twin" if found.nil?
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

    # The 95.3 row for the harness LOINC number (no check digit; DINUM) and the
    # file-60 row named LabTaxonomySetup::TEST_NAME. Either missing means lab
    # setup has not run. Two exact matches is not one entry.
    def harness_lab_pointers
      number = LabTaxonomySetup::LOINC_NUMBER
      loinc_entry = exact_indexed(LAB_LOINC_FILE, "B", number)
      test_entry = exact_indexed(LAB_TEST_FILE, "B", LabTaxonomySetup::TEST_NAME)
      missing = []
      missing << "LOINC #{LabTaxonomySetup::LOINC}" if loinc_entry.nil?
      missing << "laboratory test #{LabTaxonomySetup::TEST_NAME}" if test_entry.nil?
      raise SeedRejected, "lab setup has not run: no #{missing.join(' or ')} on the twin" unless missing.empty?

      [ Integer(test_entry[:ien]), Integer(loinc_entry[:ien]) ]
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
        ".04" => value.to_s,
        "1201" => fm_collected(resulted),
        "1113" => loinc_ien.to_s
      }
      rows = expected.map { |field, filed| { file: V_LAB_FILE, field: field, iens: iens, value: filed } }
      result = RpmsRpc::DdrFileman.filer(mode: "ADD", rows: rows)
      unless result && result[:success]
        raise SeedRejected, "lab #{lab_name} filer refused: #{lab_refusal(result)}"
      end

      ien = (result.fetch(:iens, {}).to_h[1] || result.dig(:iens, "1")).to_s.split(",").first
      raise SeedRejected, "lab #{lab_name} could not be read" if ien.to_s.empty?

      require_v_lab(ien, expected)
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

      expected.each do |field, wanted|
        actual = got[:fields].to_h.dig(field, :internal)
        next if !actual.nil? && actual.to_s == wanted.to_s

        raise SeedRejected, "lab #{lab_name} field #{field} is #{actual.inspect}, not #{wanted}"
      end
    end

    def lab_name
      "#{LabTaxonomySetup::TEST_NAME} (#{LabTaxonomySetup::LOINC})"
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
